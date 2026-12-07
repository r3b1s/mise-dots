#!/usr/bin/env bash
#MISE description="Move the containerized (Podman Quadlet) Syncthing to the native package, keeping its device ID, config and index"
#USAGE flag "-n --dry-run" help="Preview actions without modifying the system"
set -euo pipefail

# One-shot migration off the retired Quadlet setup, whose pasta networking
# stalled block transfers between hosts. Delete this task once every host has
# run it.

source "${MISE_TASK_DIR}/../../../lib/common.sh"
require_arch

say()  { printf '\033[1;34m::\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33mwarning:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31merror:\033[0m %s\n' "$*" >&2; exit 1; }
run()  { if [ "$dry" = 1 ]; then echo "+ $*"; else "$@"; fi; }

dry=0
[[ "${usage_dry_run:-false}" == "true" ]] && dry=1
for arg in "$@"; do
    case "$arg" in
        -n|--dry-run) dry=1 ;;
    esac
done

if [ "$(id -u)" -eq 0 ]; then
    die "run this as your own user, not root"
fi

UNIT=syncthing.service
IMAGE=docker.io/syncthing/syncthing:2
quadlet="${XDG_CONFIG_HOME:-$HOME/.config}/containers/systemd/syncthing.container"
# The container's /var/syncthing; STHOMEDIR put config, keys and index in config/.
old_root="$HOME/.local/share/syncthing-container"
old="$old_root/config"

if [ ! -f "$quadlet" ] && [ ! -d "$old" ]; then
    say "no containerized Syncthing here (no $quadlet, no $old); nothing to migrate"
    say "for a native setup run: mise run services:syncthing"
    exit 0
fi

# ── Package first, so the service is down only for the copy ───────────────────
if ! pacman -Q syncthing >/dev/null 2>&1; then
    say "installing syncthing"
    run sudo pacman -S --needed --noconfirm syncthing
fi

if command -v syncthing >/dev/null 2>&1; then
    new_cfg=$(syncthing paths | awk '/^Configuration file:/ { getline; sub(/^[ \t]+/, ""); print; exit }')
    new=$(dirname -- "$new_cfg")
else
    new="${XDG_STATE_HOME:-$HOME/.local/state}/syncthing"   # dry run before install
fi

if [ -d "$old" ]; then
    [ -f "$old/config.xml" ] && [ -f "$old/cert.pem" ] && [ -f "$old/key.pem" ] ||
        die "$old has no config.xml, cert.pem or key.pem; not a Syncthing home"
    [ ! -e "$new/config.xml" ] ||
        die "$new already has a config.xml; refusing to overwrite it with $old (move one of them aside first)"
    old_id=$(syncthing device-id --home "$old" 2>/dev/null || true)
    say "migrating device ${old_id:-(unknown ID)}: $old -> $new"
fi

# ── Stop the container and drop its unit ──────────────────────────────────────
# The Quadlet generator's syncthing.service shadows the package's unit of the
# same name until the .container file is gone.
if [ -f "$quadlet" ]; then
    if systemctl --user -q is-active "$UNIT" 2>/dev/null; then
        say "stopping the containerized $UNIT"
        run systemctl --user stop "$UNIT"
    fi
    say "removing $quadlet"
    run rm -f "$quadlet"
    run systemctl --user daemon-reload
fi
run podman rm --force --ignore syncthing

if [ "$dry" = 0 ]; then
    fragment=$(systemctl --user show -P FragmentPath "$UNIT")
    [ "$fragment" = /usr/lib/systemd/user/syncthing.service ] ||
        die "$UNIT still resolves to ${fragment:-nothing}, not the package's unit"
fi

# ── Move the state ────────────────────────────────────────────────────────────
# Same Syncthing version, same layout: config.xml, keys and index-v2/ copy
# as-is. Folder paths need no rewriting because the container mounted ~/Sync
# at the same path inside.
if [ -d "$old" ]; then
    run mkdir -p "$new"
    run chmod 700 "$new"
    run cp -a "$old/." "$new/"
    run rm -f "$new/syncthing.lock"
    if [ "$dry" = 0 ]; then
        rm -f "$new"/support-bundle-*.zip
        new_id=$(syncthing device-id --home "$new")
        [ -z "$old_id" ] || [ "$new_id" = "$old_id" ] ||
            die "device ID changed in the copy ($old_id -> $new_id); the old state is untouched in $old"
    fi
    backup="$old_root.migrated-$(date +%Y%m%d-%H%M%S)"
    say "keeping the old state as $backup"
    run mv "$old_root" "$backup"
fi

if [ "$dry" = 0 ]; then
    sed -n 's|.*<folder [^>]* path="\([^"]*\)".*|\1|p' "$new/config.xml" | while IFS= read -r p; do
        [ -n "$p" ] || continue   # the <defaults> folder template
        p=${p/#\~/$HOME}
        [ -d "$p" ] || warn "folder path $p does not exist on this host"
    done
fi

# ── Start the native service with the same settings ───────────────────────────
say "handing over to services:syncthing"
# A dry run has left the Quadlet in place, which setup.sh refuses to run past.
run "${MISE_TASK_DIR}/setup.sh"

# ── Clean up the image once the native service is up ──────────────────────────
if podman image exists "$IMAGE" 2>/dev/null; then
    say "removing the $IMAGE image"
    run podman image rm "$IMAGE" || warn "could not remove $IMAGE; remove it by hand"
fi

say "migrated. Old state: ${backup:-(none)}; delete it once syncing looks right."
