#!/usr/bin/env bats
# repos.bats — behavioural coverage for modules/repos.sh and
# modules/repos/migrate.sh.
#
# Every test drives the real functions against a throwaway APT_DIR so the
# host's /etc/apt is never touched. PATH mocks (apt, tar, tee) provide the
# exit codes and side effects the rollback and best-effort contracts depend on.

load test_helper.bash

setup() {
    mock_reset
    load_utils
    # shellcheck source=/dev/null
    source "${TEST_PROJECT_ROOT}/modules/repos/migrate.sh"
    # shellcheck source=/dev/null
    source "${TEST_PROJECT_ROOT}/modules/repos.sh"

    DEBIAN_VERSION=12
    DEBIAN_CODENAME=bookworm

    # Fixture APT tree (mock_reset already created $MOCK_APT_ROOT);
    # production still defaults to /etc/apt.
    APT_DIR="$MOCK_APT_ROOT"
    mkdir -p "$APT_DIR/sources.list.d"
    export APT_DIR

    # Backups must land in the sandbox too.
    MIGRATE_BACKUP_ROOT="$APT_DIR/backups"
    mkdir -p "$MIGRATE_BACKUP_ROOT"

    _sudo_log="$MOCK_SUDO_LOG"
    # Privileged commands under test are routed to their mocks so rc and
    # logs stay observable; anything else is a no-op.
    # shellcheck disable=SC2317
    sudo() {
        printf 'sudo %s\n' "$*" >>"$_sudo_log"
        case "${1:-}" in
            apt) shift 0 ;;
        esac
        case "$*" in
            apt\ * | tar\ * | tee\ *) "$@" ;;
            *) return 0 ;;
        esac
    }
}

teardown() {
    rm -rf "${APT_DIR:-}" 2>/dev/null || true
}

# ── migrate.sh: issue 1 — a failed backup aborts with rc 1 ───
@test "_persistent_backup_repos aborts when tar fails" {
    printf 'deb http://deb.debian.org/debian bookworm main\n' >"$APT_DIR/sources.list"
    MOCK_TAR_RC=1

    run _persistent_backup_repos
    [ "$status" -eq 1 ]
    # tar really was attempted before the abort
    grep -q 'tar czf' "$MOCK_TAR_LOG"
}

# ── migrate.sh: issue 2 — a failed write is reported, not ignored ─
@test "_write_branch_sources returns non-zero when the write fails" {
    MOCK_TEE_RC=1

    run _write_branch_sources testing
    [ "$status" -eq 1 ]
    grep -q 'tee' "$MOCK_TEE_LOG"
    # nothing was left behind at the destination
    [ ! -f "$APT_DIR/sources.list" ]
}

# ── migrate.sh: rollback needs a real archive ────────────────
@test "_restore_backup fails loudly when no backup exists" {
    _MIGRATE_BACKUP=""

    run _restore_backup
    [ "$status" -eq 1 ]
    # no extraction was attempted
    ! grep -q 'tar xzf' "$MOCK_TAR_LOG"
}

@test "_restore_backup extracts an existing archive" {
    _MIGRATE_BACKUP="$APT_DIR/backup.tar.gz"
    printf 'backup\n' >"$_MIGRATE_BACKUP"

    run _restore_backup
    [ "$status" -eq 0 ]
    grep -q 'tar xzf' "$MOCK_TAR_LOG"
}

# ── repos.sh: best-effort cleanup must not abort ─────────────
@test "autoremove/autoclean failures do not abort the upgrade flow" {
    MOCK_APT_OUTPUT="curl/bookworm 1.0 amd64 [upgradable from: 0.9]"
    MOCK_APT_RC_AUTOREMOVE=1
    MOCK_APT_RC_AUTOCLEAN=1
    MOCK_WHIPTAIL_RC=0

    run _repos_offer_upgrade
    [ "$status" -eq 0 ]
    grep -q 'apt autoremove' "$MOCK_APT_LOG"
    grep -q 'apt autoclean' "$MOCK_APT_LOG"
    [[ "$output" == *"System upgraded."* ]]
}

# ── repos.sh: a failed apt update must not report success ────
@test "_repos_enable_components restores the backup when apt update fails" {
    # Classic configuration the function is expected to rewrite.
    printf 'deb http://deb.debian.org/debian bookworm main\n' >"$APT_DIR/sources.list"
    export MOCK_APT_RC_UPDATE=1
    export MOCK_WHIPTAIL_RC=0
    DEBIAN_VERSION=13
    DEBIAN_CODENAME=trixie

    # Overrides live in this test's shell, which is the shell `run`
    # executes in: `_repos_enable_components` picks them up and never
    # reaches the host's real sudo or /etc/apt.
    detect_repo_format() { echo classic; }
    _components_enabled() { return 1; }
    detect_active_components() { echo "main"; }
    detect_backports_status() { return 1; }
    detect_backports_location() { echo "none"; }
    backup_current_repos() { :; }
    restore_previous_repos() { echo "RESTORED"; }
    cleanup_repo_backup() { echo "CLEANED"; }
    _write_classic() { return 0; }
    _write_deb822() { return 0; }
    _confirm() { return 0; }
    _pause() { :; }
    _repos_offer_upgrade() { :; }

    run _repos_enable_components

    [[ "$output" == *"RESTORED"* ]]
    [[ "$output" != *"CLEANED"* ]]
    [[ "$output" == *"apt update failed"* ]]
}

# ── backports gating (EOL on Bookworm) ───────────────────────────────
@test "_repos_setup_backports on Debian 12 without backports writes nothing" {
    DEBIAN_VERSION=12
    DEBIAN_CODENAME=bookworm
    detect_repo_format() { echo "classic"; }
    detect_backports_status() { return 1; }
    detect_backports_location() { echo "none"; }
    _msg() { :; }
    _pause() { :; }
    _confirm() { return 0; }

    run _repos_setup_backports

    [ "$status" -eq 0 ]
    [ ! -f "$APT_DIR/sources.list.d/debian-backports.sources" ]
    [ ! -f "$APT_DIR/sources.list.d/debian-backports.list" ]
}

@test "_repos_setup_backports on Debian 12 with EOL backports removes it, never re-enables" {
    DEBIAN_VERSION=12
    DEBIAN_CODENAME=bookworm
    printf 'deb http://deb.debian.org/debian bookworm-backports main\n' \
        >"$APT_DIR/sources.list.d/debian-backports.list"
    detect_repo_format() { echo "classic"; }
    detect_backports_status() { return 0; }
    detect_backports_location() { echo "standalone-classic"; }
    _msg() { :; }
    _pause() { :; }
    _confirm() { return 0; }   # user confirms removal
    _run_cmd() { return 0; }   # apt update succeeds
    backup_current_repos() { :; }
    cleanup_repo_backup() { :; }
    # _remove_classic_backports itself targets /etc/apt (root-only in tests);
    # stub the filesystem step and assert the flow calls the remover only.
    _remove_classic_backports() {
        rm -f "$APT_DIR/sources.list.d/debian-backports.list"
        return 0
    }
    _remove_deb822_backports() { return 0; }

    run _repos_setup_backports

    [ "$status" -eq 0 ]
    [ ! -f "$APT_DIR/sources.list.d/debian-backports.list" ]
    [ ! -f "$APT_DIR/sources.list.d/debian-backports.sources" ]
}

@test "_repos_setup_backports on Debian 13 still offers to enable backports" {
    DEBIAN_VERSION=13
    DEBIAN_CODENAME=trixie
    detect_repo_format() { echo "classic"; }
    detect_backports_status() { return 1; }
    detect_backports_location() { echo "none"; }
    _msg() { :; }
    _pause() { :; }
    # First confirm = "enable backports"; second = writer confirmation.
    _confirm() { return 0; }
    _run_cmd() { return 0; }
    backup_current_repos() { :; }
    _write_classic_backports() {
        printf 'types: deb\n' >"$APT_DIR/sources.list.d/debian-backports.list"
        return 0
    }

    run _repos_setup_backports

    [ "$status" -eq 0 ]
    [ -f "$APT_DIR/sources.list.d/debian-backports.list" ]
}
