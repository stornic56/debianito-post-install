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
