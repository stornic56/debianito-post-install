# shellcheck shell=bash
# modules/utils/net.sh — Network connectivity checks.
# Sourced by modules/utils.sh (aggregator); not executed directly.


# Network check result cache: 0 = online, 1 = offline,
# empty = not checked yet (checked on first use).
_NET_STATUS=""

# ----------------------------------
# Network connectivity check
# ----------------------------------
# shellcheck disable=SC2120  # Optional probe target (default: deb.debian.org).
_check_network() {
    local target="${1:-deb.debian.org}"

    # Single bounded probe (worst case 3 s; the old
    # ping/wget/curl cascade could block up to 13 s).
    [[ "$target" =~ ^[a-zA-Z0-9.-]+$ ]] || return 1
    timeout 3 bash -c "</dev/tcp/${target}/80" &>/dev/null
}

# ── On-demand network check (non-blocking boot) ──
# The connectivity banner moved from boot to the first
# apt operation. _NET_STATUS caches the result so the
# probe runs at most once per session.
_require_network() {
    if [ -z "$_NET_STATUS" ]; then
        if _check_network; then
            _NET_STATUS=0
        else
            _NET_STATUS=1
            echo -e "${YELLOW}──────────────────────────────────────────${NC}"
            echo -e "${YELLOW} No internet connectivity detected.${NC}"
            echo -e "${YELLOW} Package installation will fail without network.${NC}"
            echo -e "${YELLOW}──────────────────────────────────────────${NC}"
        fi
    fi
    return "$_NET_STATUS"
}
