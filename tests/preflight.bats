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

# ── NTP polling loop ────────────────────────────────────────────────
@test "polling converges after two misses and does not use HTTP fallback" {
    export MOCK_TIMEZONE_OUTPUT="Europe/Madrid"
    export TIME_SYNC_POLL_INTERVAL=0
    export TIME_SYNC_TIMEOUT=5
    export MOCK_DPKG_INSTALLED="systemd-timesyncd"

    # timedatectl: first two calls say no, third says yes
    local ntp_file
    ntp_file="$(mktemp)"
    export ntp_file
    timedatectl() {
        case "$1 $2" in
            "show -p") printf '%s\n' "$MOCK_TIMEZONE_OUTPUT" ;;
            "show --property="*)
                local n
                n=$(wc -l <"$ntp_file")
                if [ "$n" -lt 2 ]; then
                    echo x >>"$ntp_file"
                    echo "no"
                else
                    echo "yes"
                fi
                ;;
        esac
    }
    _sync_time_from_http() { echo "HTTP_FALLBACK_CALLED"; return 0; }
    sudo() { "$@"; }

    run _ensure_time_synced

    rm -f "$ntp_file"
    [ "$status" -eq 0 ]
    [[ "$output" != *"HTTP_FALLBACK_CALLED"* ]]
    [[ "$output" == *"Time synchronized"* ]]
}

# ── HTTP Date fallback ──────────────────────────────────────────────
@test "_sync_time_from_http adjusts the clock when skew is large" {
    local set_log
    set_log="$(mktemp)"
    export set_log
    curl() { printf 'HTTP/1.1 200 OK\r\nDate: Mon, 16 Jun 2025 12:00:00 GMT\r\n\r\n'; }
    # Local clock deliberately far from the remote epoch 1750000000.
    date() {
        case "$*" in
            *"-u +%s"*) echo "1000000000" ;;
            *"-u -d"*) echo "1750000000" ;;
            *"-s"*) echo "$*" >>"$set_log"; return 0 ;;
            *) env PATH=/usr/bin:/bin date "$@" ;;
        esac
    }
    # The real call redirects sudo's output to /dev/null; assert on the log.
    sudo() { "$@"; }

    run _sync_time_from_http

    [ "$status" -eq 0 ]
    [[ "$output" == *"clock adjusted"* ]]
    grep -q -- '-u -s @1750000000' "$set_log"
    rm -f "$set_log"
}

@test "_sync_time_from_http does not touch the clock when skew is small" {
    local set_log
    set_log="$(mktemp)"
    export set_log
    curl() { printf 'HTTP/1.1 200 OK\r\nDate: Mon, 16 Jun 2025 12:00:00 GMT\r\n\r\n'; }
    date() {
        case "$*" in
            *"-u +%s"*) echo "1750000030" ;;
            *"-u -d"*) echo "1750000000" ;;
            *"-s"*) echo "$*" >>"$set_log"; return 0 ;;
            *) env PATH=/usr/bin:/bin date "$@" ;;
        esac
    }
    sudo() { "$@"; }

    run _sync_time_from_http

    [ "$status" -eq 0 ]
    [[ "$output" == *"already aligned"* ]]
    [ ! -s "$set_log" ]
    rm -f "$set_log"
}

@test "_sync_time_from_http fails cleanly without a Date header" {
    curl() { printf 'HTTP/1.1 200 OK\r\nServer: nginx\r\n\r\n'; }

    run _sync_time_from_http

    [ "$status" -ne 0 ]
}

@test "_sync_time_from_http rejects a date before 1700000000" {
    local set_log
    set_log="$(mktemp)"
    export set_log
    curl() { printf 'HTTP/1.1 200 OK\r\nDate: Thu, 01 Jan 1970 00:00:05 GMT\r\n\r\n'; }
    date() {
        case "$*" in
            *"-u -d"*) echo "5" ;;
            *"-s"*) echo "$*" >>"$set_log"; return 0 ;;
            *) env PATH=/usr/bin:/bin date "$@" ;;
        esac
    }

    run _sync_time_from_http

    [ "$status" -ne 0 ]
    [ ! -s "$set_log" ]
    rm -f "$set_log"
}

@test "HTTP sync runs before apt install systemd-timesyncd (chicken-and-egg)" {
    export MOCK_TIMEZONE_OUTPUT="Europe/Madrid"
    export MOCK_NTP_SYNC_OUTPUT="no"
    export MOCK_DPKG_INSTALLED=""   # no time daemon at all
    : >"$MOCK_APT_LOG"

    # Record the order of operations: HTTP sync first, apt install after.
    local order_log
    order_log="$(mktemp)"
    export order_log
    _sync_time_from_http() { echo "HTTP_SYNC" >>"$order_log"; return 0; }
    apt() { echo "APT: $*" >>"$order_log"; return 0; }
    # sudo strips VAR=value prefixes, as the real one does, so the apt
    # function (not a "DEBIAN_FRONTEND=..." command) is invoked.
    sudo() {
        local a
        for a in "$@"; do
            case "$a" in
                -*) continue ;;
                *=*) continue ;;
                *) break ;;
            esac
        done
        "$a" "$@" 2>/dev/null || "$@"
    }

    run _ensure_time_synced

    grep -n 'HTTP_SYNC' "$order_log" | head -1
    local http_line apt_line
    http_line=$(grep -n 'HTTP_SYNC' "$order_log" | head -1 | cut -d: -f1)
    apt_line=$(grep -n 'APT: .*install.*systemd-timesyncd' "$order_log" | head -1 | cut -d: -f1)
    [ -n "$http_line" ] && [ -n "$apt_line" ] && [ "$http_line" -lt "$apt_line" ]
}
