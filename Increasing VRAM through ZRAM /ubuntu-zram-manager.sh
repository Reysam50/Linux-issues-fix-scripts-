#!/usr/bin/env bash
#
# Ubuntu ZRAM Manager
# Interactive helper for installing, configuring, checking and monitoring
# zram-tools on Ubuntu 24.04 (and compatible Ubuntu releases).
#
# Default configuration:
#   ALGO=zstd
#   PERCENT=50
#   PRIORITY=100
# Existing disk swap is preserved.
#
# Usage:
#   chmod +x ubuntu-zram-manager.sh
#   ./ubuntu-zram-manager.sh
#

set -o pipefail

CONFIG_FILE="/etc/default/zramswap"
SERVICE="zramswap.service"
DEFAULT_ALGO="zstd"
DEFAULT_PERCENT="50"
DEFAULT_PRIORITY="100"

info()    { printf '\n[INFO] %s\n' "$*"; }
success() { printf '\n[OK] %s\n' "$*"; }
warn()    { printf '\n[WARNING] %s\n' "$*"; }
error()   { printf '\n[ERROR] %s\n' "$*" >&2; }

pause() {
    printf '\nPress Enter to return to the menu...'
    read -r _
}

require_root() {
    if [[ "${EUID}" -ne 0 ]]; then
        error "This action needs administrator privileges."
        info "The script will request sudo access."
        exec sudo -E bash "$0" "$@"
    fi
}

check_ubuntu() {
    if [[ ! -r /etc/os-release ]]; then
        error "Cannot identify the operating system."
        return 1
    fi

    # shellcheck disable=SC1091
    source /etc/os-release

    if [[ "${ID:-}" != "ubuntu" ]]; then
        warn "This script is designed for Ubuntu. Detected: ${PRETTY_NAME:-unknown}."
        read -r -p "Continue anyway? [y/N]: " answer
        [[ "$answer" =~ ^[Yy]$ ]] || return 1
    fi
}

show_status() {
    printf '\n========== ZRAM STATUS ==========\n'

    if command -v zramctl >/dev/null 2>&1; then
        zramctl || true
    else
        warn "zramctl is not installed."
    fi

    printf '\n========== ACTIVE SWAP ==========\n'
    swapon --show 2>/dev/null || true

    printf '\n========== MEMORY ==========\n'
    free -h 2>/dev/null || true

    printf '\n========== SERVICE ==========\n'
    systemctl status "$SERVICE" --no-pager 2>/dev/null || true

    printf '\n========== CONFIGURATION ==========\n'
    if [[ -r "$CONFIG_FILE" ]]; then
        cat "$CONFIG_FILE"
    else
        warn "$CONFIG_FILE does not exist."
    fi

    printf '\n========== SWAPPINESS ==========\n'
    cat /proc/sys/vm/swappiness 2>/dev/null || true

    printf '\n========== MEMORY PRESSURE ==========\n'
    cat /proc/pressure/memory 2>/dev/null || true
}

install_tools() {
    require_root
    info "Installing zram-tools..."
    apt-get update || return 1
    apt-get install -y zram-tools || return 1

    if [[ ! -f "$CONFIG_FILE" ]]; then
        warn "Package installed, but $CONFIG_FILE was not created."
        return 1
    fi

    success "zram-tools is installed."
}

backup_config() {
    if [[ -f "$CONFIG_FILE" ]]; then
        local backup="${CONFIG_FILE}.backup.$(date +%Y%m%d-%H%M%S)"
        cp -a "$CONFIG_FILE" "$backup" || return 1
        success "Configuration backup created: $backup"
    else
        warn "No existing configuration file found. A new one will be created."
        install -d -m 0755 "$(dirname "$CONFIG_FILE")" || return 1
        touch "$CONFIG_FILE" || return 1
    fi
}

write_setting() {
    local key="$1"
    local value="$2"
    local file="$3"
    local tmp

    tmp="$(mktemp)" || return 1

    # Remove active assignments for this key, but leave explanatory comments intact.
    awk -v key="$key" '
        {
            line=$0
            sub(/^[[:space:]]*/, "", line)
            if (line ~ ("^" key "[[:space:]]*=")) next
            print $0
        }
    ' "$file" > "$tmp" || { rm -f "$tmp"; return 1; }

    printf '%s=%s\n' "$key" "$value" >> "$tmp"
    cat "$tmp" > "$file"
    local result=$?
    rm -f "$tmp"
    return "$result"
}

configure_zram() {
    require_root

    if ! dpkg-query -W -f='${Status}' zram-tools 2>/dev/null | grep -q "install ok installed"; then
        warn "zram-tools is not installed."
        read -r -p "Install it now? [Y/n]: " answer
        if [[ ! "$answer" =~ ^[Nn]$ ]]; then
            install_tools || return 1
        else
            return 1
        fi
    fi

    local algo percent priority
    printf '\nChoose a compression algorithm:\n'
    printf '  1) zstd (good compression; selected by default)\n'
    printf '  2) lz4  (typically faster, often lower compression)\n'
    read -r -p "Selection [1]: " choice
    case "${choice:-1}" in
        1) algo="zstd" ;;
        2) algo="lz4" ;;
        *) warn "Invalid selection."; return 1 ;;
    esac

    printf '\nChoose the ZRAM logical device size as a percentage of memory.\n'
    printf 'For an 8 GB-class computer, 50%% is a reasonable starting point, not a universal optimum.\n'
    read -r -p "Percentage [50]: " percent
    percent="${percent:-$DEFAULT_PERCENT}"
    if ! [[ "$percent" =~ ^[0-9]+$ ]] || (( percent < 10 || percent > 100 )); then
        error "Enter a whole number from 10 to 100."
        return 1
    fi

    printf '\nChoose ZRAM swap priority. A higher number is preferred over lower-priority swap.\n'
    read -r -p "Priority [100]: " priority
    priority="${priority:-$DEFAULT_PRIORITY}"
    if ! [[ "$priority" =~ ^[0-9]+$ ]] || (( priority < 1 || priority > 32767 )); then
        error "Enter a whole number from 1 to 32767."
        return 1
    fi

    backup_config || return 1

    # Keep existing comments, but ensure only one active value for each setting.
    write_setting "ALGO" "$algo" "$CONFIG_FILE" || return 1
    write_setting "PERCENT" "$percent" "$CONFIG_FILE" || return 1
    write_setting "PRIORITY" "$priority" "$CONFIG_FILE" || return 1

    success "Configuration written to $CONFIG_FILE:"
    printf '  ALGO=%s\n  PERCENT=%s\n  PRIORITY=%s\n' "$algo" "$percent" "$priority"
    printf '  SIZE remains unset; PERCENT controls device size.\n'

    printf '\nThe current ZRAM device must be recreated to apply the new settings.\n'
    warn "Stopping ZRAM temporarily removes it from active swap. Do not continue if the system is under severe memory pressure."
    printf 'Current memory and swap:\n'
    free -h
    swapon --show

    read -r -p "Apply now by stopping and starting zramswap.service? [y/N]: " apply
    if [[ "$apply" =~ ^[Yy]$ ]]; then
        systemctl stop "$SERVICE" || {
            error "Could not stop $SERVICE. Check: systemctl status $SERVICE"
            return 1
        }

        if swapon --show --noheadings | awk '{print $1}' | grep -qx '/dev/zram0'; then
            error "/dev/zram0 is still active after stopping the service. Not attempting to force changes."
            return 1
        fi

        systemctl enable "$SERVICE" || return 1
        systemctl start "$SERVICE" || {
            error "Could not start $SERVICE. Check its logs with: journalctl -u $SERVICE -b"
            return 1
        }

        success "ZRAM service restarted."
        verify_zram
    else
        info "Configuration saved but not applied. Apply it later from the menu."
    fi
}

verify_zram() {
    printf '\n========== ZRAM DEVICE ==========\n'
    zramctl || true
    printf '\n========== SWAP PRIORITIES ==========\n'
    swapon --show || true

    if zramctl 2>/dev/null | grep -q '/dev/zram0'; then
        success "A ZRAM device is present."
    else
        warn "No /dev/zram0 device was detected. Inspect service status and logs."
    fi
}

restart_service() {
    require_root
    warn "Restarting ZRAM requires removing its active device from swap temporarily."
    free -h
    swapon --show
    read -r -p "Continue? [y/N]: " answer
    [[ "$answer" =~ ^[Yy]$ ]] || return 0

    systemctl stop "$SERVICE" || return 1
    systemctl enable "$SERVICE" || return 1
    systemctl start "$SERVICE" || return 1
    verify_zram
}

show_logs() {
    printf '\nRecent zramswap service logs:\n'
    journalctl -u "$SERVICE" -b -n 80 --no-pager 2>/dev/null || true
}

monitor_live() {
    if ! command -v watch >/dev/null 2>&1; then
        warn "'watch' is unavailable. Install procps to use live monitoring."
        return
    fi
    watch -n 2 'echo "=== MEMORY ==="; free -h; echo; echo "=== SWAP ==="; swapon --show; echo; echo "=== ZRAM ==="; zramctl'
}

set_swappiness_temporary() {
    require_root
    local current value
    current="$(cat /proc/sys/vm/swappiness)"
    printf 'Current swappiness: %s\n' "$current"
    printf 'Swappiness influences the kernel memory-reclaim balance; it is not a RAM percentage.\n'
    read -r -p "Enter a temporary value from 0 to 200 (or Enter to cancel): " value
    [[ -z "$value" ]] && return 0
    if ! [[ "$value" =~ ^[0-9]+$ ]] || (( value > 200 )); then
        error "Enter a whole number from 0 to 200."
        return 1
    fi
    sysctl "vm.swappiness=$value" || return 1
    success "Temporary swappiness set to $value. It normally resets at reboot unless separately configured."
}

main_menu() {
    while true; do
        clear 2>/dev/null || true
        printf '%s\n' "=========================================="
        printf '%s\n' "       UBUNTU ZRAM INTERACTIVE MANAGER"
        printf '%s\n' "=========================================="
        printf 'OS: %s\n' "$(. /etc/os-release 2>/dev/null; echo "${PRETTY_NAME:-unknown}")"
        printf '\n'
        printf '%s\n' \
            "1) Show memory, swap and ZRAM status" \
            "2) Install zram-tools" \
            "3) Configure ZRAM interactively" \
            "4) Restart/apply current ZRAM configuration" \
            "5) Live memory and ZRAM monitor" \
            "6) View zramswap service logs" \
            "7) Temporarily change swappiness" \
            "0) Exit"
        printf '\n'
        read -r -p "Choose an option: " choice

        case "$choice" in
            1) show_status; pause ;;
            2) install_tools; pause ;;
            3) configure_zram; pause ;;
            4) restart_service; pause ;;
            5) monitor_live ;;
            6) show_logs; pause ;;
            7) set_swappiness_temporary; pause ;;
            0) printf 'Goodbye.\n'; exit 0 ;;
            *) warn "Invalid choice."; pause ;;
        esac
    done
}

check_ubuntu || exit 1
main_menu
