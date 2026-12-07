# Repository Tasks (`tasks/repos/`)

Tasks for adding third-party package repositories, grouped by distro family.

## Arch-based (`repos:arch:*`)
Supported on Arch Linux, CachyOS, and Omarchy (checked with `require_arch`).

| Task | Description |
|---|---|
| `repos:arch:chaotic-aur` (alias `repos:chaotic-aur`) | Adds [Chaotic-AUR](https://aur.chaotic.cx/docs#setup): imports and locally signs key `3056513887B78AEB`, installs `chaotic-keyring` + `chaotic-mirrorlist`, appends `[chaotic-aur]` to `/etc/pacman.conf`, then runs a full upgrade (`omarchy update` on Omarchy, which blocks direct `pacman -Syu`; `pacman -Syu` elsewhere). Each step is skipped when already done. Flags: `--dry-run`, `--no-upgrade`. |
