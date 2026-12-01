#!/usr/bin/env bash
# sunshine-launch — Dynamic primary-GPU launcher for Sunshine.
#
# Resolves the active primary display GPU at service start time so Sunshine
# always uses the current primary GPU (and never probes or holds a headless
# secondary NVIDIA GPU when running on an AMD/Intel primary):
#   1. AQ_DRM_DEVICES (Hyprland / Aquamarine / gpu-session)
#   2. WLR_DRM_DEVICES (wlroots compositors)
#   3. Sole DRM card with a connected display output
#   4. DRM card marked boot_vga=1
set -euo pipefail

readonly CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}"
CONF_FILE="$CONFIG_DIR/sunshine/sunshine.conf"

# If the caller passed a custom config file path as the first argument, update it instead.
if (( $# > 0 )) && [[ -f "$1" ]]; then
  CONF_FILE="$1"
fi

resolve_card_from_list() {
  local raw="$1"
  local entry resolved name
  local -a entries=()
  IFS=':' read -r -a entries <<< "$raw"
  for entry in "${entries[@]}"; do
    [[ -n "$entry" ]] || continue
    resolved="$(readlink -f "$entry" 2>/dev/null || true)"
    [[ -n "$resolved" ]] || continue
    name="$(basename "$resolved")"
    if [[ "$name" =~ ^card[0-9]+$ ]] && [[ -d "/sys/class/drm/$name/device" ]]; then
      printf '%s\n' "$name"
      return 0
    fi
  done
  return 1
}

detect_primary_card() {
  local card=""

  if [[ -n "${AQ_DRM_DEVICES:-}" ]]; then
    if card="$(resolve_card_from_list "$AQ_DRM_DEVICES")"; then
      printf '%s\n' "$card"
      return 0
    fi
  fi

  if [[ -n "${WLR_DRM_DEVICES:-}" ]]; then
    if card="$(resolve_card_from_list "$WLR_DRM_DEVICES")"; then
      printf '%s\n' "$card"
      return 0
    fi
  fi

  local -a connected_cards=()
  local dir name st
  shopt -s nullglob
  for dir in /sys/class/drm/card[0-9]*; do
    name="$(basename "$dir")"
    [[ "$name" =~ ^card[0-9]+$ ]] || continue
    for st in "$dir"/"$name"-*/status; do
      [[ -r "$st" ]] || continue
      if [[ "$(< "$st")" == "connected" ]]; then
        connected_cards+=("$name")
        break
      fi
    done
  done
  shopt -u nullglob

  if (( ${#connected_cards[@]} == 1 )); then
    printf '%s\n' "${connected_cards[0]}"
    return 0
  fi

  shopt -s nullglob
  for dir in /sys/class/drm/card[0-9]*; do
    name="$(basename "$dir")"
    [[ "$name" =~ ^card[0-9]+$ ]] || continue
    if [[ -r "$dir/device/boot_vga" ]] && [[ "$(< "$dir/device/boot_vga")" == "1" ]]; then
      printf '%s\n' "$name"
      shopt -u nullglob
      return 0
    fi
  done
  shopt -u nullglob

  return 1
}

card_driver() {
  local card="$1"
  local drv_link="/sys/class/drm/$card/device/driver"
  [[ -e "$drv_link" ]] || return 1
  basename "$(readlink -f "$drv_link")"
}

card_render_node() {
  local card="$1"
  local node name
  shopt -s nullglob
  for node in "/sys/class/drm/$card/device/drm"/renderD*; do
    name="$(basename "$node")"
    if [[ -e "/dev/dri/$name" ]]; then
      printf '/dev/dri/%s\n' "$name"
      shopt -u nullglob
      return 0
    fi
  done
  shopt -u nullglob
  return 1
}

update_conf_key() {
  local file="$1"
  local key="$2"
  local value="$3" # empty means delete the key

  local tmp
  tmp="$(mktemp)"

  if [[ -f "$file" ]]; then
    awk -v k="$key" -v v="$value" '
      BEGIN { found = 0 }
      $0 ~ "^[[:space:]]*" k "[[:space:]]*=" {
        if (v != "" && !found) {
          print k " = " v
          found = 1
        }
        next
      }
      { print }
      END {
        if (v != "" && !found) {
          print k " = " v
        }
      }
    ' "$file" > "$tmp"
  elif [[ -n "$value" ]]; then
    printf '%s = %s\n' "$key" "$value" > "$tmp"
  fi

  if [[ -f "$file" ]] && cmp -s "$tmp" "$file"; then
    rm -f "$tmp"
    return 0
  fi

  if [[ "${SUNSHINE_LAUNCH_DRY_RUN:-0}" == "1" ]]; then
    rm -f "$tmp"
    return 0
  fi

  mkdir -p "$(dirname -- "$file")"
  install -m 0644 "$tmp" "$file"
  rm -f "$tmp"
}

primary_card="$(detect_primary_card || true)"
driver=""
render_node=""
target_encoder=""
target_adapter=""

if [[ -n "$primary_card" ]]; then
  driver="$(card_driver "$primary_card" || true)"
  render_node="$(card_render_node "$primary_card" || true)"

  case "$driver" in
    nvidia)
      target_encoder="nvenc"
      target_adapter=""
      ;;
    amdgpu|radeon|i915|xe)
      target_encoder="vaapi"
      target_adapter="$render_node"
      # Prevent Sunshine/CUDA/NVML from probing or allocating on a headless secondary NVIDIA GPU.
      export CUDA_VISIBLE_DEVICES=""
      export NVIDIA_VISIBLE_DEVICES="none"
      ;;
  esac
fi

if [[ "${SUNSHINE_LAUNCH_DRY_RUN:-0}" == "1" ]]; then
  printf 'primary_card=%s\n' "${primary_card:-none}"
  printf 'driver=%s\n' "${driver:-none}"
  printf 'render_node=%s\n' "${render_node:-none}"
  printf 'encoder=%s\n' "${target_encoder:-auto}"
  printf 'adapter_name=%s\n' "${target_adapter:-unset}"
  printf 'CUDA_VISIBLE_DEVICES=%s\n' "${CUDA_VISIBLE_DEVICES-<unset>}"
  exit 0
fi

if [[ -n "$target_encoder" ]]; then
  update_conf_key "$CONF_FILE" "encoder" "$target_encoder"
  update_conf_key "$CONF_FILE" "adapter_name" "$target_adapter"
fi

exec /usr/bin/sunshine "$@"
