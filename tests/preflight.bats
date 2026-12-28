#!/usr/bin/env bash
# preflight.bats — regression tests for _ensure_time_synced().
#
# Every external command that could touch the host (timedatectl, systemctl,
# apt, date, dpkg-reconfigure) is mocked through PATH and delegated by
# _mock_sudo, so no test ever changes the real system clock or installs a
# package. SYSTEMD_RUN_DIR is pointed at a fixture directory.

load test_helper.bash

setup() {
    mock_reset
    load_utils
    # shellcheck source=/dev/null
    source "${TEST_PROJECT_ROOT}/modules/utils/preflight.sh"

    # Pretend systemd is active by default; individual tests override it.
    SYSTEMD_RUN_DIR="$(mktemp -d)"
    export SYSTEMD_RUN_DIR

    # Reset the session fast-path flag between tests.
    TIME_SYNCED=0
    export TIME_SYNCED
    export TIME_SYNC_TIMEOUT=1
    export TIME_SYNC_POLL_INTERVAL=0
}

teardown() {
    rm -rf "${SYSTEMD_RUN_DIR:-}" 2>/dev/null || true
}

# ── 1. systemd guard ────────────────────────────────────────────────
@test "no systemd (SYSTEMD_RUN_DIR missing) skips sync cleanly" {
    SYSTEMD_RUN_DIR="$BATS_TMPDIR/does-not-exist"
    : >"$MOCK_APT_LOG"

    run _ensure_time_synced

    [ "$status" -eq 0 ]
    [[ "$output" == *"Systemd not active"* ]]
    [ ! -s "$MOCK_APT_LOG" ]
}

# ── 2. already synchronized: fast path ──────────────────────────────
@test "already synchronized marks TIME_SYNCED and does not install or restart" {
    export MOCK_TIMEZONE_OUTPUT="Europe/Madrid"
    export MOCK_NTP_SYNC_OUTPUT="yes"
    : >"$MOCK_APT_LOG"

    # Called directly (not via `run`): the subshell would discard the
    # TIME_SYNCED flag this test exists to verify.
    _ensure_time_synced

    [ "$TIME_SYNCED" -eq 1 ]
    [ ! -s "$MOCK_APT_LOG" ]
}

@test "a second call without --force exits immediately without timedatectl" {
    export MOCK_TIMEZONE_OUTPUT="Europe/Madrid"
    export MOCK_NTP_SYNC_OUTPUT="yes"
    TIME_SYNCED=1

    # If timedatectl were called it would print this marker via the mock;
    # instead we assert on the absence of its exact output format.
    run _ensure_time_synced

    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "--force re-runs the check even when TIME_SYNCED=1" {
    export MOCK_TIMEZONE_OUTPUT="Europe/Madrid"
    export MOCK_NTP_SYNC_OUTPUT="yes"
    TIME_SYNCED=1

    run _ensure_time_synced --force

    [ "$status" -eq 0 ]
    [[ "$output" == *"Time synchronized"* ]]
}

# ── 3. another NTP daemon is already installed ──────────────────────
@test "chrony installed prevents installing systemd-timesyncd" {
    export MOCK_TIMEZONE_OUTPUT="Europe/Madrid"
    export MOCK_NTP_SYNC_OUTPUT="no"
    export MOCK_DPKG_INSTALLED="chrony"
    : >"$MOCK_APT_LOG"

    run _ensure_time_synced

    [ "$status" -eq 0 ]
    ! grep -q 'apt install -y systemd-timesyncd' "$MOCK_APT_LOG"
}

# ── 4. timezone suggestion without TTY/DISPLAY ──────────────────────
@test "Etc/UTC timezone warns about dpkg-reconfigure without blocking" {
    export MOCK_TIMEZONE_OUTPUT="Etc/UTC"
    export MOCK_NTP_SYNC_OUTPUT="yes"
    unset DISPLAY SSH_TTY

    run _ensure_time_synced

    [ "$status" -eq 0 ]
    [[ "$output" == *"dpkg-reconfigure tzdata"* ]]
}
