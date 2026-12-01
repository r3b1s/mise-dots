#!/usr/bin/env bash
#MISE description="Opt in to Sunshine GameStream server on Omarchy (omarchy repo)"
#USAGE flag "--remove" help="Stop service, remove Hyprland autostart, and uninstall sunshine"
#USAGE flag "-n --dry-run" help="Preview actions without modifying system"
set -euo pipefail

MISE_TASK_DIR="${MISE_TASK_DIR:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)}"
# shellcheck source=../../../lib/common.sh
source "${MISE_TASK_DIR}/../../../lib/common.sh"
require_arch

readonly CONFIG_DIR="${CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}}"
readonly BIN_DIR="${BIN_DIR:-$HOME/.local/bin}"
readonly SERVICE_SRC="${MISE_TASK_DIR}/../../../lib/services/sunshine/sunshine.service"
readonly SERVICE_DST="$CONFIG_DIR/systemd/user/sunshine.service"
readonly LAUNCHER_SRC="${MISE_TASK_DIR}/../../../lib/services/sunshine/sunshine-launch.sh"
readonly LAUNCHER_DST="$BIN_DIR/sunshine-launch"
readonly HYPR_AUTOSTART="$CONFIG_DIR/hypr/autostart.lua"
readonly AUTOSTART_LINE='o.exec_on_start("systemctl --user start sunshine.service")'
readonly SUNSHINE_CONF="$CONFIG_DIR/sunshine/sunshine.conf"

DRY_RUN=0
REMOVE=0

[[ "${usage_remove:-false}" == "true" ]] && REMOVE=1
[[ "${usage_dry_run:-false}" == "true" ]] && DRY_RUN=1

usage() {
  cat <<'EOF'
Usage: mise run services:sunshine:omarchy [-- [OPTIONS]]

Idempotently installs Sunshine (from omarchy/sunshine), the targetless systemd
user unit (~/.config/systemd/user/sunshine.service), Hyprland autostart
(~/.config/hypr/autostart.lua), and wlr capture configuration.

Options:
  -n, --dry-run   Preview actions without modifying system
      --remove    Stop service, remove Hyprland autostart, and uninstall sunshine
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

check_omarchy() {
  command -v pacman >/dev/null 2>&1 || die "pacman not found: this task is for Omarchy systems only"

  if grep -qxE 'ID="?omarchy"?' /etc/os-release 2>/dev/null \
    || [[ -f /usr/share/omarchy/version ]] \
    || [[ -f "$HOME/.local/share/omarchy/version" ]]; then
    return 0
  fi

  die "this task is for Omarchy systems only"
}

install_package() {
  if pacman -Qq sunshine >/dev/null 2>&1; then
    info "[up-to-date]" "sunshine package"
    return 0
  fi

  if ! pacman-conf --repo-list 2>/dev/null | grep -qx 'omarchy'; then
    die "omarchy repository not found in /etc/pacman.conf; refusing to fall back"
  fi

  if (( DRY_RUN )); then
    info "[would-install]" "omarchy/sunshine (via pacman)"
  else
    sudo pacman -S --needed --noconfirm omarchy/sunshine
    info "[installed]" "omarchy/sunshine"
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

ensure_hypr_autostart() {
  if [[ -f "$HYPR_AUTOSTART" ]] && grep -qF "sunshine.service" "$HYPR_AUTOSTART"; then
    info "[up-to-date]" "$HYPR_AUTOSTART"
    return 0
  fi

  if (( DRY_RUN )); then
    info "[would-update]" "$HYPR_AUTOSTART (add sunshine.service autostart)"
    return 0
  fi

  mkdir -p "$(dirname -- "$HYPR_AUTOSTART")"
  if [[ ! -f "$HYPR_AUTOSTART" ]]; then
    local tmp
    tmp="$(mktemp)"
    printf '%s\n' "$AUTOSTART_LINE" > "$tmp"
    install -m 0644 "$tmp" "$HYPR_AUTOSTART"
    rm -f "$tmp"
    info "[installed]" "$HYPR_AUTOSTART"
  else
    local tmp
    tmp="$(mktemp)"
    cat "$HYPR_AUTOSTART" > "$tmp"
    # Ensure a trailing newline before appending if the existing file is non-empty.
    if [[ -s "$tmp" ]] && [[ -n "$(tail -c 1 "$tmp" || true)" ]]; then
      printf '\n' >> "$tmp"
    fi
    printf '%s\n' "$AUTOSTART_LINE" >> "$tmp"
    install -m 0644 "$tmp" "$HYPR_AUTOSTART"
    rm -f "$tmp"
    info "[updated]" "$HYPR_AUTOSTART"
  fi
}

ensure_sunshine_conf() {
  if [[ ! -f "$SUNSHINE_CONF" ]]; then
    if (( DRY_RUN )); then
      info "[would-install]" "$SUNSHINE_CONF (capture = wlr)"
    else
      mkdir -p "$(dirname -- "$SUNSHINE_CONF")"
      local tmp
      tmp="$(mktemp)"
      printf 'capture = wlr\n' > "$tmp"
      install -m 0644 "$tmp" "$SUNSHINE_CONF"
      rm -f "$tmp"
      info "[installed]" "$SUNSHINE_CONF (capture = wlr)"
    fi
    return 0
  fi

  if grep -qxE '[[:space:]]*capture[[:space:]]*=[[:space:]]*x11[[:space:]]*' "$SUNSHINE_CONF"; then
    if (( DRY_RUN )); then
      info "[would-update]" "$SUNSHINE_CONF (capture = x11 -> wlr)"
    else
      local tmp
      tmp="$(mktemp)"
      sed -E 's/^[[:space:]]*capture[[:space:]]*=[[:space:]]*x11[[:space:]]*$/capture = wlr/' "$SUNSHINE_CONF" > "$tmp"
      install -m 0644 "$tmp" "$SUNSHINE_CONF"
      rm -f "$tmp"
      info "[updated]" "$SUNSHINE_CONF (capture = wlr)"
    fi
  else
    info "[up-to-date]" "$SUNSHINE_CONF"
  fi
}

do_remove() {
  say "Removing Sunshine (Omarchy) from $HOME"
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

  if [[ -f "$HYPR_AUTOSTART" ]] && grep -qF "sunshine.service" "$HYPR_AUTOSTART"; then
    if (( DRY_RUN )); then
      info "[would-update]" "$HYPR_AUTOSTART (remove sunshine.service autostart)"
    else
      local tmp
      tmp="$(mktemp)"
      sed '/sunshine\.service/d' "$HYPR_AUTOSTART" > "$tmp"
      install -m 0644 "$tmp" "$HYPR_AUTOSTART"
      rm -f "$tmp"
      info "[updated]" "$HYPR_AUTOSTART (removed sunshine.service)"
    fi
  else
    info "[absent]" "sunshine.service in $HYPR_AUTOSTART"
  fi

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

  info "[note]" "$CONFIG_DIR/sunshine was left intact"
  say "Sunshine uninstalled successfully."
}

do_install() {
  say "Installing Sunshine (Omarchy) to $HOME"
  (( DRY_RUN )) && say "(Dry-run mode: no changes will be made)"

  check_omarchy

  say "Checking Sunshine package and uinput"
  install_package
  ensure_uinput

  say "Installing systemd user service"
  install_service

  say "Configuring Hyprland autostart"
  ensure_hypr_autostart

  say "Configuring Sunshine capture method"
  ensure_sunshine_conf

  say "Done!"
}

if (( REMOVE )); then
  do_remove
else
  do_install
fi
