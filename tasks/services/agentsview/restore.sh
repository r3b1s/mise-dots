#!/usr/bin/env bash
#MISE description="Restore agentsview's normalized session data from a services:agentsview:backup archive"
#USAGE arg "<archive>" help="Backup archive (.tar.zst or .tar.gz) written by services:agentsview:backup; relative paths are taken from where you run the task"
#USAGE flag "-n --dry-run" help="Unpack and verify the archive, then show what would change, without touching the service or data"
set -euo pipefail

say()  { printf '\033[1;34m::\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33mwarning:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31merror:\033[0m %s\n' "$*" >&2; exit 1; }

dry=0
archive=${usage_archive:-}
[[ "${usage_dry_run:-false}" == "true" ]] && dry=1

while [ $# -gt 0 ]; do
    case "$1" in
        -n|--dry-run) dry=1 ;;
        -*)           ;;
        *)            [ -n "$archive" ] || archive=$1 ;;
    esac
    shift
done

[ -n "$archive" ] || die "usage: mise run services:agentsview:restore <archive>"

UNIT=agentsview.service
data_dir="${AGENTSVIEW_DATA_DIR:-$HOME/.agentsview}"
data_dir=$(realpath -m -- "$data_dir")
bin="$HOME/.local/bin/agentsview"

# mise runs tasks from the repo root; resolve relative paths against the caller's directory
case "$archive" in
    /*) ;;
    *)  archive="${MISE_ORIGINAL_CWD:-$PWD}/$archive" ;;
esac
archive=$(realpath -m -- "$archive")

# ── Prerequisites ─────────────────────────────────────────────────────────────
[ -f "$archive" ] || die "no such archive: $archive"
for tool in tar sha256sum; do
    command -v "$tool" >/dev/null 2>&1 || die "$tool is required"
done
case "$archive" in
    *.tar.zst)         command -v zstd >/dev/null 2>&1 || die "zstd is required for $archive"
                       decompress=(-I zstd) ;;
    *.tar.gz|*.tgz)    decompress=(-z) ;;
    *)                 die "expected a .tar.zst or .tar.gz archive from services:agentsview:backup" ;;
esac

# ── 1. Unpack beside the data directory and verify ────────────────────────────
# Same filesystem as the data directory, so the final swap is a rename, not a copy
umask 077
parent=$(dirname -- "$data_dir")
mkdir -p "$parent"
work=$(mktemp -d "$parent/.agentsview-restore.XXXXXX")

service_stopped=0
moved_aside=
restored=0
cleanup() {
    if [ -n "$moved_aside" ] && [ "$restored" = 0 ]; then
        warn "restore did not finish; putting the previous data directory back"
        rm -rf -- "$data_dir"
        mv -- "$moved_aside" "$data_dir" || warn "could not move $moved_aside back to $data_dir: do it by hand"
    fi
    rm -rf -- "$work"
    if [ "$service_stopped" = 1 ]; then
        say "Starting $UNIT"
        systemctl --user start "$UNIT" || warn "$UNIT did not start: journalctl --user -u $UNIT"
    fi
}
trap cleanup EXIT

say "Unpacking $archive"
tar "${decompress[@]}" -xf "$archive" -C "$work" --no-same-owner --no-same-permissions \
    || die "could not unpack $archive"

mapfile -t tops < <(find "$work" -mindepth 1 -maxdepth 1 -printf '%f\n')
[ "${#tops[@]}" = 1 ] && [[ ${tops[0]} == agentsview-backup-* ]] && [ -d "$work/${tops[0]}" ] \
    || die "$archive is not a services:agentsview:backup archive (expected one agentsview-backup-* directory)"
stage="$work/${tops[0]}"

[ -z "$(find "$stage" ! -type f ! -type d -print -quit)" ] \
    || die "the archive contains symlinks or special files; refusing to restore it"
for f in SHA256SUMS RESTORE.txt sessions.db; do
    [ -f "$stage/$f" ] || die "the archive has no $f; refusing to restore it"
done

say "Verifying checksums"
(cd "$stage" && sha256sum --quiet --strict -c SHA256SUMS) \
    || die "checksum verification failed: the archive is damaged or was modified"
# Every restored file must be one the backup listed
listed=$(cd "$stage" && sed -E 's/^[0-9a-f]{64} [ *]//' SHA256SUMS | sort)
present=$(cd "$stage" && find . -type f ! -name SHA256SUMS ! -name RESTORE.txt -printf '%P\n' | sort)
[ "$listed" = "$present" ] || die "the archive contains files that SHA256SUMS does not list; refusing to restore it"
say "All $(wc -l <<<"$present") files match SHA256SUMS"

field() { awk -v k="$1:" '$1 == k { $1 = ""; sub(/^ +/, ""); print; exit }' "$stage/RESTORE.txt"; }
backup_host=$(field host)
backup_created=$(field created)
backup_version=$(field version | awk '{ sub(/^v/, "", $2); print $2 }')
say "Backup of ${backup_host:-?} from ${backup_created:-?} (agentsview ${backup_version:-?})"

installed=
if [ -x "$bin" ]; then
    installed=$("$bin" --version 2>/dev/null | awk '{ sub(/^v/, "", $2); print $2; exit }') || installed=
fi
if [ -z "$installed" ]; then
    warn "agentsview is not installed at $bin; install it afterwards with: mise run services:agentsview"
elif [ -n "$backup_version" ] && [ "$(printf '%s\n%s\n' "$installed" "$backup_version" | sort -V | head -n 1)" != "$backup_version" ]; then
    warn "installed agentsview $installed is older than the backup's $backup_version and may not read its database; update with: mise run services:agentsview"
fi
if [ -n "$backup_host" ] && [ "$backup_host" != "$(uname -n)" ]; then
    warn "this backup comes from $backup_host: it carries that installation's identity, so retire agentsview there"
fi

stamp=$(date +%Y%m%d-%H%M%S)
aside="$data_dir.pre-restore-$stamp"

service_active=0
if command -v systemctl >/dev/null 2>&1 && systemctl --user is-active --quiet "$UNIT" 2>/dev/null; then
    service_active=1
fi

if [ "$dry" = 1 ]; then
    [ "$service_active" = 1 ] && echo "+ systemctl --user stop $UNIT"
    [ -e "$data_dir" ] && echo "+ mv $data_dir $aside"
    echo "+ install the verified files as $data_dir: $(tr '\n' ' ' <<<"$present")"
    [ "$service_active" = 1 ] && echo "+ systemctl --user start $UNIT"
    exit 0
fi

# ── 2. Stop the writer ────────────────────────────────────────────────────────
if [ "$service_active" = 1 ]; then
    say "Stopping $UNIT"
    systemctl --user stop "$UNIT"
    service_stopped=1
fi
if pgrep -u "$(id -u)" -x agentsview >/dev/null 2>&1; then
    die "another agentsview process is still running ($(pgrep -u "$(id -u)" -x agentsview | tr '\n' ' ')); stop it with: agentsview daemon stop"
fi

# ── 3. Swap the data directory ────────────────────────────────────────────────
rm -f -- "$stage/SHA256SUMS" "$stage/RESTORE.txt"
chmod 700 "$stage"
if [ -e "$data_dir" ]; then
    say "Moving the current data to $aside"
    mv -- "$data_dir" "$aside"
    moved_aside=$aside
fi
mv -- "$stage" "$data_dir"
restored=1
say "Restored $data_dir"

# ── 4. Start again ────────────────────────────────────────────────────────────
if [ "$service_stopped" = 1 ]; then
    say "Starting $UNIT"
    service_stopped=0
    systemctl --user start "$UNIT" || warn "$UNIT did not start: journalctl --user -u $UNIT"
    sleep 2
    systemctl --user is-active --quiet "$UNIT" \
        || warn "$UNIT is not running after the restore: journalctl --user -u $UNIT"
elif [ -f "${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/$UNIT" ]; then
    say "$UNIT was not running; start it with: systemctl --user start agentsview"
else
    say "Set up the service with: mise run services:agentsview"
fi

printf '\n'
say "agentsview data restored from $(basename -- "$archive")"
if [ -n "$moved_aside" ]; then
    echo "  Previous data kept at: $moved_aside"
    echo "  Delete it once the restored archive looks right: rm -rf '$moved_aside'"
fi
