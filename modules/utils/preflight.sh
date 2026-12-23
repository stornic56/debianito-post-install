# shellcheck shell=bash
# modules/utils/preflight.sh — Pre-flight checks, time synchronisation and Debian release detection.
# Sourced by modules/utils.sh (aggregator); not executed directly.


# OS identity populated by detect_debian_version(); read by every module,
# which is why it is exported from its owning file.
export DEBIAN_VERSION=""

# --------------------------
# Pre-flight checks
# --------------------------
check_root() {
    if [ "$EUID" -eq 0 ]; then
        echo -e "${RED}Do not run this script as root. Use a normal user with sudo.${NC}"
        exit 1
    fi
}

check_sudo() {
    if ! sudo -v; then
        echo -e "${RED}This script requires sudo privileges.${NC}"
        exit 1
    fi
}

# -------------------------------------------------------------------
# Robust time sync: NTP + timezone validation + service restart
# -------------------------------------------------------------------
_ensure_time_synced() {
    command -v timedatectl &>/dev/null || return

    # ── Step 1: Force NTP active ──
    sudo timedatectl set-ntp true --no-ask-password 2>/dev/null || true

    # ── Step 2: Validate timezone ──
    local tz
    tz=$(timedatectl show -p Timezone --value 2>/dev/null || echo "")
    if [ -z "$tz" ] || [ "$tz" = "n/a" ] || [ "$tz" = "Etc/UTC" ]; then
        if [ -n "${DISPLAY:-}" ] || [ -n "${SSH_TTY:-}" ]; then
            _msg "Timezone" \
                "Your system timezone is not set or is set to UTC.\n\nThe script will now open the timezone\nconfiguration tool to set your local timezone." 12 60
            sudo env LC_ALL=C LANGUAGE=C dpkg-reconfigure tzdata || true
            echo -e "${GREEN}Timezone configured: $(timedatectl show -p Timezone --value 2>/dev/null)${NC}"
        else
            echo -e "${YELLOW}Timezone not set. Run 'sudo dpkg-reconfigure tzdata' later.${NC}"
        fi
    fi

    # ── Step 3: Install/ensure systemd-timesyncd ──
    if ! is_installed systemd-timesyncd; then
        sudo DEBIAN_FRONTEND=noninteractive apt install -y systemd-timesyncd || true
    fi
    sudo systemctl enable systemd-timesyncd 2>/dev/null || true
    sudo systemctl restart systemd-timesyncd 2>/dev/null || true

    # ── Step 4: Verify result ──
    sleep 2
    if timedatectl show --property=NTPSynchronized --value 2>/dev/null | grep -q yes; then
        echo -e "${GREEN}Time synchronized: $(date '+%Y-%m-%d %H:%M')${NC}"
    else
        echo -e "${YELLOW}NTP sync did not complete yet (may need a moment).${NC}"
    fi
}

# --------------------------------
# Debian version detection
# --------------------------------
detect_debian_version() {
    if ! command -v lsb_release &>/dev/null; then
        if [ -f /etc/os-release ]; then
            DEBIAN_CODENAME=$(grep -oP 'VERSION_CODENAME=\K\w+' /etc/os-release 2>/dev/null || echo "")
        fi
        if [ -z "$DEBIAN_CODENAME" ]; then
            _ensure_time_synced || true
            sudo apt update -qq 2>/dev/null && sudo apt install -y -qq lsb-release || true
        fi
    fi
    if [ -z "$DEBIAN_CODENAME" ]; then
        DEBIAN_CODENAME=$(lsb_release -cs 2>/dev/null || echo "")
    fi
    case "$DEBIAN_CODENAME" in
    bullseye) DEBIAN_VERSION="11" ;;
    bookworm) DEBIAN_VERSION="12" ;;
    trixie) DEBIAN_VERSION="13" ;;
    *)
        echo -e "${RED}Unsupported Debian version: '$DEBIAN_CODENAME'. Only 11 (bullseye), 12 (bookworm) and 13 (trixie) are supported.${NC}"
        exit 1
        ;;
    esac
}
