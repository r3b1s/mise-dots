#!/usr/bin/env bash
#MISE description="Add the Chaotic-AUR repository to pacman (Arch, CachyOS, Omarchy)"
#MISE alias="repos:chaotic-aur"
#USAGE flag "-n --dry-run" help="Preview actions without modifying the system"
#USAGE flag "--no-upgrade" help="Skip the final full system upgrade (pacman -Syu)"
set -euo pipefail

# Follows https://aur.chaotic.cx/docs#setup. Each step is skipped when already done.

source "${MISE_TASK_DIR}/../../../lib/common.sh"
require_arch

KEY_ID=3056513887B78AEB
KEYSERVER=keyserver.ubuntu.com
CDN=https://cdn-mirror.chaotic.cx/chaotic-aur
PACMAN_CONF=/etc/pacman.conf
MIRRORLIST=/etc/pacman.d/chaotic-mirrorlist

say()  { printf '\033[1;34m::\033[0m %s\n' "$*"; }
run()  { if [[ "$dry" == 1 ]]; then echo "+ $*"; else "$@"; fi; }

dry=0
upgrade=1
[[ "${usage_dry_run:-false}" == "true" ]] && dry=1
[[ "${usage_no_upgrade:-false}" == "true" ]] && upgrade=0

SUDO=
[[ "$(id -u)" -ne 0 ]] && SUDO=sudo

# 1. Primary signing key
# The pacman keyring is root-only, so the check itself needs sudo.
if $SUDO pacman-key --list-keys "$KEY_ID" &>/dev/null; then
  say "Chaotic-AUR key ${KEY_ID} already in keyring"
else
  say "Importing and locally signing Chaotic-AUR key ${KEY_ID}"
  run $SUDO pacman-key --recv-key "$KEY_ID" --keyserver "$KEYSERVER"
  run $SUDO pacman-key --lsign-key "$KEY_ID"
fi

# 2. Keyring and mirrorlist packages
for pkg in chaotic-keyring chaotic-mirrorlist; do
  if pacman -Q "$pkg" &>/dev/null; then
    say "${pkg} already installed"
  else
    say "Installing ${pkg}"
    run $SUDO pacman -U --noconfirm "${CDN}/${pkg}.pkg.tar.zst"
  fi
done

# 3. Repository entry in pacman.conf
if grep -qE '^\s*\[chaotic-aur\]' "$PACMAN_CONF"; then
  say "[chaotic-aur] already present in ${PACMAN_CONF}"
else
  say "Appending [chaotic-aur] to ${PACMAN_CONF}"
  if [[ "$dry" == 1 ]]; then
    printf '+ append to %s:\n[chaotic-aur]\nInclude = %s\n' "$PACMAN_CONF" "$MIRRORLIST"
  else
    printf '\n[chaotic-aur]\nInclude = %s\n' "$MIRRORLIST" | $SUDO tee -a "$PACMAN_CONF" >/dev/null
  fi
fi

# 4. Sync and full upgrade (never a partial -Sy).
# Omarchy blocks direct `pacman -Syu` via a pre-transaction hook; its upgrades
# must go through `omarchy update` (snapshot, migrations, hooks).
if command -v omarchy &>/dev/null; then
  upgrade_cmd=(omarchy update)
else
  upgrade_cmd=($SUDO pacman -Syu)
fi

if [[ "$upgrade" == 1 ]]; then
  say "Syncing databases and upgrading the system (${upgrade_cmd[*]})"
  run "${upgrade_cmd[@]}"
else
  say "Skipping upgrade; run '${upgrade_cmd[*]}' before installing from chaotic-aur"
fi
