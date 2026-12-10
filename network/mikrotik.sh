#!/usr/bin/env bash
#
# mikrotik-access.sh — temporarily put this PC on MikroTik's default subnet
# (192.168.88.0/24) so WinBox can reach a factory-reset device
# (fixes "MAC Syn connection timed out" / IP timeouts).
#
# Usage:
#   sudo ./mikrotik-access.sh --enable  [options]
#   sudo ./mikrotik-access.sh --disable [options]
#   ./mikrotik-access.sh --status
#
# Options:
#   --enable          Add 192.168.88.2/24 to the wired interface
#   --disable         Remove it again (and turn ufw back on if this script turned it off)
#   --status          Show current state
#   --firewall        With --enable: also turn ufw off (WinBox MAC discovery uses UDP 5678/20561)
#                     With --disable: turn ufw back on, even if this script didn't turn it off
#   --iface NAME      Interface to use (default: auto-detect the plugged-in wired one)
#   --ip ADDR/MASK    Address to add (default: 192.168.88.2/24)
#   -h, --help        Show this help
#
# Examples:
#   sudo ./mikrotik-access.sh --enable --firewall
#   sudo ./mikrotik-access.sh --enable --iface enp3s0
#   sudo ./mikrotik-access.sh --disable
#
# The address is added on top of your normal network config and is NOT
# persistent: a reboot or replugging the cable also removes it.

set -euo pipefail

DEFAULT_IP="192.168.88.2/24"
ROUTER_IP="192.168.88.1"
STATE_DIR="/var/lib/mikrotik-access"
STATE_FILE="$STATE_DIR/state"

usage() { sed -n '3,28p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }
info() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
ok()   { printf '\033[1;32m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33mWarning:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31mError:\033[0m %s\n' "$*" >&2; exit 1; }

# ---------- arguments ----------
[[ $# -eq 0 ]] && usage 1

ACTION=""
FIREWALL=0
IFACE=""
ADDR="$DEFAULT_IP"
ORIG_ARGS=("$@")

set_action() { [[ -n "$ACTION" ]] && die "Use only one of --enable, --disable, --status"; ACTION="$1"; }

while [[ $# -gt 0 ]]; do
    case "$1" in
        --enable)   set_action enable ;;
        --disable)  set_action disable ;;
        --status)   set_action status ;;
        --firewall) FIREWALL=1 ;;
        --iface)    [[ $# -gt 1 ]] || die "--iface needs a name"; IFACE="$2"; shift ;;
        --ip)       [[ $# -gt 1 ]] || die "--ip needs ADDR/MASK"; ADDR="$2"; shift ;;
        -h|--help)  usage 0 ;;
        *) die "Unknown option: $1 (see --help)" ;;
    esac
    shift
done

[[ -z "$ACTION" ]] && die "Choose --enable, --disable or --status"
[[ "$ADDR" =~ ^[0-9]+(\.[0-9]+){3}/[0-9]+$ ]] || die "--ip must look like 192.168.88.2/24"
command -v ip >/dev/null 2>&1 || die "'ip' command not found (install iproute2)"

# Re-run with sudo when root is needed
if [[ "$ACTION" != status && $EUID -ne 0 ]]; then
    info "Root needed, re-running with sudo..."
    exec sudo -- "$0" "${ORIG_ARGS[@]}"
fi

# ---------- helpers ----------
have_ufw()   { command -v ufw >/dev/null 2>&1; }
ufw_active() { have_ufw && ufw status 2>/dev/null | grep -q "Status: active"; }

# Wired interfaces: physical, not wireless, not loopback/virtual
wired_ifaces() {
    local d n
    for d in /sys/class/net/*; do
        n="$(basename "$d")"
        [[ -e "$d/device" && ! -d "$d/wireless" && ! -e "$d/phy80211" ]] || continue
        [[ "$(cat "$d/type" 2>/dev/null)" == 1 ]] || continue
        echo "$n"
    done
}

detect_iface() {
    local all=() plugged=() n
    mapfile -t all < <(wired_ifaces)
    [[ ${#all[@]} -eq 0 ]] && die "No wired network interface found. Use --iface NAME (see: ip -br link)"

    for n in "${all[@]}"; do
        ip link set "$n" up 2>/dev/null || true
    done
    sleep 1
    for n in "${all[@]}"; do
        [[ "$(cat "/sys/class/net/$n/carrier" 2>/dev/null)" == 1 ]] && plugged+=("$n")
    done

    if [[ ${#plugged[@]} -eq 1 ]]; then
        echo "${plugged[0]}"
    elif [[ ${#plugged[@]} -eq 0 && ${#all[@]} -eq 1 ]]; then
        warn "${all[0]} has no cable link detected, using it anyway"
        echo "${all[0]}"
    elif [[ ${#plugged[@]} -eq 0 ]]; then
        die "No wired interface has a cable plugged in (found: ${all[*]}). Plug in the MikroTik or use --iface NAME"
    else
        die "Several wired interfaces are plugged in (${plugged[*]}). Pick one with --iface NAME"
    fi
}

has_addr() { ip -o -4 addr show dev "$1" 2>/dev/null | grep -qw "inet $2"; }

save_state() {
    mkdir -p "$STATE_DIR"
    printf 'IFACE=%q\nADDR=%q\nUFW_DISABLED=%q\n' "$1" "$2" "$3" > "$STATE_FILE"
}

# ---------- actions ----------
do_enable() {
    [[ -z "$IFACE" ]] && IFACE="$(detect_iface)"
    [[ -d "/sys/class/net/$IFACE" ]] || die "Interface '$IFACE' doesn't exist (see: ip -br link)"

    # Keep the ufw flag from an earlier run so --disable still restores it
    local ufw_disabled=0
    if [[ -f "$STATE_FILE" ]]; then
        # shellcheck disable=SC1090
        ufw_disabled="$(. "$STATE_FILE"; echo "${UFW_DISABLED:-0}")"
    fi

    ip link set "$IFACE" up
    if has_addr "$IFACE" "$ADDR"; then
        info "$ADDR is already on $IFACE"
    else
        info "Adding $ADDR to $IFACE..."
        ip addr add "$ADDR" dev "$IFACE"
    fi

    if [[ $FIREWALL -eq 1 ]]; then
        if ! have_ufw; then
            warn "ufw is not installed, nothing to disable"
        elif ufw_active; then
            info "Turning ufw off..."
            ufw disable >/dev/null
            ufw_disabled=1
        else
            info "ufw is already off"
        fi
    elif ufw_active; then
        warn "ufw is on. If WinBox MAC connect still times out, re-run with --firewall"
    fi

    save_state "$IFACE" "$ADDR" "$ufw_disabled"

    info "Pinging $ROUTER_IP..."
    if ping -c 3 -W 1 -I "$IFACE" "$ROUTER_IP" >/dev/null 2>&1; then
        ok "MikroTik answers on $ROUTER_IP. In WinBox connect to $ROUTER_IP (user: admin)."
    else
        warn "No ping reply from $ROUTER_IP yet. The device may still be booting, have a different IP, or block ping. Try WinBox by MAC or IP anyway."
    fi
    echo "  Undo with: sudo $0 --disable"
}

do_disable() {
    local s_iface="" s_addr="" s_ufw=0
    if [[ -f "$STATE_FILE" ]]; then
        # shellcheck disable=SC1090
        . "$STATE_FILE"
        s_iface="$IFACE"; s_addr="$ADDR"; s_ufw="${UFW_DISABLED:-0}"
    fi
    # Command-line values win over saved ones
    local iface="${CLI_IFACE:-$s_iface}" addr="${CLI_ADDR:-${s_addr:-$DEFAULT_IP}}"

    local removed=0 n
    if [[ -n "$iface" ]]; then
        if has_addr "$iface" "$addr"; then
            info "Removing $addr from $iface..."
            ip addr del "$addr" dev "$iface"; removed=1
        fi
    else
        for n in $(ls /sys/class/net); do
            if has_addr "$n" "$addr"; then
                info "Removing $addr from $n..."
                ip addr del "$addr" dev "$n"; removed=1
            fi
        done
    fi
    [[ $removed -eq 0 ]] && info "$addr was not set on any interface"

    if [[ $FIREWALL -eq 1 || "$s_ufw" == 1 ]]; then
        if ! have_ufw; then
            [[ $FIREWALL -eq 1 ]] && warn "ufw is not installed, nothing to enable"
        elif ufw_active; then
            info "ufw is already on"
        else
            info "Turning ufw back on..."
            ufw --force enable >/dev/null
        fi
    fi

    rm -f -- "$STATE_FILE"
    ok "Back to normal."
}

do_status() {
    echo "Wired interfaces:"
    local n found=0
    for n in $(wired_ifaces); do
        printf '  %-12s link=%s  %s\n' "$n" \
            "$( [[ "$(cat "/sys/class/net/$n/carrier" 2>/dev/null)" == 1 ]] && echo up || echo down)" \
            "$(ip -o -4 addr show dev "$n" | awk '{printf "%s ", $4}')"
    done
    for n in $(ls /sys/class/net); do
        if has_addr "$n" "${ADDR}"; then echo "MikroTik access: ON ($ADDR on $n)"; found=1; fi
    done
    [[ $found -eq 0 ]] && echo "MikroTik access: OFF"
    if have_ufw; then
        if [[ $EUID -eq 0 ]]; then
            ufw_active && echo "ufw: on" || echo "ufw: off"
        else
            echo "ufw: (run with sudo to check)"
        fi
    else
        echo "ufw: not installed"
    fi
    [[ -f "$STATE_FILE" ]] && grep -q "UFW_DISABLED=1" "$STATE_FILE" && echo "  (ufw was turned off by this script; --disable turns it back on)"
    return 0
}

CLI_IFACE="$IFACE"
CLI_ADDR=""; [[ "$ADDR" != "$DEFAULT_IP" ]] && CLI_ADDR="$ADDR"

case "$ACTION" in
    enable)  do_enable ;;
    disable) do_disable ;;
    status)  do_status ;;
esac