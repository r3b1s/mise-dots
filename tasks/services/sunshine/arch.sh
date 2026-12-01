#!/usr/bin/env bash
#MISE description="Opt in to Sunshine GameStream server on vanilla Arch Linux (LizardByte repo)"
#USAGE flag "--remove" help="Stop service, remove autostart hooks, LizardByte repo, and uninstall sunshine"
#USAGE flag "-n --dry-run" help="Preview actions without modifying system"
set -euo pipefail

MISE_TASK_DIR="${MISE_TASK_DIR:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)}"
# shellcheck source=../../../lib/common.sh
source "${MISE_TASK_DIR}/../../../lib/common.sh"
require_arch

readonly PACMAN_CONF="/etc/pacman.conf"
readonly BEGIN='# >>> mise-dots lizardbyte >>>'
readonly END='# <<< mise-dots lizardbyte <<<'
readonly LEGACY_BEGIN='# >>> cachy-dots lizardbyte >>>'
readonly LEGACY_END='# <<< cachy-dots lizardbyte <<<'

readonly CONFIG_DIR="${CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}}"
readonly BIN_DIR="${BIN_DIR:-$HOME/.local/bin}"
readonly SERVICE_SRC="${MISE_TASK_DIR}/../../../lib/services/sunshine/sunshine.service"
readonly SERVICE_DST="$CONFIG_DIR/systemd/user/sunshine.service"
readonly LAUNCHER_SRC="${MISE_TASK_DIR}/../../../lib/services/sunshine/sunshine-launch.sh"
readonly LAUNCHER_DST="$BIN_DIR/sunshine-launch"
readonly I3_SERVICES="$CONFIG_DIR/i3/conf.d/06-services.conf"
readonly HYPR_SERVICES="$CONFIG_DIR/hypr/cachy-services.lua"
readonly SUNSHINE_CONF="$CONFIG_DIR/sunshine/sunshine.conf"

DRY_RUN=0
REMOVE=0

[[ "${usage_remove:-false}" == "true" ]] && REMOVE=1
[[ "${usage_dry_run:-false}" == "true" ]] && DRY_RUN=1

usage() {
  cat <<'EOF'
Usage: mise run services:sunshine:arch [-- [OPTIONS]]

Idempotently configures LizardByte's official pacman repository, installs
lizardbyte/sunshine, sets up the targetless systemd user unit
(~/.config/systemd/user/sunshine.service), and adds i3/Hyprland autostart hooks.

Options:
  -n, --dry-run   Preview actions without modifying system
      --remove    Stop service, remove autostart hooks, LizardByte repo, and package
  -h, --help      Show this help message
EOF
}

say()  { printf '\033[1;34m::\033[0m %s\n' "$*"; }
info() { printf '  %-16s %s\n' "$1" "$2"; }
warn() { printf '\033[1;33mwarning:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31merror:\033[0m %s\n' "$*" >&2; exit 1; }

if [[ "$(id -u)" -eq 0 ]]; then
  die "run as your normal user, not root"
fi

while (( $# > 0 )); do
  case "$1" in
    -n|--dry-run) DRY_RUN=1; shift ;;
    --remove)     REMOVE=1; shift ;;
    -h|--help)    usage; exit 0 ;;
    *)            usage >&2; die "unknown argument: $1" ;;
  esac
done

copy_file() {
  local src="$1"
  local dest="$2"
  local mode="${3:-0644}"

  [[ -f "$src" ]] || die "source file not found: $src"

  if (( DRY_RUN )); then
    if [[ -L "$dest" ]]; then
      info "[symlink->file]" "$dest (would replace symlink with copy)"
    elif [[ -f "$dest" ]] && cmp -s "$src" "$dest"; then
      info "[up-to-date]" "$dest"
    elif [[ -f "$dest" ]]; then
      info "[would-update]" "$dest"
    else
      info "[would-install]" "$dest"
    fi
    return 0
  fi

  mkdir -p "$(dirname -- "$dest")"
  [[ -L "$dest" ]] && rm -f "$dest"

  local current_mode=""
  [[ -e "$dest" ]] && current_mode="$(stat -c '%a' "$dest" 2>/dev/null || true)"
  local norm_mode="${mode#0}"

  if [[ -f "$dest" ]] && cmp -s "$src" "$dest" && [[ "$current_mode" == "$norm_mode" ]]; then
    info "[up-to-date]" "$dest"
  else
    local status="[installed]"
    [[ -f "$dest" ]] && status="[updated]"
    install -m "$mode" "$src" "$dest"
    info "$status" "$dest"
  fi
}

remove_path() {
  local target="$1"
  if [[ -e "$target" || -L "$target" ]]; then
    if (( DRY_RUN )); then
      info "[would-remove]" "$target"
    else
      rm -rf "$target"
      info "[removed]" "$target"
    fi
  else
    info "[absent]" "$target"
  fi
}

install_package() {
  command -v pacman >/dev/null 2>&1 || die "pacman not found: this task is for Arch Linux systems"

  if pacman -Qq sunshine >/dev/null 2>&1; then
    info "[up-to-date]" "sunshine package"
    return 0
  fi

  if ! pacman-conf --repo-list 2>/dev/null | grep -qx 'lizardbyte'; then
    if (( DRY_RUN )); then
      info "[would-update]" "$PACMAN_CONF (append [lizardbyte])"
    else
      sudo cp -a "$PACMAN_CONF" "$PACMAN_CONF.bak.$(date +%s)"
      printf '\n%s\n[lizardbyte]\nSigLevel = Optional\nServer = https://github.com/LizardByte/pacman-repo/releases/latest/download\n%s\n' \
        "$BEGIN" "$END" | sudo tee -a "$PACMAN_CONF" >/dev/null
      info "[updated]" "$PACMAN_CONF (added [lizardbyte])"
    fi
  else
    info "[up-to-date]" "$PACMAN_CONF ([lizardbyte])"
  fi

  local dbpath
  dbpath=$(pacman-conf DBPath 2>/dev/null || echo /var/lib/pacman/)
  if [[ ! -f "${dbpath%/}/sync/lizardbyte.db" ]]; then
    if (( DRY_RUN )); then
      info "[would-run]" "sudo pacman --config <[lizardbyte] alone> -Sy"
    else
      local tmpconf
      tmpconf=$(mktemp)
      trap 'rm -f "$tmpconf"' RETURN
      printf '[options]\nDBPath = %s\nArchitecture = auto\nSigLevel = Optional\n\n[lizardbyte]\nServer = https://github.com/LizardByte/pacman-repo/releases/latest/download\n' \
        "$dbpath" > "$tmpconf"
      sudo pacman --config "$tmpconf" -Sy
      info "[synced]" "lizardbyte sync database"
    fi
  fi

  if (( DRY_RUN )); then
    info "[would-install]" "lizardbyte/sunshine (via pacman)"
  else
    sudo pacman -S --needed --noconfirm lizardbyte/sunshine
    info "[installed]" "lizardbyte/sunshine"
  fi
}

ensure_uinput() {
  if [[ -e /dev/uinput ]]; then
    info "[up-to-date]" "/dev/uinput"
    return 0
  fi

  if command -v modprobe >/dev/null 2>&1; then
    if (( DRY_RUN )); then
      info "[would-run]" "sudo modprobe uinput"
    else
      sudo modprobe uinput 2>/dev/null || warn "failed to load uinput kernel module"
    fi
  fi
}

install_service() {
  copy_file "$LAUNCHER_SRC" "$LAUNCHER_DST" 0755

  local changed=0
  if [[ ! -f "$SERVICE_DST" ]] || [[ -L "$SERVICE_DST" ]] \
    || ! cmp -s "$SERVICE_SRC" "$SERVICE_DST" \
    || [[ "$(stat -c '%a' "$SERVICE_DST" 2>/dev/null || true)" != "644" ]]; then
    changed=1
  fi

  copy_file "$SERVICE_SRC" "$SERVICE_DST" 0644

  if (( changed )) && (( ! DRY_RUN )) && command -v systemctl >/dev/null 2>&1; then
    systemctl --user daemon-reload
    info "[reloaded]" "systemd user daemon"
  fi
}

ensure_session_autostarts() {
  if [[ -f "$I3_SERVICES" ]] && grep -qF "sunshine.service" "$I3_SERVICES"; then
    info "[up-to-date]" "$I3_SERVICES"
  elif (( DRY_RUN )); then
    info "[would-update]" "$I3_SERVICES (add sunshine.service)"
  else
    mkdir -p "$(dirname -- "$I3_SERVICES")"
    if [[ ! -f "$I3_SERVICES" ]]; then
      printf '# Opt-in service autostarts (managed by tasks/services/*)\n' > "$I3_SERVICES"
    fi
    printf 'exec --no-startup-id systemctl --user start sunshine.service\n' >> "$I3_SERVICES"
    info "[updated]" "$I3_SERVICES"
  fi

  if [[ -f "$HYPR_SERVICES" ]] && grep -qF "sunshine.service" "$HYPR_SERVICES"; then
    info "[up-to-date]" "$HYPR_SERVICES"
  elif (( DRY_RUN )); then
    info "[would-update]" "$HYPR_SERVICES (add sunshine.service)"
  else
    mkdir -p "$(dirname -- "$HYPR_SERVICES")"
    if [[ ! -f "$HYPR_SERVICES" ]]; then
      printf '%s\n%s\n' \
        '-- Opt-in service autostarts (managed by tasks/services/*)' \
        '-- Sourced by ~/.config/hypr/cachy.lua during hyprland.start' > "$HYPR_SERVICES"
    fi
    printf 'hl.exec_cmd("systemctl --user start sunshine.service")\n' >> "$HYPR_SERVICES"
    info "[updated]" "$HYPR_SERVICES"
  fi
}

remove_session_autostarts() {
  if [[ -f "$I3_SERVICES" ]] && grep -qF "sunshine.service" "$I3_SERVICES"; then
    if (( DRY_RUN )); then
      info "[would-update]" "$I3_SERVICES (remove sunshine.service)"
    else
      sed -i '/sunshine\.service/d' "$I3_SERVICES"
      if ! grep -qvE '^[[:space:]]*(#.*)?$' "$I3_SERVICES"; then
        rm -f "$I3_SERVICES"
        info "[removed]" "$I3_SERVICES (empty)"
      else
        info "[updated]" "$I3_SERVICES"
      fi
    fi
  else
    info "[absent]" "sunshine.service in $I3_SERVICES"
  fi

  if [[ -f "$HYPR_SERVICES" ]] && grep -qF "sunshine.service" "$HYPR_SERVICES"; then
    if (( DRY_RUN )); then
      info "[would-update]" "$HYPR_SERVICES (remove sunshine.service)"
    else
      sed -i '/sunshine\.service/d' "$HYPR_SERVICES"
      if ! grep -qvE '^[[:space:]]*(--.*)?$' "$HYPR_SERVICES"; then
        rm -f "$HYPR_SERVICES"
        info "[removed]" "$HYPR_SERVICES (empty)"
      else
        info "[updated]" "$HYPR_SERVICES"
      fi
    fi
  else
    info "[absent]" "sunshine.service in $HYPR_SERVICES"
  fi
}

ensure_sunshine_conf() {
  if [[ -f "$SUNSHINE_CONF" ]]; then
    info "[up-to-date]" "$SUNSHINE_CONF"
    return 0
  fi

  local session="i3"
  local session_file="$CONFIG_DIR/cachy-dots/session"
  [[ -f "$session_file" ]] && session=$(cat "$session_file" 2>/dev/null || echo "i3")
  local want="x11"
  [[ "$session" == "hyprland" ]] && want="wlr"

  if (( DRY_RUN )); then
    info "[would-install]" "$SUNSHINE_CONF (capture = $want)"
  else
    mkdir -p "$(dirname -- "$SUNSHINE_CONF")"
    local tmp
    tmp="$(mktemp)"
    printf 'capture = %s\n' "$want" > "$tmp"
    install -m 0644 "$tmp" "$SUNSHINE_CONF"
    rm -f "$tmp"
    info "[installed]" "$SUNSHINE_CONF (capture = $want)"
  fi
}

remove_lizardbyte_repo() {
  local has_block=0
  if grep -qxF "$BEGIN" "$PACMAN_CONF" 2>/dev/null || grep -qxF "$LEGACY_BEGIN" "$PACMAN_CONF" 2>/dev/null; then
    has_block=1
  fi

  if (( has_block )); then
    if (( DRY_RUN )); then
      info "[would-update]" "$PACMAN_CONF (delete [lizardbyte] block)"
    else
      sudo cp -a "$PACMAN_CONF" "$PACMAN_CONF.bak.$(date +%s)"
      sudo sed -i "\|^$BEGIN\$|,\|^$END\$|d" "$PACMAN_CONF"
      sudo sed -i "\|^$LEGACY_BEGIN\$|,\|^$LEGACY_END\$|d" "$PACMAN_CONF"
      sudo sed -i -e :a -e '/^\n*$/{$d;N;ba' -e '}' "$PACMAN_CONF"
      info "[updated]" "$PACMAN_CONF (removed [lizardbyte])"
    fi
  else
    info "[absent]" "[lizardbyte] in $PACMAN_CONF"
  fi

  local dbpath
  dbpath=$(pacman-conf DBPath 2>/dev/null || echo /var/lib/pacman/)
  local dbfile="${dbpath%/}/sync/lizardbyte.db"
  if [[ -f "$dbfile" ]]; then
    if (( DRY_RUN )); then
      info "[would-remove]" "$dbfile"
    else
      sudo rm -f "$dbfile"
      info "[removed]" "$dbfile"
    fi
  fi
}

do_remove() {
  say "Removing Sunshine (Arch Linux) from $HOME"
  (( DRY_RUN )) && say "(Dry-run mode: no changes will be made)"

  if command -v systemctl >/dev/null 2>&1; then
    if (( DRY_RUN )); then
      info "[would-stop]" "sunshine.service"
    else
      systemctl --user stop sunshine.service 2>/dev/null || true
    fi
  fi

  local had_service=0
  [[ -e "$SERVICE_DST" || -L "$SERVICE_DST" ]] && had_service=1
  remove_path "$SERVICE_DST"
  remove_path "$LAUNCHER_DST"
  if (( had_service )) && (( ! DRY_RUN )) && command -v systemctl >/dev/null 2>&1; then
    systemctl --user daemon-reload 2>/dev/null || true
  fi

  remove_session_autostarts

  if command -v pacman >/dev/null 2>&1 && pacman -Qq sunshine >/dev/null 2>&1; then
    if (( DRY_RUN )); then
      info "[would-remove]" "sunshine package (via pacman)"
    else
      sudo pacman -Rns --noconfirm sunshine
      info "[removed]" "sunshine package"
    fi
  else
    info "[absent]" "sunshine package"
  fi

  remove_lizardbyte_repo

  info "[note]" "$CONFIG_DIR/sunshine was left intact"
  say "Sunshine uninstalled successfully."
}

do_install() {
  say "Installing Sunshine (Arch Linux) to $HOME"
  (( DRY_RUN )) && say "(Dry-run mode: no changes will be made)"

  say "Checking Sunshine package and uinput"
  install_package
  ensure_uinput

  say "Installing systemd user service"
  install_service

  say "Configuring graphical session autostarts"
  ensure_session_autostarts

  say "Configuring Sunshine capture method"
  ensure_sunshine_conf

  say "Done!"
}

if (( REMOVE )); then
  do_remove
else
  do_install
fi
