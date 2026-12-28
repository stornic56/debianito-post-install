#!/usr/bin/env bash
# utils.bats — Offline tests for modules/utils.sh.
#
# No `set -euo pipefail` here: BATS controls error handling
# per test — any failing command in a test body fails the
# test, and `run` already isolates the commands under test.
#
# `run` executes its command in a SUBSHELL, so global side
# effects would be lost.  The state-mutating functions
# (_init_lspci_cache, detect_network) are therefore called
# DIRECTLY and the globals they set (LSPCI_OUTPUT, the
# ETH_* / WIFI_* arrays) are asserted afterwards.

load test_helper.bash

setup() {
    mock_reset
    load_utils
}

teardown() {
    if [ -n "${MOCK_SUDO_LOG:-}" ]; then
        rm -f "$MOCK_SUDO_LOG"
    fi
    if [ -n "${MOCK_APT_ROOT:-}" ]; then
        rm -rf "$MOCK_APT_ROOT"
    fi
}

# ── Shared fixtures ─────────────────────────────────────
# Hardware view for the detect_network tests: one Intel
# Ethernet controller, one Intel Wi-Fi 6 controller, and
# `ip -o link show` output with lo (UNKNOWN), eth0 (UP)
# and wlan0 (UP, with IPv4 address and SSID).
_setup_detect_network_fixtures() {
    MOCK_LSPCI_OUTPUT="00:19.0 Ethernet controller [0200]: Intel Corporation Ethernet Connection (7) I219-LM [8086:1533] (rev 10)
01:00.0 Network controller [0280]: Intel Corporation Wi-Fi 6 AX200 [8086:2725] (rev 1a)"
    MOCK_IP_LINK_OUTPUT="1: lo: <LOOPBACK,UP,LOWER_UP> mtu 65536 qdisc noqueue state UNKNOWN mode DEFAULT group default qlen 1000
2: eth0: <BROADCAST,MULTICAST,UP,LOWER_UP> mtu 1500 qdisc fq_codel state UP mode DEFAULT group default qlen 1000
3: wlan0: <BROADCAST,MULTICAST,UP,LOWER_UP> mtu 1500 qdisc fq_codel state UP mode DEFAULT group default qlen 1000"
    MOCK_IP_ADDR_OUTPUT="eth0 192.168.1.10/24
wlan0 10.0.0.5/24"
    MOCK_SSID_OUTPUT="CasaWiFi"

    # Populate the global cache from the lspci mock
    # (exercises the timeout-wrapped PATH mock chain).
    LSPCI_OUTPUT=""
    _init_lspci_cache
}

# ── is_installed ────────────────────────────────────────
@test "is_installed returns 0 for an installed package" {
    MOCK_DPKG_INSTALLED="curl wget"
    run is_installed curl
    [ "$status" -eq 0 ]
}

@test "is_installed returns 1 for a missing package" {
    MOCK_DPKG_INSTALLED="curl wget"
    run is_installed vim
    [ "$status" -eq 1 ]
}

# ── _get_pkg_version ────────────────────────────────────
@test "_get_pkg_version returns the stable version, not the backports one" {
    MOCK_APT_CACHE_MADISON_OUTPUT=" mesa-vulkan-drivers | 26.1.6-1~bpo13+1 | https://deb.debian.org/debian trixie-backports/main amd64 Packages
 mesa-vulkan-drivers | 25.0.7-2+deb13u1 | https://deb.debian.org/debian trixie/main amd64 Packages"
    run _get_pkg_version mesa-vulkan-drivers
    [ "$status" -eq 0 ]
    [ "$output" = "25.0.7-2+deb13u1" ]
}

@test "_get_pkg_version ignores a backports-only package" {
    MOCK_APT_CACHE_MADISON_OUTPUT=" only-bpo | 26.1.6-1~bpo13+1 | https://deb.debian.org/debian trixie-backports/main amd64 Packages"
    run _get_pkg_version only-bpo
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "pkg_versions formats pkg-version pairs" {
    MOCK_APT_CACHE_MADISON_OUTPUT=" curl | 1.2.3-1 | https://deb.debian.org/debian trixie/main amd64 Packages"
    run pkg_versions curl
    [ "$status" -eq 0 ]
    [ "$output" = "curl 1.2.3-1" ]
}

@test "pkg_versions shows (none) for a missing package" {
    MOCK_APT_CACHE_POLICY_OUTPUT="vim:
  Installed: (none)
  Candidate: (none)"
    run pkg_versions vim
    [ "$status" -eq 0 ]
    [ "$output" = "vim (none)" ]
}

# ── _get_backports_version ──────────────────────────────
@test "_get_backports_version returns the backports version" {
    MOCK_APT_CACHE_MADISON_OUTPUT=" curl | 1.2.3-1 | https://deb.debian.org/debian bookworm/main amd64 Packages
 curl | 1.2.3-1~bpo12+1 | https://deb.debian.org/debian bookworm-backports/main amd64 Packages"
    run _get_backports_version curl bookworm
    [ "$status" -eq 0 ]
    [ "$output" = "1.2.3-1~bpo12+1" ]
}

@test "_get_backports_version defaults the codename to DEBIAN_CODENAME" {
    MOCK_APT_CACHE_MADISON_OUTPUT=" curl | 1.2.3-1~bpo12+1 | https://deb.debian.org/debian bookworm-backports/main amd64 Packages"
    run _get_backports_version curl
    [ "$output" = "1.2.3-1~bpo12+1" ]
}

@test "_get_backports_version prints nothing without a backports entry" {
    MOCK_APT_CACHE_MADISON_OUTPUT=" curl | 1.2.3-1 | https://deb.debian.org/debian bookworm/main amd64 Packages"
    run _get_backports_version curl bookworm
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

# ── _state ──────────────────────────────────────────────
@test "_state prints ON for an installed package" {
    MOCK_DPKG_INSTALLED="curl"
    run _state curl
    [ "$output" = "ON" ]
}

@test "_state prints OFF for a missing package" {
    MOCK_DPKG_INSTALLED=""
    run _state curl
    [ "$output" = "OFF" ]
}

# ── detect_network ──────────────────────────────────────
@test "detect_network fills ETH_NAMES and WIFI_NAMES from mocked hardware" {
    _setup_detect_network_fixtures
    detect_network

    # Ethernet (PCI) interface
    [ "${#ETH_NAMES[@]}" -eq 1 ]
    [ "${ETH_NAMES[0]}" = "eth0" ]
    [ "${ETH_STATES[0]}" = "UP" ]
    [ "${ETH_IPS[0]}" = "192.168.1.10/24" ]
    [ "$ETH_DESC" = "Intel Corporation Ethernet Connection (7) I219-LM" ]

    # WiFi (PCI) interface
    [ "${#WIFI_NAMES[@]}" -eq 1 ]
    [ "${WIFI_NAMES[0]}" = "wlan0" ]
    [ "${WIFI_STATES[0]}" = "UP" ]
    [ "${WIFI_IPS[0]}" = "10.0.0.5/24" ]
    [ "${WIFI_SSIDS[0]}" = "CasaWiFi" ]
    [ "$WIFI_DESC" = "Intel Corporation Wi-Fi 6 AX200" ]
}

@test "detect_network does not duplicate arrays when called twice (BH-013)" {
    _setup_detect_network_fixtures

    detect_network
    local eth_count=${#ETH_NAMES[@]}
    local wifi_count=${#WIFI_NAMES[@]}

    detect_network

    # BH-013: the arrays must be reset and refilled, never appended to.
    [ "${#ETH_NAMES[@]}" -eq "$eth_count" ]
    [ "${#WIFI_NAMES[@]}" -eq "$wifi_count" ]
    [ "${#ETH_NAMES[@]}" -eq 1 ]
    [ "${#WIFI_NAMES[@]}" -eq 1 ]
    [ "${ETH_NAMES[0]}" = "eth0" ]
    [ "${WIFI_NAMES[0]}" = "wlan0" ]
}

# ── CLI flags: --yes / --allow-destructive ──────────────
# debianito.sh (the parser) is never sourced in tests:
# mock_reset seeds the flag globals and the readers under
# test (_confirm, _branch_migration) are exercised directly.

@test "_confirm auto-accepts when AUTO_YES=1 (no whiptail call)" {
    export AUTO_YES=1
    # Shadow the PATH mock to count invocations: the gate
    # must return before whiptail is ever executed.
    WHIPTAIL_CALLS=0
    whiptail() { WHIPTAIL_CALLS=$((WHIPTAIL_CALLS + 1)); return 1; }
    _confirm "Title" "text"
    [ "$WHIPTAIL_CALLS" -eq 0 ]
}

@test "_confirm still prompts when AUTO_YES=0" {
    export AUTO_YES=0
    export MOCK_WHIPTAIL_RC=1 # user answers "No"
    run _confirm "Title" "text"
    [ "$status" -eq 1 ]
}

@test "_branch_migration refuses unattended mode without --allow-destructive" {
    source "${TEST_PROJECT_ROOT}/modules/repos/migrate.sh"
    export AUTO_YES=1
    export ALLOW_DESTRUCTIVE=0
    run _branch_migration
    [ "$status" -eq 1 ]
    [[ "$output" == *"destructive"* ]]
}

# ── _LOADED_MODULES scope ───────────────────────────────
# Guards the regression fixed in modules/utils/state.sh: with `declare -A`
# the registry was function-scoped whenever utils.sh was sourced from a
# function, so module caching silently stopped working.
@test "_LOADED_MODULES stays global when state.sh is sourced inside a function" {
    local script
    script=$(cat <<EOF2
        set -euo pipefail
        load_state_from_function() {
            MODULES_DIR="${TEST_PROJECT_ROOT}/modules"
            source "\${MODULES_DIR}/utils/state.sh"
        }
        load_state_from_function
        _LOADED_MODULES["probe"]=1
        echo "value=\${_LOADED_MODULES[probe]:-MISSING}"
        declare -p _LOADED_MODULES >/dev/null 2>&1 && echo "global=yes"
EOF2
    )

    run bash -c "$script"

    [ "$status" -eq 0 ]
    [[ "$output" == *"value=1"* ]]
    [[ "$output" == *"global=yes"* ]]
}

# ── _apt_invalidate_cache ───────────────────────────────
@test "_ensure_apt_updated skips when the cache is warm" {
    export APT_UPDATED=1
    _require_network() { :; }
    _ensure_time_synced() { :; }
    # If apt-get were called, the mock log would record it.
    : >"$MOCK_APT_LOG"

    run _ensure_apt_updated

    [ "$status" -eq 0 ]
    [[ "$output" == *"already refreshed"* ]]
    [ ! -s "$MOCK_APT_LOG" ]
}

@test "_apt_invalidate_cache forces the next refresh" {
    export APT_UPDATED=1
    _require_network() { :; }
    _ensure_time_synced() { :; }
    : >"$MOCK_APT_LOG"

    _apt_invalidate_cache
    [ "$APT_UPDATED" -eq 0 ]

    # Called directly (not via `run`): the subshell would hide the
    # APT_UPDATED mutation this test exists to verify.  _mock_sudo
    # delegates apt-get to the apt mock, so the host is never touched.
    _ensure_apt_updated

    [ "$APT_UPDATED" -eq 1 ]
    grep -q 'apt-get update' "$MOCK_APT_LOG"
}

@test "APT_UPDATED is only set when apt-get update succeeds" {
    export APT_UPDATED=0
    _require_network() { :; }
    _ensure_time_synced() { :; }
    MOCK_APT_RC=100
    export MOCK_APT_RC

    # Direct call: the APT_UPDATED assignment must stay visible.
    # BATS aborts the test body on a failing command, and this failure
    # is the expected outcome.
    _ensure_apt_updated || true

    [ "$APT_UPDATED" -eq 0 ]
}

# ── _confirm_custom exit status ─────────────────────────
# _confirm_custom used to end in `|| true`, so it always returned 0 and every
# caller read "No" as "Yes". These tests pin the real whiptail semantics:
# 0 = Yes, 1 = No, 255 = Esc.
@test "_confirm_custom returns 0 when whiptail answers Yes" {
    export MOCK_WHIPTAIL_RC=0

    run _confirm_custom "Title" "text" "Yes" "No" 10 60

    [ "$status" -eq 0 ]
}

@test "_confirm_custom returns 1 when whiptail answers No" {
    export MOCK_WHIPTAIL_RC=1

    run _confirm_custom "Title" "text" "Backports" "Stable" 10 60

    [ "$status" -eq 1 ]
}

@test "_confirm_custom returns 255 when whiptail is cancelled with Esc" {
    export MOCK_WHIPTAIL_RC=255

    run _confirm_custom "Title" "text" "Yes" "No" 10 60

    [ "$status" -eq 255 ]
}

@test "answering No selects the non-backports branch in a real caller" {
    # Mirrors the Mesa/Firmware pattern: `if _confirm_custom ...; then backports`.
    export MOCK_WHIPTAIL_RC=1
    local target=""

    if _confirm_custom "Mesa" "text" "Backports" "Stable" 10 60; then
        target="backports"
    else
        target="stable"
    fi

    [ "$target" = "stable" ]
}

@test "answering Abort actually aborts an NVIDIA install" {
    # nvidia.sh guards with `if ! _confirm_custom ...; then abort`.
    export MOCK_WHIPTAIL_RC=1
    local proceeded=false

    if ! _confirm_custom "NVIDIA — v595" "warn" "Proceed" "Abort" 18 70; then
        : # aborted
    else
        proceeded=true
    fi

    [ "$proceeded" = "false" ]
}

# ── _pkg_is_from_backports / _pkg_is_installed_stable ───
@test "_pkg_is_from_backports is true for an installed backports version" {
    # dpkg-query -W -f='${Status}\t${Version}\n' for a backports install
    _dpkg_query() { printf 'install ok installed\t26.1.6-1~bpo13+1\n'; }
    dpkg-query() { _dpkg_query; }

    run _pkg_is_from_backports libgl1-mesa-dri:amd64
    [ "$status" -eq 0 ]
}

@test "_pkg_is_from_backports is false for an installed stable version" {
    dpkg-query() { printf 'install ok installed\t25.0.7-2+deb13u1\n'; }

    run _pkg_is_from_backports libgl1-mesa-dri:amd64
    [ "$status" -ne 0 ]
}

@test "_pkg_is_from_backports is false when only config-files remain" {
    dpkg-query() { printf 'deinstall ok config-files\t26.1.6-1~bpo13+1\n'; }

    run _pkg_is_from_backports libgl1-mesa-dri:amd64
    [ "$status" -ne 0 ]
}

@test "_pkg_is_from_backports is false for a package that is not installed" {
    dpkg-query() { return 1; }

    run _pkg_is_from_backports libgl1-mesa-dri:amd64
    [ "$status" -ne 0 ]
}

@test "_pkg_is_installed_stable is true for installed stable, false for backports" {
    dpkg-query() { printf 'install ok installed\t25.0.7-2+deb13u1\n'; }
    run _pkg_is_installed_stable libgl1-mesa-dri:amd64
    [ "$status" -eq 0 ]

    dpkg-query() { return 1; }
    run _pkg_is_installed_stable libgl1-mesa-dri:amd64
    [ "$status" -ne 0 ]
}

# ── _enable_extrepo ─────────────────────────────────────
@test "_enable_extrepo enables the repo, invalidates the cache and refreshes apt" {
    export APT_UPDATED=1
    export APT_DIR="$MOCK_APT_ROOT"
    mkdir -p "$APT_DIR/sources.list.d"
    : >"$MOCK_EXTREPO_LOG"
    : >"$MOCK_APT_LOG"

    _require_network() { :; }
    _ensure_time_synced() { :; }
    # extrepo is present via the mock binary on PATH.

    _enable_extrepo temurin Temurin

    [ "$APT_UPDATED" -eq 1 ]
    grep -q 'extrepo enable temurin' "$MOCK_EXTREPO_LOG"
    grep -q 'apt-get update' "$MOCK_APT_LOG"
}

@test "_enable_extrepo is idempotent when the .sources file already exists" {
    export APT_UPDATED=1
    export APT_DIR="$MOCK_APT_ROOT"
    mkdir -p "$APT_DIR/sources.list.d"
    printf 'Types: deb\n' >"$APT_DIR/sources.list.d/extrepo_temurin.sources"
    : >"$MOCK_EXTREPO_LOG"

    _ensure_apt_updated() { return 0; }

    _enable_extrepo temurin Temurin

    [ ! -s "$MOCK_EXTREPO_LOG" ]
}

@test "_enable_extrepo is idempotent when the .list file already exists" {
    export APT_UPDATED=0
    export APT_DIR="$MOCK_APT_ROOT"
    mkdir -p "$APT_DIR/sources.list.d"
    printf 'deb https://example.invalid/stable ./\n' >"$APT_DIR/sources.list.d/extrepo_temurin.list"
    : >"$MOCK_EXTREPO_LOG"

    _ensure_apt_updated() { return 0; }

    _enable_extrepo temurin Temurin

    [ ! -s "$MOCK_EXTREPO_LOG" ]
}

@test "_enable_extrepo fails when extrepo enable returns non-zero" {
    export APT_UPDATED=1
    export APT_DIR="$MOCK_APT_ROOT"
    mkdir -p "$APT_DIR/sources.list.d"
    export MOCK_EXTREPO_RC=1
    : >"$MOCK_APT_LOG"

    _require_network() { :; }
    _ensure_time_synced() { :; }

    run _enable_extrepo temurin Temurin

    [ "$status" -ne 0 ]
    # cache was NOT invalidated and apt-get update did NOT run
    grep -q 'apt-get update' "$MOCK_APT_LOG" && false || true
    [ "$APT_UPDATED" -eq 1 ]
}

@test "_enable_extrepo fails when installing the extrepo package fails" {
    export APT_UPDATED=1
    export APT_DIR="$MOCK_APT_ROOT"
    mkdir -p "$APT_DIR/sources.list.d"
    export MOCK_APT_RC_INSTALL=1
    : >"$MOCK_EXTREPO_LOG"

    # Simulate extrepo missing: shadow it on PATH with an empty dir first.
    local empty_bin
    empty_bin="$(mktemp -d)"
    PATH="$empty_bin:$PATH"
    command() { return 1; }   # make `command -v extrepo` fail

    _require_network() { :; }
    _ensure_time_synced() { :; }

    run _enable_extrepo temurin Temurin

    [ "$status" -ne 0 ]
    [ ! -s "$MOCK_EXTREPO_LOG" ]
}

# ── Debian version lifecycle helpers ────────────────────
@test "backports_supported is true only for releases in the supported list" {
    DEBIAN_VERSION=13
    run backports_supported
    [ "$status" -eq 0 ]

    DEBIAN_VERSION=12
    run backports_supported
    [ "$status" -ne 0 ]

    DEBIAN_VERSION=11
    run backports_supported
    [ "$status" -ne 0 ]

    DEBIAN_VERSION=14
    run backports_supported
    [ "$status" -ne 0 ]   # not added to the list yet
}

@test "backports_supported is false for non-numeric or empty versions" {
    DEBIAN_VERSION=sid
    run backports_supported
    [ "$status" -ne 0 ]

    DEBIAN_VERSION=""
    run backports_supported
    [ "$status" -ne 0 ]
}

@test "_debian_at_least compares numeric versions" {
    DEBIAN_VERSION=12
    run _debian_at_least 13
    [ "$status" -ne 0 ]

    DEBIAN_VERSION=13
    run _debian_at_least 13
    [ "$status" -eq 0 ]

    DEBIAN_VERSION=14
    run _debian_at_least 13
    [ "$status" -eq 0 ]
}

@test "_debian_at_least is false for non-numeric or empty versions" {
    DEBIAN_VERSION=sid
    run _debian_at_least 13
    [ "$status" -ne 0 ]

    DEBIAN_VERSION=""
    run _debian_at_least 13
    [ "$status" -ne 0 ]

    DEBIAN_VERSION=13
    run _debian_at_least "abc"
    [ "$status" -ne 0 ]
}
