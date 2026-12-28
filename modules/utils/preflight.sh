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
# Session fast-path: once the clock is known good there is no point in
# re-running timedatectl / restarting the daemon every time
# _ensure_apt_updated() is called after a cache invalidation.
TIME_SYNCED="${TIME_SYNCED:-0}"

# True when any NTP daemon is already installed. Installing
# systemd-timesyncd over chrony/ntpsec would conflict (they all
# `Conflicts: time-daemon`), so it is only a last resort.
_has_time_daemon() {
    local p
    for p in systemd-timesyncd chrony ntpsec openntpd ntp; do
        if is_installed "$p"; then
            return 0
        fi
    done
    return 1
}

# shellcheck disable=SC2120  # --force is optional; _prefs_date_time passes it.
_ensure_time_synced() {
    local force=0
    [ "${1:-}" = "--force" ] && force=1

    if [ "$TIME_SYNCED" = "1" ] && [ "$force" -eq 0 ]; then
        return 0
    fi

    # systemd as PID 1 is required for timedatectl to mean anything.
    # SYSTEMD_RUN_DIR is overridable for tests.
    if ! command -v timedatectl &>/dev/null || [ ! -d "${SYSTEMD_RUN_DIR:-/run/systemd/system}" ]; then
        echo -e "${YELLOW}Systemd not active; skipping NTP time sync.${NC}"
        return 0
    fi

    # ── Step 1: Force NTP active ──
    sudo timedatectl set-ntp true --no-ask-password 2>/dev/null || true

    # ── Step 2: Validate timezone (once per session) ──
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

    # ── Step 3: Already synchronized? ──
    if timedatectl show --property=NTPSynchronized --value 2>/dev/null | grep -q yes; then
        echo -e "${GREEN}Time synchronized: $(date '+%Y-%m-%d %H:%M')${NC}"
        TIME_SYNCED=1
        return 0
    fi

    # ── Step 4: Install/ensure an NTP daemon ──
    if ! _has_time_daemon; then
        sudo DEBIAN_FRONTEND=noninteractive apt install -y systemd-timesyncd || true
    fi
    if is_installed systemd-timesyncd; then
        sudo systemctl enable systemd-timesyncd 2>/dev/null || true
        sudo systemctl restart systemd-timesyncd 2>/dev/null || true
    fi

    # ── Step 5: Verify result ──
    sleep 2
    if timedatectl show --property=NTPSynchronized --value 2>/dev/null | grep -q yes; then
        echo -e "${GREEN}Time synchronized: $(date '+%Y-%m-%d %H:%M')${NC}"
        TIME_SYNCED=1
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
