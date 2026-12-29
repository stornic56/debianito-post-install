#!/usr/bin/env bash
# gaming.bats — regression tests for the gaming installers.
#
# The installers create a temp file and clean it up with a RETURN trap.
# RETURN traps are not lexically scoped: a trap installed inside a function
# also fires when an ENCLOSING function returns, by which point the `local`
# variable it references is gone. Under `set -u` (the entry point enables
# `set -euo pipefail`) that aborts the whole run:
#
#   modules/gaming.sh: line 71: heroic_deb: unbound variable
#
# These tests run the real installers inside a `set -euo pipefail` shell,
# exactly like production, with their external commands stubbed.

load test_helper.bash

setup() {
    mock_reset
    load_utils
    # shellcheck source=/dev/null
    source "${TEST_PROJECT_ROOT}/modules/gaming.sh"
    DEBIAN_VERSION=13
    DEBIAN_CODENAME=trixie
    GAMING_ROOT="$TEST_PROJECT_ROOT"
}

# Builds a `bash -c` snippet that sources a real installer, stubs its
# external commands, and calls it from an enclosing function so the
# RETURN trap has a chance to fire out of scope.
_repro_script() {
    local installer="$1" stub_var="$2" marker="$3"
    cat <<EOF
set -euo pipefail
export TMPDIR="\${BATS_TMPDIR:-/tmp}"

# Stubs: no network, no apt, no real package work.
_run_cmd() { return 0; }
_msg() { :; }
_msg_red() { :; }
_confirm() { return 0; }
_pause() { :; }
curl() {
    printf '%s' '{"assets":[{"name":"Heroic-2.0-amd64.deb","browser_download_url":"https://example.com/Heroic-2.0-amd64.deb"}]}'
}
jq() { printf '%s\n' "https://example.com/Heroic-2.0-amd64.deb"; }
dpkg-deb() { return 0; }
sudo() { return 0; }

source "${GAMING_ROOT}/modules/gaming/${installer}"

enclosing() {
    ${stub_var} || true
    echo "${marker}"
}
enclosing
EOF
}

@test "install_heroic's RETURN trap does not abort an enclosing function" {
    run bash -c "$(_repro_script heroic.sh install_heroic ENCLOSING_RETURNED)"

    [[ "$output" == *"ENCLOSING_RETURNED"* ]]
    [[ "$output" != *"unbound variable"* ]]
    [ "$status" -eq 0 ]
}

@test "install_openrgb's RETURN trap does not abort an enclosing function" {
    run bash -c "$(_repro_script tools.sh install_openrgb ENCLOSING_RETURNED)"

    [[ "$output" == *"ENCLOSING_RETURNED"* ]]
    [[ "$output" != *"unbound variable"* ]]
    [ "$status" -eq 0 ]
}

@test "no gaming installer leaks a temp file when it returns early" {
    run bash -c "
        set -euo pipefail
        export TMPDIR=\"\${BATS_TMPDIR:-/tmp}/leak-check\"
        mkdir -p \"\$TMPDIR\"
        _run_cmd() { return 1; }   # forces the early-return path
        _msg() { :; }
        curl() { printf '%s' '{\"assets\":[]}'; }
        jq() { printf '%s\n' ''; }
        source '${GAMING_ROOT}/modules/gaming/heroic.sh'
        install_heroic || true
        find \"\$TMPDIR\" -name 'heroic-*' | wc -l
    "

    [ "$(echo "$output" | tr -d '[:space:]')" = "0" ]
}

# ── ensure_contrib_repo: contrib mutation must refresh apt ──────────
@test "ensure_contrib_repo adds contrib to Debian sources and refreshes apt" {
    export APT_UPDATED=1
    export APT_DIR="$MOCK_APT_ROOT"
    mkdir -p "$APT_DIR/sources.list.d"

    # Debian's own deb822 file, without contrib.
    cat >"$APT_DIR/sources.list.d/debian.sources" <<'SOURCES'
Types: deb
URIs: http://deb.debian.org/debian
Suites: trixie
Components: main
SOURCES

    # A third-party repository in the same directory: must NOT be edited.
    cat >"$APT_DIR/sources.list.d/thirdparty.sources" <<'SOURCES'
Types: deb
URIs: https://repo.example.com/apt
Suites: stable
Components: main
SOURCES

    _confirm() { return 0; }
    _ensure_time_synced() { :; }
    _require_network() { :; }
    : >"$MOCK_APT_LOG"

    ensure_contrib_repo

    # contrib landed in Debian's file only
    grep -q '^Components:.*contrib' "$APT_DIR/sources.list.d/debian.sources"
    ! grep -q 'contrib' "$APT_DIR/sources.list.d/thirdparty.sources"

    # the stale cache was invalidated and apt really refreshed
    grep -q 'apt-get update' "$MOCK_APT_LOG"
}

@test "ensure_contrib_repo skips the refresh when contrib is already present" {
    export APT_UPDATED=0
    export APT_DIR="$MOCK_APT_ROOT"
    mkdir -p "$APT_DIR/sources.list.d"
    cat >"$APT_DIR/sources.list.d/debian.sources" <<'SOURCES'
Types: deb
URIs: http://deb.debian.org/debian
Suites: trixie
Components: main contrib
SOURCES
    : >"$MOCK_APT_LOG"

    ensure_contrib_repo

    [ ! -s "$MOCK_APT_LOG" ]
}

# ── i386 architecture must refresh apt ──────────────────────────────
@test "enabling i386 invalidates the cache and refreshes apt" {
    export APT_UPDATED=1
    export MOCK_DPKG_FOREIGN_ARCHS=""   # i386 not active yet
    _ensure_time_synced() { :; }
    _require_network() { :; }
    : >"$MOCK_APT_LOG"

    _gaming_enable_i386_arch

    # dpkg --add-architecture reached the dpkg mock
    grep -q 'add-architecture i386' "$MOCK_DPKG_LOG"
    # and the index was refreshed despite the warm cache
    grep -q 'apt-get update' "$MOCK_APT_LOG"
}

@test "i386 already active means no refresh" {
    export APT_UPDATED=0
    export MOCK_DPKG_FOREIGN_ARCHS="i386"
    : >"$MOCK_APT_LOG"

    _gaming_enable_i386_arch

    [ ! -s "$MOCK_APT_LOG" ]
}

# ── _install_mesa_32bit: branch matched to the installed 64-bit Mesa ──
# A Multi-Arch pair must come from the same branch, and the user already
# chose 64-bit Mesa in the Graphics menu, so no dialog is shown when the
# 64-bit package reveals the branch.
@test "_install_mesa_32bit follows backports when 64-bit Mesa is from backports" {
    export DEBIAN_VERSION=13 DEBIAN_CODENAME=trixie
    is_backports_enabled() { echo "true"; }
    _get_pkg_version() { echo "25.0.7-2+deb13u1"; }
    _get_backports_version() { echo "26.1.6-1~bpo13+1"; }
    apt-cache() { return 0; }
    is_installed() { return 1; }                 # 32-bit not installed yet
    _pkg_is_from_backports() { return 0; }       # 64-bit from backports
    _pkg_is_installed_stable() { return 1; }
    _confirm_custom() { echo "WHIPTAIL_CALLED"; return 0; }
    _run_cmd() {
        printf '%s\n' "$2" >>"$BATS_TMPDIR/mesa32.log"
        return 0
    }
    : >"$BATS_TMPDIR/mesa32.log"

    run _install_mesa_32bit

    [[ "$output" != *"WHIPTAIL_CALLED"* ]]
    grep -q -- '-t trixie-backports' "$BATS_TMPDIR/mesa32.log"
}

@test "_install_mesa_32bit follows Stable when 64-bit Mesa is from Stable" {
    export DEBIAN_VERSION=13 DEBIAN_CODENAME=trixie
    is_backports_enabled() { echo "true"; }
    _get_pkg_version() { echo "25.0.7-2+deb13u1"; }
    _get_backports_version() { echo "26.1.6-1~bpo13+1"; }
    apt-cache() { return 0; }
    is_installed() { return 1; }
    _pkg_is_from_backports() { return 1; }
    _pkg_is_installed_stable() { return 0; }     # 64-bit from stable
    _confirm_custom() { echo "WHIPTAIL_CALLED"; return 0; }
    _run_cmd() {
        printf '%s\n' "$2" >>"$BATS_TMPDIR/mesa32.log"
        return 0
    }
    : >"$BATS_TMPDIR/mesa32.log"

    run _install_mesa_32bit

    [[ "$output" != *"WHIPTAIL_CALLED"* ]]
    ! grep -q -- '-t trixie-backports' "$BATS_TMPDIR/mesa32.log"
}

@test "_install_mesa_32bit asks when no 64-bit Mesa is installed" {
    export DEBIAN_VERSION=13 DEBIAN_CODENAME=trixie
    is_backports_enabled() { echo "true"; }
    _get_pkg_version() { echo "25.0.7-2+deb13u1"; }
    _get_backports_version() { echo "26.1.6-1~bpo13+1"; }
    apt-cache() { return 0; }
    is_installed() { return 1; }
    _pkg_is_from_backports() { return 1; }       # nothing installed
    _pkg_is_installed_stable() { return 1; }
    _confirm_custom() { echo "WHIPTAIL_CALLED rc=0"; return 0; }
    _run_cmd() {
        printf '%s\n' "$2" >>"$BATS_TMPDIR/mesa32.log"
        return 0
    }
    : >"$BATS_TMPDIR/mesa32.log"

    run _install_mesa_32bit

    [[ "$output" == *"WHIPTAIL_CALLED"* ]]
    grep -q -- '-t trixie-backports' "$BATS_TMPDIR/mesa32.log"
}

@test "_install_mesa_32bit respects a Stable choice in the fallback dialog" {
    export DEBIAN_VERSION=13 DEBIAN_CODENAME=trixie
    is_backports_enabled() { echo "true"; }
    _get_pkg_version() { echo "25.0.7-2+deb13u1"; }
    _get_backports_version() { echo "26.1.6-1~bpo13+1"; }
    apt-cache() { return 0; }
    is_installed() { return 1; }
    _pkg_is_from_backports() { return 1; }
    _pkg_is_installed_stable() { return 1; }
    # rc=1 is the "Stable" button: it must NOT add -t backports.
    _confirm_custom() { return 1; }
    _run_cmd() {
        printf '%s\n' "$2" >>"$BATS_TMPDIR/mesa32.log"
        return 0
    }
    : >"$BATS_TMPDIR/mesa32.log"

    run _install_mesa_32bit

    ! grep -q -- '-t trixie-backports' "$BATS_TMPDIR/mesa32.log"
}

# ── install_lutris: Multi-Arch target aligned with the 64-bit stack ──
@test "install_lutris uses Stable target when 64-bit graphics are stable" {
    export DEBIAN_CODENAME=trixie
    dpkg() { echo "i386"; }              # architecture list
    is_backports_enabled() { echo "true"; }
    _pkg_is_from_backports() { return 1; }
    _run_cmd() {
        printf '%s\n' "$2" >>"$BATS_TMPDIR/lutris.log"
        return 0
    }
    : >"$BATS_TMPDIR/lutris.log"

    run install_lutris

    grep -q 'apt install -y lutris wine64 wine32:i386' "$BATS_TMPDIR/lutris.log"
    ! grep -q -- '-t trixie-backports' "$BATS_TMPDIR/lutris.log"
}

@test "install_lutris targets backports when libwayland-egl1 is from backports" {
    export DEBIAN_CODENAME=trixie
    dpkg() { echo "i386"; }
    is_backports_enabled() { echo "true"; }
    _pkg_is_from_backports() {
        case "$1" in libwayland-egl1:amd64) return 0 ;; *) return 1 ;; esac
    }
    _run_cmd() {
        printf '%s\n' "$2" >>"$BATS_TMPDIR/lutris.log"
        return 0
    }
    : >"$BATS_TMPDIR/lutris.log"

    run install_lutris

    grep -q -- '-t trixie-backports' "$BATS_TMPDIR/lutris.log"
    grep -q 'wine32:i386' "$BATS_TMPDIR/lutris.log"
}

@test "install_lutris targets backports when libgl1-mesa-dri is from backports (bookworm)" {
    export DEBIAN_CODENAME=bookworm
    dpkg() { echo "i386"; }
    is_backports_enabled() { echo "true"; }
    _pkg_is_from_backports() {
        case "$1" in libgl1-mesa-dri:amd64) return 0 ;; *) return 1 ;; esac
    }
    _run_cmd() {
        printf '%s\n' "$2" >>"$BATS_TMPDIR/lutris.log"
        return 0
    }
    : >"$BATS_TMPDIR/lutris.log"

    run install_lutris

    grep -q -- '-t bookworm-backports' "$BATS_TMPDIR/lutris.log"
    grep -q 'wine32:i386' "$BATS_TMPDIR/lutris.log"
}

@test "install_lutris does not pass -t when backports repo is disabled" {
    export DEBIAN_CODENAME=trixie
    dpkg() { echo "i386"; }
    is_backports_enabled() { echo "false"; }   # repo disabled
    _pkg_is_from_backports() { return 0; }     # leftover ~bpo package
    _run_cmd() {
        printf '%s\n' "$2" >>"$BATS_TMPDIR/lutris.log"
        return 0
    }
    : >"$BATS_TMPDIR/lutris.log"

    run install_lutris

    ! grep -q -- '-t trixie-backports' "$BATS_TMPDIR/lutris.log"
    grep -q 'apt install -y lutris wine64 wine32:i386' "$BATS_TMPDIR/lutris.log"
}

@test "install_lutris omits wine32:i386 when i386 is not enabled" {
    export DEBIAN_CODENAME=trixie
    dpkg() { echo ""; }                         # no i386
    is_backports_enabled() { echo "true"; }
    _pkg_is_from_backports() { return 1; }
    _run_cmd() {
        printf '%s\n' "$2" >>"$BATS_TMPDIR/lutris.log"
        return 0
    }
    : >"$BATS_TMPDIR/lutris.log"

    run install_lutris

    grep -q 'apt install -y lutris wine64' "$BATS_TMPDIR/lutris.log"
    ! grep -q 'wine32' "$BATS_TMPDIR/lutris.log"
}

# ── install_mangohud: same Multi-Arch alignment ──────────────────────
@test "install_mangohud uses Stable target when 64-bit stack is stable" {
    export DEBIAN_CODENAME=trixie
    dpkg() { echo "i386"; }
    is_backports_enabled() { echo "true"; }
    _pkg_is_from_backports() { return 1; }
    _run_cmd() { printf '%s\n' "$2" >>"$BATS_TMPDIR/mangohud.log"; return 0; }
    : >"$BATS_TMPDIR/mangohud.log"

    run install_mangohud

    grep -q 'apt install -y mangohud mangohud:i386' "$BATS_TMPDIR/mangohud.log"
    ! grep -q -- '-t trixie-backports' "$BATS_TMPDIR/mangohud.log"
}

@test "install_mangohud targets backports when libwayland-client0 is from backports" {
    export DEBIAN_CODENAME=trixie
    dpkg() { echo "i386"; }
    is_backports_enabled() { echo "true"; }
    _pkg_is_from_backports() {
        case "$1" in libwayland-client0:amd64) return 0 ;; *) return 1 ;; esac
    }
    _run_cmd() { printf '%s\n' "$2" >>"$BATS_TMPDIR/mangohud.log"; return 0; }
    : >"$BATS_TMPDIR/mangohud.log"

    run install_mangohud

    grep -q -- '-t trixie-backports' "$BATS_TMPDIR/mangohud.log"
    grep -q 'mangohud:i386' "$BATS_TMPDIR/mangohud.log"
}

@test "install_mangohud does not pass -t when backports repo is disabled" {
    export DEBIAN_CODENAME=trixie
    dpkg() { echo "i386"; }
    is_backports_enabled() { echo "false"; }
    _pkg_is_from_backports() { return 0; }
    _run_cmd() { printf '%s\n' "$2" >>"$BATS_TMPDIR/mangohud.log"; return 0; }
    : >"$BATS_TMPDIR/mangohud.log"

    run install_mangohud

    ! grep -q -- '-t trixie-backports' "$BATS_TMPDIR/mangohud.log"
}

# ── install_lutris: skip fluidsynth/qsynth recommends ────────────────
@test "install_lutris on clean Debian 13 excludes fluidsynth and qsynth" {
    DEBIAN_VERSION=13
    DEBIAN_CODENAME=trixie
    dpkg() { echo "i386"; }
    is_backports_enabled() { echo "false"; }
    _gaming_needs_backports_target() { return 1; }
    is_installed() { return 1; }
    _run_cmd() { printf '%s\n' "$2" >>"$BATS_TMPDIR/lutris.log"; return 0; }
    : >"$BATS_TMPDIR/lutris.log"

    run install_lutris

    grep -q 'fluidsynth-' "$BATS_TMPDIR/lutris.log"
    grep -q 'qsynth-' "$BATS_TMPDIR/lutris.log"
    ! grep -q -- '--no-install-recommends' "$BATS_TMPDIR/lutris.log"
}

@test "install_lutris on Debian 12 excludes qsynth but not fluidsynth" {
    DEBIAN_VERSION=12
    DEBIAN_CODENAME=bookworm
    dpkg() { echo "i386"; }
    is_backports_enabled() { echo "false"; }
    _gaming_needs_backports_target() { return 1; }
    is_installed() { return 1; }
    _run_cmd() { printf '%s\n' "$2" >>"$BATS_TMPDIR/lutris.log"; return 0; }
    : >"$BATS_TMPDIR/lutris.log"

    run install_lutris

    grep -q 'qsynth-' "$BATS_TMPDIR/lutris.log"
    ! grep -q 'fluidsynth-' "$BATS_TMPDIR/lutris.log"
}

@test "install_lutris does not exclude fluidsynth/qsynth when already installed" {
    DEBIAN_VERSION=13
    DEBIAN_CODENAME=trixie
    dpkg() { echo "i386"; }
    is_backports_enabled() { echo "false"; }
    _gaming_needs_backports_target() { return 1; }
    is_installed() { [ "$1" = "fluidsynth" ] || [ "$1" = "qsynth" ]; }
    _run_cmd() { printf '%s\n' "$2" >>"$BATS_TMPDIR/lutris.log"; return 0; }
    : >"$BATS_TMPDIR/lutris.log"

    run install_lutris

    ! grep -q 'fluidsynth-' "$BATS_TMPDIR/lutris.log"
    ! grep -q 'qsynth-' "$BATS_TMPDIR/lutris.log"
}
