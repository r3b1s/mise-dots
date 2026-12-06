#!/usr/bin/env bash
#MISE description="Install or update the agentsview binary and run its web UI as a systemd user service"
#MISE alias="services:agentsview"
#USAGE flag "--port <port>" default="8780" help="Loopback port for the web UI (1024-9999, not agentsview's default 8080)"
#USAGE flag "--remove" help="Stop and disable the service, remove the unit and binary (keeps ~/.agentsview data)"
#USAGE flag "-n --dry-run" help="Preview actions without modifying the system"
set -euo pipefail

say()  { printf '\033[1;34m::\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33mwarning:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31merror:\033[0m %s\n' "$*" >&2; exit 1; }
run()  { if [ "$dry" = 1 ]; then echo "+ $*"; else "$@"; fi; }

dry=0
remove=0
port=${usage_port:-8780}

[[ "${usage_dry_run:-false}" == "true" ]] && dry=1
[[ "${usage_remove:-false}" == "true" ]] && remove=1

while [ $# -gt 0 ]; do
    case "$1" in
        --port)       port=${2:?--port needs a value}; shift ;;
        --port=*)     port=${1#--port=} ;;
        --remove)     remove=1 ;;
        -n|--dry-run) dry=1 ;;
    esac
    shift
done

REPO=kenn-io/agentsview
UNIT=agentsview.service
bin_dir="$HOME/.local/bin"
bin="$bin_dir/agentsview"
service_dir="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
service_file="$service_dir/$UNIT"
template="${MISE_TASK_DIR:-$(dirname -- "$0")}/../../../lib/services/agentsview/agentsview.service"

command -v systemctl >/dev/null 2>&1 || die "systemctl is required"

# ── Removal ───────────────────────────────────────────────────────────────────
if [ "$remove" = 1 ]; then
    say "Removing agentsview systemd user service..."
    if systemctl --user is-active --quiet "$UNIT" 2>/dev/null; then
        say "Stopping $UNIT..."
        run systemctl --user stop "$UNIT"
    fi
    if systemctl --user is-enabled --quiet "$UNIT" 2>/dev/null; then
        say "Disabling $UNIT..."
        run systemctl --user disable "$UNIT"
    fi
    if [ -f "$service_file" ]; then
        say "Removing $service_file..."
        run rm -f "$service_file"
    fi
    say "Reloading systemd user daemon..."
    run systemctl --user daemon-reload
    if [ -e "$bin" ]; then
        say "Removing $bin..."
        run rm -f "$bin"
    fi
    say "agentsview removed. Its archive and config in ~/.agentsview were left in place."
    exit 0
fi

# ── Prerequisites ─────────────────────────────────────────────────────────────
[[ $port =~ ^[0-9]+$ ]] && [ "$port" -ge 1024 ] && [ "$port" -le 9999 ] \
    || die "--port must be a number from 1024 to 9999 (got: $port)"
[ "$port" != 8080 ] || die "--port 8080 is agentsview's default; pick another port"
[ "$(uname -s)" = Linux ] && [ "$(uname -m)" = x86_64 ] || die "this task installs the linux amd64 build only"
for tool in curl jq tar sha256sum; do
    command -v "$tool" >/dev/null 2>&1 || die "$tool is required"
done
[ -f "$template" ] || die "unit template not found: $template"

# ── 1. The latest release ─────────────────────────────────────────────────────
api="https://api.github.com/repos/$REPO/releases/latest"
say "Checking GitHub for the latest agentsview release"
release=$(curl -fsSL -H 'Accept: application/vnd.github+json' "$api") || die "could not read $api"
tag=$(jq -r '.tag_name' <<<"$release")
version=${tag#v}
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+([.-][0-9A-Za-z.]+)?$ ]] || die "unexpected release tag: $tag"

asset="agentsview_${version}_linux_amd64.tar.gz"
asset_url=$(jq -r --arg a "$asset" '.assets[] | select(.name == $a) | .browser_download_url' <<<"$release")
sums_url=$(jq -r '.assets[] | select(.name == "SHA256SUMS") | .browser_download_url' <<<"$release")
api_digest=$(jq -r --arg a "$asset" '.assets[] | select(.name == $a) | .digest // empty' <<<"$release")
api_digest=${api_digest#sha256:}
[ -n "$asset_url" ] || die "release $tag has no $asset"
[ -n "$sums_url" ] || die "release $tag has no SHA256SUMS; refusing to install an unverified binary"

installed=
if [ -x "$bin" ]; then
    installed=$("$bin" --version 2>/dev/null | awk '{ sub(/^v/, "", $2); print $2; exit }') || installed=
fi
say "agentsview $version (installed: ${installed:-none})"

# ── 2. Download, verify checksum, install ─────────────────────────────────────
binary_changed=0
if [ "$installed" = "$version" ]; then
    say "$bin is already at $version"
elif [ "$dry" = 1 ]; then
    echo "+ download $asset_url"
    echo "+ verify its sha256 against SHA256SUMS and the GitHub asset digest (${api_digest:-none published})"
    echo "+ install agentsview to $bin"
    binary_changed=1
else
    work=$(mktemp -d "${TMPDIR:-/tmp}/agentsview.XXXXXX")
    trap 'rm -rf "$work"' EXIT
    mkdir "$work/dl" "$work/out"

    say "Downloading SHA256SUMS"
    curl -fsSL -o "$work/dl/SHA256SUMS" "$sums_url" || die "could not download SHA256SUMS"
    expected=$(awk -v a="$asset" '$2 == a || $2 == "*" a { print $1; exit }' "$work/dl/SHA256SUMS")
    [[ $expected =~ ^[0-9a-f]{64}$ ]] || die "SHA256SUMS has no entry for $asset"
    if [ -n "$api_digest" ]; then
        [ "$api_digest" = "$expected" ] \
            || die "SHA256SUMS ($expected) and GitHub's asset digest ($api_digest) disagree for $asset"
    else
        warn "GitHub publishes no digest for $asset; verifying against SHA256SUMS only"
    fi

    say "Downloading $asset"
    if [ -t 1 ]; then progress=--progress-bar; else progress=-sS; fi
    curl -fL $progress -o "$work/dl/$asset" "$asset_url" || die "could not download $asset"

    say "Verifying sha256 checksum"
    actual=$(sha256sum "$work/dl/$asset" | awk '{ print $1 }')
    [ "$actual" = "$expected" ] \
        || die "checksum mismatch for $asset: expected $expected, got $actual. Nothing was installed."
    say "Checksum OK ($actual)"

    tar -xzf "$work/dl/$asset" -C "$work/out" --no-same-owner agentsview \
        || die "$asset does not contain an agentsview binary"
    [ -f "$work/out/agentsview" ] && [ ! -L "$work/out/agentsview" ] \
        || die "agentsview in $asset is not a regular file"
    got=$("$work/out/agentsview" --version 2>/dev/null | awk '{ sub(/^v/, "", $2); print $2; exit }') || got=
    [ "$got" = "$version" ] || die "the downloaded binary reports version '${got:-?}', expected $version"

    say "Installing to $bin"
    mkdir -p "$bin_dir"
    # Copy beside the target, then rename over it, so a running server keeps its old inode
    install -m 755 "$work/out/agentsview" "$bin_dir/.agentsview.new"
    mv -f "$bin_dir/.agentsview.new" "$bin"
    binary_changed=1
fi

# ── 3. systemd user unit ──────────────────────────────────────────────────────
unit_changed=0
rendered=$(sed "s/@PORT@/$port/g" "$template")
if [ -f "$service_file" ] && [ "$(cat "$service_file")" = "$rendered" ]; then
    say "$service_file is up to date"
else
    say "Writing $service_file (127.0.0.1:$port)"
    if [ "$dry" = 1 ]; then
        echo "+ write $template to $service_file with port $port"
    else
        mkdir -p "$service_dir"
        printf '%s\n' "$rendered" > "$service_file"
    fi
    unit_changed=1
    say "Reloading systemd user daemon..."
    run systemctl --user daemon-reload
fi

# ── 4. Start ──────────────────────────────────────────────────────────────────
if systemctl --user is-active --quiet "$UNIT" 2>/dev/null; then
    if [ "$binary_changed" = 1 ] || [ "$unit_changed" = 1 ]; then
        say "Restarting $UNIT"
        run systemctl --user restart "$UNIT"
    else
        say "$UNIT is running"
    fi
    run systemctl --user enable --quiet "$UNIT"
else
    if command -v ss >/dev/null 2>&1 && [ -n "$(ss -Htln "sport = :$port" 2>/dev/null)" ]; then
        die "something else is already listening on port $port; pick another with --port"
    fi
    say "Enabling and starting $UNIT"
    run systemctl --user enable --now "$UNIT"
fi

url="http://127.0.0.1:$port"
if [ "$dry" = 0 ]; then
    say "Waiting for $url"
    up=0
    for _ in $(seq 1 30); do
        if curl -fs -o /dev/null --max-time 2 "$url/"; then up=1; break; fi
        systemctl --user is-failed --quiet "$UNIT" 2>/dev/null && break
        sleep 1
    done
    [ "$up" = 1 ] || warn "$url is not answering yet (first sync can take a while): journalctl --user -u $UNIT -f"
fi

printf '\n'
say "agentsview setup complete!"
echo "  Web UI:  $url"
echo "  Status:  systemctl --user status $UNIT"
echo "  Logs:    journalctl --user -u $UNIT -f"
echo "  Update:  rerun mise run services:agentsview"
