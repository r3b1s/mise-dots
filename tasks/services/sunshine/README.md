# Sunshine Service Tasks (`tasks/services/sunshine`)

Opt-in installer tasks for the [Sunshine](https://github.com/LizardByte/Sunshine) GameStream server (`systemd --user` service).

## Why Separate Distro Tasks?

Sunshine is split into per-distro scripts (`services:sunshine:<distro>`) rather than a single `setup.sh` because:
1. **Package source**: Sunshine is not in the official Arch Linux repositories, so each distro pulls it from a different repository.
2. **Graphical session integration**: Starting the targetless `sunshine.service` unit and configuring its capture backend depend on the desktop session used on that distro.

## Variants

| Task | Distro | Package Source | Session Autostart | Capture Config (`sunshine.conf`) |
|---|---|---|---|---|
| `services:sunshine:arch` | Vanilla Arch Linux | `lizardbyte/sunshine` (adds `[lizardbyte]` repo) | `~/.config/i3/conf.d/06-services.conf`, `~/.config/hypr/cachy-services.lua` | Initializes `x11` or `wlr` from `~/.config/cachy-dots/session` |
| `services:sunshine:cachy` | CachyOS | `cachyos/sunshine` | `~/.config/i3/conf.d/06-services.conf`, `~/.config/hypr/cachy-services.lua` | Initializes `x11` or `wlr` from `~/.config/cachy-dots/session` |
| `services:sunshine:omarchy` | Omarchy | `omarchy/sunshine` | `~/.config/hypr/autostart.lua` (`o.exec_on_start(...)`) | Sets `capture = wlr` (and migrates `x11` -> `wlr`) |

All three tasks install the shared targetless unit template from `lib/services/sunshine/sunshine.service` to `~/.config/systemd/user/sunshine.service`, install the dynamic primary-GPU launcher (`lib/services/sunshine/sunshine-launch.sh`) to `~/.local/bin/sunshine-launch`, and ensure the `uinput` kernel module is available.

## Dynamic Primary-GPU Selection

`sunshine.service` invokes `~/.local/bin/sunshine-launch`, which resolves the active primary display GPU at service start time (`AQ_DRM_DEVICES` -> `WLR_DRM_DEVICES` -> sole DRM card with connected displays -> `boot_vga=1`):
- **AMD / Intel primary (`amdgpu`, `radeon`, `i915`, `xe`)**: sets `encoder = vaapi` and `adapter_name` to that card's `/dev/dri/renderD*` node in `sunshine.conf`, and hides CUDA/NVIDIA devices (`CUDA_VISIBLE_DEVICES=""`, `NVIDIA_VISIBLE_DEVICES=none`) so Sunshine never probes or allocates on a headless secondary NVIDIA GPU.
- **NVIDIA primary (`nvidia`)**: sets `encoder = nvenc` and clears `adapter_name` so Sunshine encodes on the active NVIDIA GPU.

## Usage

```bash
# Install and configure for your distro (arch, cachy, or omarchy)
mise run services:sunshine:<distro>

# Preview changes without modifying the system
mise run services:sunshine:<distro> --dry-run

# Stop service, remove autostart hooks, and uninstall sunshine
mise run services:sunshine:<distro> --remove
```
