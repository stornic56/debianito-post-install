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
# Bounded NTP wait: TIME_SYNC_TIMEOUT checks, TIME_SYNC_POLL_INTERVAL seconds
# apart. Tests set the interval to 0 for an instant run.
TIME_SYNC_TIMEOUT="${TIME_SYNC_TIMEOUT:-8}"
TIME_SYNC_POLL_INTERVAL="${TIME_SYNC_POLL_INTERVAL:-1}"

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

# Read the clock from the Date: header of a plain-HTTP response and align
# the system clock to it when the skew is large.
#
# WHY plain http:// and not https://: if the clock is weeks or years off,
# TLS certificate validation fails and reproduces the very chicken-and-egg
# problem this function exists to break. HTTP has no TLS check.
#
# Returns 0 when the clock is now (or already was) within 60s of the remote
# time; 1 when the time could not be determined or adjusted.
_sync_time_from_http() {
    command -v curl &>/dev/null || return 1

    local header
    header=$(curl -fsSI --max-time 5 http://deb.debian.org 2>/dev/null |
        awk 'BEGIN{IGNORECASE=1} /^Date:/ { sub(/\r$/, ""); print substr($0, 6); exit }') || true
    [ -n "$header" ] || return 1

    local remote_epoch
    remote_epoch=$(date -u -d "$header" +%s 2>/dev/null) || return 1
    case "$remote_epoch" in
    '' | *[!0-9]*) return 1 ;;
    esac
    # Guard against a corrupted header or a 1970-looking date.
    [ "$remote_epoch" -ge 1700000000 ] || return 1

    local local_epoch
    local_epoch=$(date -u +%s 2>/dev/null) || return 1
    local diff=$((remote_epoch - local_epoch))
    [ "$diff" -lt 0 ] && diff=$((-diff))

    if [ "$diff" -le 60 ]; then
        echo -e "${GREEN}Clock is already aligned with the Debian HTTP server (skew ${diff}s).${NC}"
        return 0
    fi

    # timedatectl set-time fails while NTP=yes, so use date -u -s.
    if sudo date -u -s "@${remote_epoch}" >/dev/null 2>&1; then
        echo -e "${GREEN}System clock adjusted to the Debian HTTP server time (skew was ${diff}s).${NC}"
        return 0
    fi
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
        # Break the chicken-and-egg: with a wildly wrong clock, apt cannot
        # validate the InRelease file, so fix the clock first.
        _sync_time_from_http || true
        sudo DEBIAN_FRONTEND=noninteractive apt install -y systemd-timesyncd || true
    fi
    if is_installed systemd-timesyncd; then
        sudo systemctl enable systemd-timesyncd 2>/dev/null || true
        sudo systemctl restart systemd-timesyncd 2>/dev/null || true
    fi

    # ── Step 5: Wait for NTP, bounded ──
    local attempt=0
    while [ "$attempt" -lt "$TIME_SYNC_TIMEOUT" ]; do
        if timedatectl show --property=NTPSynchronized --value 2>/dev/null | grep -q yes; then
            echo -e "${GREEN}Time synchronized: $(date '+%Y-%m-%d %H:%M')${NC}"
            TIME_SYNCED=1
            return 0
        fi
        attempt=$((attempt + 1))
        [ "$attempt" -lt "$TIME_SYNC_TIMEOUT" ] && sleep "$TIME_SYNC_POLL_INTERVAL"
    done

    # ── Step 6: NTP did not converge; fall back to the HTTP Date header ──
    if _sync_time_from_http; then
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
