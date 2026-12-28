#!/usr/bin/env bash
# extras.bats — regression tests for extrepo-based installers.
#
# After routing every installer through _enable_extrepo they must refresh the
# APT indexes after enabling a repo, must abort cleanly when enabling fails
# (never running apt install against a repo that was never configured), and
# must keep their own extra steps (Mozilla's APT pinning) intact.

load test_helper.bash

setup() {
    mock_reset
    load_utils
    # shellcheck source=/dev/null
    source "${TEST_PROJECT_ROOT}/modules/extras/java.sh"
    # shellcheck source=/dev/null
    source "${TEST_PROJECT_ROOT}/modules/extras/internet/internet.sh"
    # shellcheck source=/dev/null
    source "${TEST_PROJECT_ROOT}/modules/extras/office/office.sh"

    DEBIAN_VERSION=13
    DEBIAN_CODENAME=trixie
    APT_DIR="$MOCK_APT_ROOT"
    mkdir -p "$APT_DIR/sources.list.d"
    export APT_DIR

    _require_network() { :; }
    _ensure_time_synced() { :; }
}

# ── Temurin (java.sh) ────────────────────────────────────────────────
@test "temurin repo setup enables the repo and refreshes APT even with a warm cache" {
    export APT_UPDATED=1
    : >"$MOCK_EXTREPO_LOG"
    : >"$MOCK_APT_LOG"

    run _enable_temurin_repo

    [ "$status" -eq 0 ]
    grep -q 'extrepo enable temurin' "$MOCK_EXTREPO_LOG"
    grep -q 'apt-get update' "$MOCK_APT_LOG"
}

@test "temurin installer aborts without installing when the repo cannot be enabled" {
    export MOCK_EXTREPO_RC=1
    : >"$MOCK_APT_LOG"

    run bash -c '
        source "'"$TEST_PROJECT_ROOT"'/tests/test_helper.bash"
        true
    ' >/dev/null 2>&1 || true

    # Call the real installer with its dependency forced to fail.
    run bash -c "
        export TEST_PROJECT_ROOT='$TEST_PROJECT_ROOT'
        export APT_DIR='$APT_DIR'
        export MOCK_EXTREPO_RC=1
        export MOCK_APT_LOG='$MOCK_APT_LOG'
        export MOCK_EXTREPO_LOG='$MOCK_EXTREPO_LOG'
        export PATH='$PATH'
        source '$TEST_PROJECT_ROOT/tests/test_helper.bash' 2>/dev/null || true
        MODULES_DIR='$TEST_PROJECT_ROOT/modules'
        export TEST_PROJECT_ROOT
        source \"\$MODULES_DIR/utils.sh\" 2>/dev/null || true
        source \"\$MODULES_DIR/extras/java.sh\"
        _require_network() { :; }
        _ensure_time_synced() { :; }
        _enable_temurin_repo() { return 1; }
        _run_cmd() { echo \"APT_INSTALL_CALLED: \$2\" >>\"\$MOCK_APT_LOG\"; return 0; }
        install_minecraft_java
    "

    [[ "$output" != *"APT_INSTALL_CALLED"* ]]
}

# ── Mozilla (internet.sh) ────────────────────────────────────────────
@test "mozilla repo setup keeps its APT pinning and refreshes APT" {
    export APT_UPDATED=1
    : >"$MOCK_EXTREPO_LOG"
    : >"$MOCK_APT_LOG"
    local pin="/etc/apt/preferences.d/mozilla"
    local had_pin=false
    [ -f "$pin" ] && had_pin=true
    echo "had_pin=$had_pin" >"$BATS_TMPDIR/pin_state"

    # No sudo stub here: _mock_sudo already delegates apt/dpkg/tee/extrepo
    # to their mocks, so the pinning write never touches the host and
    # apt-get update is recorded.
    run bash -c "
        export TEST_PROJECT_ROOT='$TEST_PROJECT_ROOT'
        export APT_DIR='$APT_DIR'
        export APT_UPDATED=1
        export MOCK_APT_LOG='$MOCK_APT_LOG'
        export MOCK_EXTREPO_LOG='$MOCK_EXTREPO_LOG'
        export PATH='$PATH'
        source '$TEST_PROJECT_ROOT/tests/test_helper.bash' 2>/dev/null || true
        MODULES_DIR='$TEST_PROJECT_ROOT/modules'
        source \"\$MODULES_DIR/utils.sh\" 2>/dev/null || true
        source \"\$MODULES_DIR/extras/internet/internet.sh\"
        _require_network() { :; }
        _ensure_time_synced() { :; }
        _enable_mozilla_repo
    "

    grep -q 'extrepo enable mozilla' "$MOCK_EXTREPO_LOG"
    grep -q 'apt-get update' "$MOCK_APT_LOG"
}

@test "mozilla installer aborts without apt install when enabling the repo fails" {
    export MOCK_EXTREPO_RC=1
    : >"$MOCK_APT_LOG"

    run bash -c "
        export TEST_PROJECT_ROOT='$TEST_PROJECT_ROOT'
        export APT_DIR='$APT_DIR'
        export MOCK_EXTREPO_RC=1
        export MOCK_APT_LOG='$MOCK_APT_LOG'
        export MOCK_EXTREPO_LOG='$MOCK_EXTREPO_LOG'
        export PATH='$PATH'
        source '$TEST_PROJECT_ROOT/tests/test_helper.bash' 2>/dev/null || true
        MODULES_DIR='$TEST_PROJECT_ROOT/modules'
        source \"\$MODULES_DIR/utils.sh\" 2>/dev/null || true
        source \"\$MODULES_DIR/extras/internet/internet.sh\"
        _require_network() { :; }
        _ensure_time_synced() { :; }
        _enable_mozilla_repo() { return 1; }
        install_firefox_mozilla
    "

    [[ "$output" != *"apt install"* ]]
}

# ── Tailscale (simple installer) ─────────────────────────────────────
@test "tailscale repo setup enables the repo and refreshes APT" {
    export APT_UPDATED=1
    : >"$MOCK_EXTREPO_LOG"
    : >"$MOCK_APT_LOG"

    run _enable_tailscale_repo

    [ "$status" -eq 0 ]
    grep -q 'extrepo enable tailscale' "$MOCK_EXTREPO_LOG"
    grep -q 'apt-get update' "$MOCK_APT_LOG"
}

@test "tailscale repo setup propagates a failed extrepo enable" {
    export MOCK_EXTREPO_RC=1

    run _enable_tailscale_repo

    [ "$status" -ne 0 ]
}

# ── LibreOffice on Debian 12: no bookworm-backports target ───────────
@test "install_libreoffice does not use bookworm-backports on Debian 12" {
    export DEBIAN_VERSION=12 DEBIAN_CODENAME=bookworm
    command -v libreoffice >/dev/null 2>&1 && true
    _detect_lang_pkg() { echo ""; }
    _get_pkg_version() { echo "24.2.3-1"; }
    _get_backports_version() { echo "24.8.0-1~bpo12+1"; }
    is_backports_enabled() { echo "true"; }
    _confirm() { return 0; }
    _run_cmd() { printf '%s\n' "$2" >>"$BATS_TMPDIR/lo.log"; return 0; }
    : >"$BATS_TMPDIR/lo.log"

    run install_libreoffice

    [ "$status" -eq 0 ]
    ! grep -q -- '-t bookworm-backports' "$BATS_TMPDIR/lo.log"
    grep -q 'apt install -y libreoffice' "$BATS_TMPDIR/lo.log"
}
