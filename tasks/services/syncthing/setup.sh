#!/usr/bin/env bash
#MISE description="Install Syncthing from the Arch repos and run it as a systemd user service bound to Tailscale"
#MISE alias="services:syncthing"
#USAGE flag "--reconfigure" help="Prompt again for the Tailscale IPv4 address to listen on"
#USAGE flag "--remove" help="Stop and disable the service (keeps the package, ~/Sync and Syncthing's state)"
#USAGE flag "-n --dry-run" help="Preview actions without modifying the system"
set -euo pipefail

source "${MISE_TASK_DIR}/../../../lib/common.sh"
require_arch

say()  { printf '\033[1;34m::\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33mwarning:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31merror:\033[0m %s\n' "$*" >&2; exit 1; }
run()  { if [ "$dry" = 1 ]; then echo "+ $*"; else "$@"; fi; }

reconfigure=0
remove=0
dry=0

[[ "${usage_reconfigure:-false}" == "true" ]] && reconfigure=1
[[ "${usage_remove:-false}" == "true" ]] && remove=1
[[ "${usage_dry_run:-false}" == "true" ]] && dry=1

for arg in "$@"; do
    case "$arg" in
        --reconfigure) reconfigure=1 ;;
        --remove)      remove=1 ;;
        -n|--dry-run)  dry=1 ;;
    esac
done

if [ "$(id -u)" -eq 0 ]; then
    die "run this as your own user, not root: syncthing runs as a user service"
fi

UNIT=syncthing.service
# The retired Podman Quadlet setup; its generated unit shadows the package's
# syncthing.service, so it has to go before this one can run.
quadlet="${XDG_CONFIG_HOME:-$HOME/.config}/containers/systemd/syncthing.container"

if [ -f "$quadlet" ]; then
    die "the containerized Syncthing is still installed ($quadlet); run: mise run services:syncthing:migrate"
fi

# ── Removal ───────────────────────────────────────────────────────────────────
if [ "$remove" = 1 ]; then
    if systemctl --user -q is-enabled "$UNIT" 2>/dev/null || systemctl --user -q is-active "$UNIT" 2>/dev/null; then
        say "stopping and disabling $UNIT"
        run systemctl --user disable --now "$UNIT"
    else
        say "$UNIT is not enabled or running"
    fi
    say "kept the syncthing package, ~/Sync and Syncthing's state; to uninstall: sudo pacman -Rns syncthing"
    exit 0
fi

# ── Package ───────────────────────────────────────────────────────────────────
if ! pacman -Q syncthing >/dev/null 2>&1; then
    say "installing syncthing"
    run sudo pacman -S --needed --noconfirm syncthing
fi

# Where this syncthing keeps config.xml and its keys (~/.local/state/syncthing).
config_dir() {
    local f=
    command -v syncthing >/dev/null 2>&1 &&
        f=$(syncthing paths | awk '/^Configuration file:/ { getline; sub(/^[ \t]+/, ""); print; exit }')
    if [ -n "$f" ]; then dirname -- "$f"; else echo "${XDG_STATE_HOME:-$HOME/.local/state}/syncthing"; fi
}
cfg_dir=$(config_dir)
cfg="$cfg_dir/config.xml"

# ── Tailscale address ─────────────────────────────────────────────────────────
# The IPv4 address on tailscale0 right now, or nothing when Tailscale is down.
tailscale0_ip() {
    ip -4 -o addr show dev tailscale0 2>/dev/null | awk '{ split($4, a, "/"); print a[1]; exit }'
}

# The address config.xml listens on, or nothing.
configured_ip() {
    [ -f "$cfg" ] || return 0
    sed -n 's|.*<listenAddress>tcp://\([0-9.]*\):22000</listenAddress>.*|\1|p' "$cfg" | head -n1
}

# Prints the Tailscale IPv4 address to listen on (stdout); prompts go to stderr.
ask_tailscale_ip() {
    local def answer o ok
    local octet='(0|[1-9][0-9]{0,2})'
    def=$(tailscale0_ip)
    while :; do
        if ! read -rp "Tailscale (tailscale0) address of this host${def:+ [$def]}: " answer && [ -z "$answer" ]; then
            printf '\nno address given\n' >&2
            return 1
        fi
        answer=${answer:-$def}
        ok=0
        if [[ $answer =~ ^$octet(\.$octet){3}$ ]]; then
            ok=1
            for o in ${answer//./ }; do (( o <= 255 )) || ok=0; done
        fi
        case $answer in 0.0.0.0|127.*)
            echo "$answer is not a Tailscale address" >&2; continue ;;
        esac
        if [ "$ok" = 1 ]; then
            printf '%s\n' "$answer"
            return 0
        fi
        echo "not an IPv4 address: ${answer:-(empty)}" >&2
    done
}

ip=
[ "$reconfigure" = 1 ] || ip=$(configured_ip)
if [ -n "$ip" ]; then
    say "Tailscale address: $ip (from $cfg; --reconfigure to change)"
else
    ip=$(ask_tailscale_ip)
fi
current=$(tailscale0_ip)
[ "$ip" = "$current" ] || warn "tailscale0 has ${current:-no address} now, not $ip; syncthing retries the listener until $ip is up"

# ── First run: keys and config ────────────────────────────────────────────────
# Generate before the first start and pin it to the tailnet in the file, so
# syncthing never listens on 0.0.0.0 or announces itself, not even briefly.
if [ ! -f "$cfg" ]; then
    say "generating keys and config in $cfg_dir"
    run env STNODEFAULTFOLDER=1 syncthing generate --no-port-probing
    run sed -i \
        -e "s|<listenAddress>[^<]*</listenAddress>|<listenAddress>tcp://$ip:22000</listenAddress>|" \
        -e 's|<globalAnnounceEnabled>true<|<globalAnnounceEnabled>false<|' \
        -e 's|<localAnnounceEnabled>true<|<localAnnounceEnabled>false<|' \
        -e 's|<relaysEnabled>true<|<relaysEnabled>false<|' \
        -e 's|<natEnabled>true<|<natEnabled>false<|' \
        "$cfg"
    run mkdir -p "$HOME/Sync"
fi

# ── Service ───────────────────────────────────────────────────────────────────
if ! systemctl --user -q is-enabled "$UNIT" 2>/dev/null; then
    say "enabling $UNIT"
    run systemctl --user enable "$UNIT"
fi
if ! systemctl --user -q is-active "$UNIT" 2>/dev/null; then
    say "starting $UNIT"
    run systemctl --user start "$UNIT"
fi

# ── Settings (re-applied on every run) ────────────────────────────────────────
# Tailnet only, by configuration: listen on the Tailscale address, no global or
# local discovery, relays, NAT traversal, crash or usage reports. Peers are
# dialed only at the static addresses given to them.
options=$(printf '{"listenAddresses":["tcp://%s:22000"],"globalAnnounceEnabled":false,"localAnnounceEnabled":false,"relaysEnabled":false,"natEnabled":false,"crashReportingEnabled":false,"urAccepted":-1,"startBrowser":false}' "$ip")

if [ "$dry" = 1 ]; then
    echo "+ PATCH /rest/config/options $options"
else
    key=$(sed -n 's|.*<apikey>\(.*\)</apikey>.*|\1|p' "$cfg")
    gui=$(sed -n '/<gui /,/<\/gui>/s|.*<address>\(.*\)</address>.*|\1|p' "$cfg")
    tls=$(sed -n 's|.*<gui [^>]*tls="\([a-z]*\)".*|\1|p' "$cfg")
    [ -n "$key" ] && [ -n "$gui" ] || die "no API key or GUI address in $cfg"
    case $gui in
        127.*|localhost:*|\[::1\]:*) ;;
        *) warn "the GUI listens on $gui, not loopback; change it under Actions > Settings > GUI" ;;
    esac
    case $gui in 0.0.0.0:*) gui="127.0.0.1:${gui#*:}" ;; esac
    base="http://$gui"; [ "$tls" = true ] && base="https://$gui"
    api() { curl -fsSk -H "X-API-Key: $key" "$base/rest/$1" "${@:2}"; }

    for _ in $(seq 30); do
        api noauth/health >/dev/null 2>&1 && break
        sleep 1
    done
    api noauth/health >/dev/null || die "syncthing did not come up at $base; see: journalctl --user -u $UNIT"

    say "applying tailnet-only settings"
    api config/options -X PATCH -H 'Content-Type: application/json' -d "$options" >/dev/null
    if api config/restart-required | grep -q '"requiresRestart": *true'; then
        say "restarting $UNIT to apply them"
        systemctl --user restart "$UNIT"
    fi
fi

if [ "$(loginctl show-user "$USER" -p Linger --value 2>/dev/null)" != yes ]; then
    warn "syncthing stops when you log out; to keep it running: loginctl enable-linger"
fi
gui_url=${base:-http://127.0.0.1:8384}
say "GUI: $gui_url (set a GUI password; add $HOME/Sync as the folder on a new host)"
say "give each remote device a static address (Edit > Advanced > Addresses):"
say "  tcp://<peer Tailscale IP>:22000"
say "and give this host's to the peers: tcp://$ip:22000"
