#!/usr/bin/env bash
#MISE description="Stop agentsview, back up its normalized session data to a compressed archive, and restart it"
#USAGE flag "--dest <dir>" default="." help="Directory to write the backup archive into; relative paths are taken from where you run the task"
#USAGE flag "-n --dry-run" help="Preview what would be backed up without stopping the service or writing anything"
set -euo pipefail

say()  { printf '\033[1;34m::\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33mwarning:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31merror:\033[0m %s\n' "$*" >&2; exit 1; }
run()  { if [ "$dry" = 1 ]; then echo "+ $*"; else "$@"; fi; }

dry=0
dest=${usage_dest:-.}
[[ "${usage_dry_run:-false}" == "true" ]] && dry=1

while [ $# -gt 0 ]; do
    case "$1" in
        --dest)       dest=${2:?--dest needs a value}; shift ;;
        --dest=*)     dest=${1#--dest=} ;;
        -n|--dry-run) dry=1 ;;
    esac
    shift
done

UNIT=agentsview.service
data_dir="${AGENTSVIEW_DATA_DIR:-$HOME/.agentsview}"
bin="$HOME/.local/bin/agentsview"

# mise runs tasks from the repo root; resolve relative paths against the caller's directory
case "$dest" in
    /*) ;;
    *)  dest="${MISE_ORIGINAL_CWD:-$PWD}/$dest" ;;
esac
dest=$(realpath -m -- "$dest")

# What a restore needs (configuration docs: "When you back up your data, include ...").
# Left out on purpose: lock files, logs, daemon runtime records, scratch/tmp dirs, the
# update-check cache, and the usage-cache-*.db / usage-postgres/ aggregates, which
# agentsview rebuilds on demand.
keep=(
    sessions.db sessions.db-wal sessions.db-shm   # parsed session archive (SQLite, WAL mode)
    assets                                        # images stored outside SQLite
    uploads                                       # session files uploaded through the UI
    vectors.db vectors.db-wal vectors.db-shm      # semantic-search index, when enabled
    config.toml                                   # settings, project mapping rules, auth token
    telemetry-install-id telemetry-install-created  # installation identity
)

# ── Prerequisites ─────────────────────────────────────────────────────────────
[ -f "$data_dir/sessions.db" ] || die "no agentsview archive at $data_dir/sessions.db"
for tool in tar sha256sum df du; do
    command -v "$tool" >/dev/null 2>&1 || die "$tool is required"
done

# Which of those exist right now. Call again after stopping the service: a clean SQLite
# shutdown checkpoints sessions.db-wal into sessions.db and deletes the -wal/-shm files.
list_present() {
    present=()
    local item
    for item in "${keep[@]}"; do
        if [ -e "$data_dir/$item" ]; then present+=("$item"); fi
    done
}
list_present

if command -v zstd >/dev/null 2>&1; then
    ext=tar.zst; compress=(zstd -T0 -q)
else
    ext=tar.gz;  compress=(gzip -6)
fi

stamp=$(date +%Y%m%d-%H%M%S)
name="agentsview-backup-$(hostname -s 2>/dev/null || uname -n)-$stamp"
archive="$dest/$name.$ext"

size=$(cd "$data_dir" && du -scb -- "${present[@]}" | awk 'END { print $1 }')
say "Backing up $data_dir ($(numfmt --to=iec "$size" 2>/dev/null || echo "$size bytes")) to $archive"
[ "$dry" = 0 ] || say "Including: ${present[*]}"

service_active=0
if command -v systemctl >/dev/null 2>&1 && systemctl --user is-active --quiet "$UNIT" 2>/dev/null; then
    service_active=1
fi

if [ "$dry" = 1 ]; then
    [ "$service_active" = 1 ] && echo "+ systemctl --user stop $UNIT"
    echo "+ copy the files above into $dest/.agentsview-backup.*/$name/, with SHA256SUMS and RESTORE.txt"
    [ "$service_active" = 1 ] && echo "+ systemctl --user start $UNIT"
    echo "+ ${compress[*]} -> $archive"
    exit 0
fi

mkdir -p "$dest"
[ -w "$dest" ] || die "$dest is not writable"
# Staging copy plus archive both land on the destination filesystem
avail=$(df -B1 --output=avail "$dest" | tail -n 1 | tr -d ' ')
[ "$avail" -ge $((size * 2)) ] \
    || die "not enough space in $dest: need about $(numfmt --to=iec $((size * 2)) 2>/dev/null || echo $((size * 2))) bytes, have $(numfmt --to=iec "$avail" 2>/dev/null || echo "$avail")"

# The archive holds full transcripts and config.toml's auth token: keep everything private
umask 077
work=$(mktemp -d "$dest/.agentsview-backup.XXXXXX")
stopped=0
cleanup() {
    rm -rf "$work"
    if [ "$stopped" = 1 ]; then
        say "Starting $UNIT again"
        systemctl --user start "$UNIT" || warn "$UNIT did not start: journalctl --user -u $UNIT"
    fi
}
trap cleanup EXIT

# ── 1. Stop the writer ────────────────────────────────────────────────────────
if [ "$service_active" = 1 ]; then
    say "Stopping $UNIT"
    systemctl --user stop "$UNIT"
    stopped=1
else
    say "$UNIT is not running; it stays stopped"
fi
# A background daemon started by an earlier `agentsview` CLI call would still be writing
if pgrep -u "$(id -u)" -x agentsview >/dev/null 2>&1; then
    die "another agentsview process is still running ($(pgrep -u "$(id -u)" -x agentsview | tr '\n' ' ')); stop it with: agentsview daemon stop"
fi

# ── 2. Copy into the backup directory ─────────────────────────────────────────
list_present
[ -f "$data_dir/sessions.db" ] || die "$data_dir/sessions.db disappeared after stopping $UNIT"
stage="$work/$name"
mkdir -p "$stage"
say "Copying into $name/: ${present[*]}"
for item in "${present[@]}"; do
    cp -a -- "$data_dir/$item" "$stage/"
done

# ── 3. Bring the service back before the slow part ────────────────────────────
if [ "$stopped" = 1 ]; then
    say "Starting $UNIT"
    systemctl --user start "$UNIT" || warn "$UNIT did not start: journalctl --user -u $UNIT"
    stopped=0
fi

# ── 4. Check, describe, compress ──────────────────────────────────────────────
if command -v sqlite3 >/dev/null 2>&1; then
    say "Checking the copied database"
    check=$(sqlite3 "$stage/sessions.db" 'PRAGMA quick_check;' 2>&1 | head -n 5) || true
    if [ "$check" = ok ]; then
        say "sessions.db quick_check: ok"
    else
        warn "sessions.db quick_check did not return ok: $check"
    fi
fi

version=$("$bin" --version 2>/dev/null | head -n 1) || version=unknown
{
    echo "agentsview backup"
    echo "created:   $(date -Iseconds)"
    echo "host:      $(uname -n)"
    echo "data dir:  $data_dir"
    echo "version:   $version"
    echo
    echo "Normalized agentsview data only; the agents' own session files are not included."
    echo
    echo "Restore on any host with mise-dots (verifies, swaps the data dir, restarts the service):"
    echo "  mise run services:agentsview:restore <this archive>"
    echo
    echo "Or by hand:"
    echo "  1. Install agentsview (mise run services:agentsview) and stop it:"
    echo "       systemctl --user stop agentsview"
    echo "  2. Check the files:  sha256sum -c SHA256SUMS   (run inside this directory)"
    echo "  3. Move the existing data directory aside, so no stale sessions.db-wal or usage cache"
    echo "     from that host is mixed in:  mv ~/.agentsview ~/.agentsview.pre-restore"
    echo "  4. Copy everything except SHA256SUMS and RESTORE.txt into a fresh ~/.agentsview/"
    echo "     (or \$AGENTSVIEW_DATA_DIR):"
    echo "       mkdir -m 700 ~/.agentsview && cp -a sessions.db* assets uploads vectors.db* config.toml telemetry-install-* ~/.agentsview/ 2>/dev/null"
    echo "  5. systemctl --user start agentsview"
    echo
    echo "Retire the old host's instance: the copied telemetry-install-id makes this the same installation."
} > "$stage/RESTORE.txt"
(cd "$stage" && find . -type f ! -name SHA256SUMS ! -name RESTORE.txt -printf '%P\0' \
    | sort -z | xargs -0 sha256sum > SHA256SUMS)

say "Compressing with ${compress[0]}"
tar -C "$work" -cf - "$name" | "${compress[@]}" > "$work/$name.$ext.partial"
mv -f "$work/$name.$ext.partial" "$archive"
chmod 600 "$archive"

printf '\n'
say "Backup written: $archive ($(du -h "$archive" | cut -f1))"
warn "it contains your full session transcripts and config.toml's auth token: store it somewhere safe"
