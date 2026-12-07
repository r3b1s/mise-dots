# Services Tasks (`tasks/services`)

Opt-in setup and management tasks for background services, daemons, and containers on **Arch-based distributions** (Arch Linux, CachyOS, Omarchy).

All service tasks are non-destructive and strictly opt-in. None of these services are enabled by default.

## Available Tasks

| Task | Description | Type | Key Flags |
|---|---|---|---|
| `services:syncthing` | Syncthing from the Arch repos as a systemd user service, tailnet-only (listens on the Tailscale address; no discovery, relays or NAT) | User | `--reconfigure`, `--remove`, `-n` |
| `services:syncthing:migrate` | One-shot move from the retired Podman Quadlet Syncthing to the native service (same device ID, config and index; old state kept as a backup) | User | `-n` |
| `services:incus` | Incus system-container and VM manager daemon setup | System | `--ui`, `--remove`, `-n` |
| `services:kanata` | Kanata keyboard remapper with enthium layout | System | `--remove`, `-n` |
| `services:paseo` | Paseo AI coding agent daemon user service | User | `--netbird`, `--tailscale`, `--remove`, `-n` |
| `services:paseo:upgrade` | Upgrade Paseo CLI and desktop app | User | `-n` |
| `services:paseo:appimage` | Install/update Paseo desktop AppImage | User | `--check`, `--remove`, `--tag <tag>`, `-n` |
| `services:sunshine:arch` | Sunshine GameStream server on vanilla Arch Linux (LizardByte repo) | User / Session | `--remove`, `-n` |
| `services:sunshine:cachy` | Sunshine GameStream server on CachyOS (`cachyos` repo) | User / Session | `--remove`, `-n` |
| `services:sunshine:omarchy` | Sunshine GameStream server on Omarchy (`omarchy` repo) | User / Session | `--remove`, `-n` |
| `services:omniroute` | OmniRoute AI gateway (Podman Quadlet pod: app + Redis, loopback-only) | User (Quadlet) | `--tailscale`, `--reconfigure`, `--remove`, `-n` |
| `services:omniroute:update` | Back up, pull latest images, restart the OmniRoute pod | User (Quadlet) | `--no-backup`, `-n` |
| `services:omniroute:backup` | Back up OmniRoute data dir + env file to a timestamped tarball | User | `--dest <dir>`, `-n` |
| `services:agentsview` | agentsview web UI user service (latest linux amd64 release, checksum-verified, `127.0.0.1:8780`, no browser); rerun to update | User | `--port <port>`, `--remove`, `-n` |
| `services:agentsview:backup` | Stop agentsview, archive its normalized data (`sessions.db`, `assets/`, `config.toml`, install ID; no raw agent files) with checksums and restore notes, restart it | User | `--dest <dir>` (default: cwd), `-n` |
| `services:agentsview:restore` | Verify a `services:agentsview:backup` archive against its checksums, stop agentsview, move the current data dir aside, restore, restart | User | `<archive>`, `-n` |

## Design & Architecture

### Distro-Specific Variants (`services:<service>:<distro>`)
Most services use a single `setup.sh` entrypoint (`services:<service>`). Separate per-distro scripts (`<distro>.sh` -> `services:<service>:<distro>`) are used only when necessary—for example, when a package is missing from official distro repos or when systemd session startup depends on the host's graphical environment. Sunshine uses this pattern because it is not in the official Arch repositories and its autostart and capture settings differ between Omarchy and `cachy-dots` setups. This pattern may also extend to non-Arch distributions in the future.

### System vs. User Services
- **System services (`incus`, `kanata`)**:
  - Run with root privilege or dedicated unprivileged system users (`kanata`, `incus-admin`).
  - Configure device permissions via `/etc/udev/rules.d/`, kernel modules via `/etc/modules-load.d/`, and user accounts via `/etc/sysusers.d/`.
- **User services (`agentsview`, `paseo`, `sunshine`, `syncthing`)**:
  - Run within the user session (`systemctl --user` or Podman rootless Quadlet).
  - Placed in `~/.config/systemd/user/` or `~/.config/containers/systemd/`.
  - Supervised by systemd without needing root privileges.

### Graphical Session Autostart Hooks
Services that depend on active graphical displays (e.g., Sunshine) hook into:
- **Omarchy (Hyprland)**: `~/.config/hypr/autostart.lua` (loaded by `~/.config/hypr/hyprland.lua`)
- **i3 (`cachy-dots`)**: `~/.config/i3/conf.d/06-services.conf`
- **Hyprland (`cachy-dots`)**: `~/.config/hypr/cachy-services.lua` (loaded dynamically by `~/.config/hypr/cachy.lua`)

### Assets & Configurations
Auxiliary service configurations, unit files, and layout templates are maintained under `lib/services/<service>/`:
- `lib/services/kanata/`: `enthium.kbd`, `kanata.service`, `sysusers.conf`, `udev.rules`, `modules-load.conf`
- `lib/services/agentsview/`: `agentsview.service` (`@PORT@` filled in by `setup.sh`)
- `lib/services/paseo/`: `paseo.service`
- `lib/services/sunshine/`: `sunshine.service`

### Common Flags
All service tasks implement standard CLI flags:
- `-n, --dry-run`: Preview actions and configuration writes without altering system state.
- `-h, --help`: Display usage, flags, and descriptions.
- `--remove`: Gracefully stop running services, clean up systemd units, firewall zones, and configuration files.
