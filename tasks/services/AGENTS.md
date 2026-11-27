# Notes for agents working on tasks/services

## Dedicated Service Directories & Setup Pattern

Each service managed under `tasks/services/` resides in its own dedicated directory named after the service (e.g., `tasks/services/<service>/`).

### 1. Setup Task Convention (`setup.sh`)
- The main entrypoint or installer task for each service must be named `setup.sh` within its directory:
  ```text
  tasks/services/<service>/setup.sh
  ```
- Mise maps this path to the task identifier `services:<service>:setup`.
- **Always provide a short-form alias** to preserve the top-level command:
  ```bash
  #MISE description="<Brief description>"
  #MISE alias="services:<service>"
  ```
  This guarantees that both `mise run services:<service>` and `mise run services:<service>:setup` are valid and resolve to the same script.

### 2. Service Subtasks
- Supplementary tasks specific to a service (such as upgrades, downloads, or maintenance) live in the same directory alongside `setup.sh`:
  - `tasks/services/paseo/upgrade.sh` -> `services:paseo:upgrade`
  - `tasks/services/paseo/appimage.sh` -> `services:paseo:appimage`

### 3. Distro-Specific Task Variants (`<distro>.sh`)
- By default, a service uses a single `setup.sh` with `#MISE alias="services:<service>"`. Split into separate per-distro scripts only when necessary.
- Naming convention:
  ```text
  tasks/services/<service>/<distro>.sh  ->  mise run services:<service>:<distro>
  ```
  When every supported distribution has its own variant, omit `setup.sh` and the top-level `services:<service>` alias so callers pick the target distribution explicitly.
- While currently used for Arch-based distributions, this same pattern can be used in the future to implement service tasks across non-Arch distributions as well.
- **Canonical example (`sunshine/`)**: Sunshine is absent from the official Arch Linux repositories (requiring LizardByte's repo on vanilla Arch, `cachyos` on CachyOS, and `omarchy` on Omarchy), and launching and configuring its systemd user service depends on the graphical session (e.g., Omarchy's `~/.config/hypr/autostart.lua` with `capture = wlr` vs. `cachy-dots`'s i3 / `cachy-services.lua` hooks and session-dependent capture). Consequently, each distribution has its own dedicated task (`arch.sh`, `cachy.sh`, `omarchy.sh`).

### 4. Relative Path Resolution (`MISE_TASK_DIR`)
- Because service tasks are three directory levels deep from the repository root (`tasks/services/<service>`), use three parent traversals (`../../../`) when referencing the repository root or `lib/`:
  ```bash
  source "${MISE_TASK_DIR}/../../../lib/common.sh"
  source "${MISE_TASK_DIR}/../../../lib/firewalld.sh"
  ```
- Static assets, unit templates, and configurations stored in `lib/services/<service>/` are also accessed via:
  ```bash
  "${MISE_TASK_DIR}/../../../lib/services/<service>/<filename>"
  ```

### 5. Standard Flags & Behavior
- All service tasks must be non-destructive and opt-in.
- Declare [`#USAGE`](https://usage.jdx.dev) specification comments for all flags and arguments.
- Always implement standard flags:
  - `-n, --dry-run`: Preview operations without modifying the host.
  - `--remove`: Cleanly stop, disable, and uninstall systemd units, configurations, or packages.
