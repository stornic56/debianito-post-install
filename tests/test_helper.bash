#!/usr/bin/env bash
# test_helper.bash — Setup and offline system mocks for the
# debianito BATS test suite.
#
# Layout
# ------
#   load_utils()      Safe loading of the modules under test.
#   _mock_*()         Mock implementations (one per command).
#   _install_mocks()  Serializes the _mock_* functions into
#                     standalone executables under $MOCK_BIN_DIR.
#   mock_reset()      Per-test fixture reset + PATH setup.
#
# Why PATH-based mock scripts instead of plain shell functions?
# ------------------------------------------------------------
# _init_lspci_cache() runs `timeout 2 lspci -nn` and
# detect_network() runs `timeout 2 ip -o link show`,
# `timeout 2 ip -4 -o addr show <iface>` and
# `timeout 2 iwgetid -r <iface>`.  timeout(1) execs its
# target as a CHILD PROCESS, and a child process cannot see
# the shell functions of its parent.  The _mock_* functions
# are therefore written to disk as real executables
# (self-contained: shebang + `declare -f` output + dispatch
# line) and $MOCK_BIN_DIR is prepended to PATH, so both
# direct calls and timeout-wrapped calls hit the mocks.
#
# Everything here is 100% offline: no network, no apt
# update, and no real package is installed or removed.
#
# shellcheck disable=SC2148

# ── Locations ──────────────────────────────────────────────────
[ -n "${BATS_TEST_DIRNAME:-}" ] || {
    echo "test_helper.bash must be loaded from a BATS test file" >&2
    return 1 2>/dev/null || exit 1
}

TEST_PROJECT_ROOT="$(cd "${BATS_TEST_DIRNAME}/.." && pwd)"
export TEST_PROJECT_ROOT

# Holds the generated mock executables (created once per
# load; the OS cleans /tmp, so no per-test cleanup needed).
MOCK_BIN_DIR="$(mktemp -d "${TMPDIR:-/tmp}/debianito-mocks.XXXXXX")"
export MOCK_BIN_DIR

# ── Safe module loading ────────────────────────────────────────
# Contract (verified against the current sources):
#   * modules/utils.sh and modules/repos/repo_detect.sh
#     contain ONLY function definitions and variable
#     assignments — no top-level command execution — so
#     sourcing them is side-effect free.
#   * debianito.sh itself must NEVER be sourced from tests:
#     it executes the module chain and the menu at top
#     level.
load_utils() {
    local f
    for f in modules/utils.sh modules/repos/repo_detect.sh; do
        if [ ! -f "${TEST_PROJECT_ROOT}/${f}" ]; then
            echo "load_utils: missing ${TEST_PROJECT_ROOT}/${f}" >&2
            return 1
        fi
    done

    # shellcheck source=modules/utils.sh
    source "${TEST_PROJECT_ROOT}/modules/utils.sh"
    # shellcheck source=modules/repos/repo_detect.sh
    source "${TEST_PROJECT_ROOT}/modules/repos/repo_detect.sh"

    # Note: sourcing from inside a function makes the
    # top-level `declare -a ETH_NAMES=()` & co. of utils.sh
    # function-local; they vanish when load_utils() returns.
    # That is harmless — the functions under test assign
    # those arrays as globals at call time (e.g. the BH-013
    # reset at the top of detect_network()), so their
    # behaviour is unchanged.
    :
}

# ── Globals that debianito.sh normally defines ───────────────
# The modules consume them at call time only.  Colour codes
# are kept EMPTY on purpose so output assertions stay clean.
export RED="" GREEN="" YELLOW="" CYAN="" NC=""
export DEBIAN_CODENAME="bookworm"
export DEBIAN_VERSION="12"
export MODULES_DIR="${TEST_PROJECT_ROOT}/modules"

# ════════════════════════════════════════════════════════════
# Mock implementations
#
# Each mock reads its canned data from MOCK_* environment
# variables, so a test injects predictable output with a
# plain assignment (the vars are exported by mock_reset, and
# assigning to an exported var keeps the export attribute):
#
#   MOCK_DPKG_INSTALLED             space-separated "installed" packages
#   MOCK_DPKG_VERSION               version reported for installed pkgs
#   MOCK_APT_CACHE_POLICY_OUTPUT    `apt-cache policy <pkg>` output
#   MOCK_APT_CACHE_MADISON_OUTPUT   `apt-cache madison <pkg>` output
#   MOCK_APT_CACHE_SEARCH_OUTPUT    `apt-cache search <re>` output
#   MOCK_LSPCI_OUTPUT               `lspci -nn` output
#   MOCK_LSUSB_OUTPUT               `lsusb` output
#   MOCK_IP_LINK_OUTPUT             `ip -o link show` output
#   MOCK_IP_ADDR_OUTPUT             "iface cidr" lines for
#                                     `ip -4 -o addr show <iface>`
#   MOCK_SSID_OUTPUT                `iwgetid -r <iface>` output
#   MOCK_TIMEZONE_OUTPUT            `timedatectl show -p Timezone --value`
#   MOCK_NTP_SYNC_OUTPUT            `timedatectl show --property=NTPSynchronized --value`
#   MOCK_SYSTEMCTL_ENABLED          space-separated units that report "enabled"
#   MOCK_WHIPTAIL_OUTPUT / _RC      whiptail stdout / exit code
#   MOCK_SUDO_DRY_RUN               1 = log-only sudo (see _mock_sudo)
#   MOCK_SUDO_LOG                   log file for dry-run sudo
#   MOCK_APT_ROOT                   per-test fixture mirror of /etc/apt,
#                                     exported to the code under test as
#                                     APT_DIR (see the APT_DIR
#                                     indirection in utils.sh and
#                                     repos/repo_detect.sh)
# ════════════════════════════════════════════════════════════

# ── dpkg(1) ───────────────────────────────────────────────────
# `dpkg -l <pkg>` prints an "ii" status line and exits 0
# when <pkg> is listed in $MOCK_DPKG_INSTALLED; prints
# nothing and exits 1 otherwise (real dpkg -l reports
# "no packages found" with status 1).  is_installed()
# greps for a leading "ii", so the line prefix is what
# matters — both are implemented faithfully anyway.
_mock_dpkg() {
    # Queries used by the gaming/architecture paths.
    case "${1:-}" in
        --print-foreign-architectures)
            printf '%s\n' ${MOCK_DPKG_FOREIGN_ARCHS:-}
            return 0
            ;;
        --add-architecture)
            printf 'dpkg %s\n' "$*" >>"${MOCK_DPKG_LOG:-/dev/null}"
            return 0
            ;;
    esac

    local pkg="${@: -1}"    # last argument
    local installed
    for installed in ${MOCK_DPKG_INSTALLED:-}; do
        if [ "$installed" = "$pkg" ]; then
            printf 'ii  %s  %s  all  mock package\n' \
                "$pkg" "${MOCK_DPKG_VERSION:-1.0.0-mock}"
            return 0
        fi
    done
    return 1
}

# ── apt-cache(8) ──────────────────────────────────────────────
# Canned output per subcommand.  The policy fixture needs at
# least 3 lines: _get_pkg_version() parses field 2 of line
# 3 (the "Candidate:" line in real output).
_mock_apt_cache() {
    local sub="${1:-}"
    [ $# -gt 0 ] && shift
    case "$sub" in
        policy)
            [ -n "${MOCK_APT_CACHE_POLICY_OUTPUT:-}" ] &&
                printf '%s\n' "${MOCK_APT_CACHE_POLICY_OUTPUT}"
            ;;
        madison)
            [ -n "${MOCK_APT_CACHE_MADISON_OUTPUT:-}" ] &&
                printf '%s\n' "${MOCK_APT_CACHE_MADISON_OUTPUT}"
            ;;
        search)
            [ -n "${MOCK_APT_CACHE_SEARCH_OUTPUT:-}" ] &&
                printf '%s\n' "${MOCK_APT_CACHE_SEARCH_OUTPUT}"
            ;;
    esac
    return 0
}

# ── lspci(8) ──────────────────────────────────────────────────
# Prints $MOCK_LSPCI_OUTPUT verbatim; arguments (-nn) are
# ignored.  Served through the PATH wrapper because
# _init_lspci_cache() captures `timeout 2 lspci -nn`.
_mock_lspci() {
    printf '%s' "${MOCK_LSPCI_OUTPUT:-}"
    return 0
}

# ── lsusb(8) ──────────────────────────────────────────────────
# Prints $MOCK_LSUSB_OUTPUT verbatim.  detect_network()
# uses it as the USB-WiFi fallback (layer 4) when no PCI
# wireless device exists.
_mock_lsusb() {
    printf '%s' "${MOCK_LSUSB_OUTPUT:-}"
    return 0
}

# ── ip(8) ─────────────────────────────────────────────────────
# Just enough for detect_network():
#   ip -o link show              → one line per interface
#                                    ($MOCK_IP_LINK_OUTPUT)
#   ip -4 -o addr show <iface>  → a full "ip -o" line whose
#                                    4th whitespace field is
#                                    the IPv4 CIDR of <iface>,
#                                    looked up from the
#                                    "iface cidr" lines of
#                                    $MOCK_IP_ADDR_OUTPUT
_mock_ip() {
    case "$1 $2" in
        "-o link")
            # Real `ip` terminates its output with a newline;
            # `while read` loops (detect_network) drop the last
            # line of an unterminated stream, so the mock must
            # terminate it too.
            if [ -n "${MOCK_IP_LINK_OUTPUT:-}" ]; then
                printf '%s\n' "${MOCK_IP_LINK_OUTPUT:-}"
            fi
            ;;
        "-4 -o")
            local iface="${5:-}" name cidr
            [ -z "$iface" ] && return 0
            while IFS=' ' read -r name cidr; do
                if [ "$name" = "$iface" ]; then
                    printf '2: %s inet %s brd 192.168.1.255 scope global dynamic %s\n' \
                        "$iface" "$cidr" "$iface"
                    return 0
                fi
            done <<EOF
${MOCK_IP_ADDR_OUTPUT:-}
EOF
            ;;
    esac
    return 0
}

# ── iwgetid(1) ────────────────────────────────────────────────
# Prints $MOCK_SSID_OUTPUT.  detect_network() calls it only
# for interfaces whose link state is UP.
_mock_iwgetid() {
    printf '%s' "${MOCK_SSID_OUTPUT:-}"
    return 0
}

# ── timedatectl(1) ────────────────────────────────────────────
# Just enough for _ensure_time_synced():
#   show -p Timezone --value              → $MOCK_TIMEZONE_OUTPUT
#   show --property=NTPSynchronized --value → $MOCK_NTP_SYNC_OUTPUT
_mock_timedatectl() {
    case "$1 $2" in
        "show -p")
            printf '%s\n' "${MOCK_TIMEZONE_OUTPUT:-UTC}"
            ;;
        "show --property="*)
            printf '%s\n' "${MOCK_NTP_SYNC_OUTPUT:-no}"
            ;;
    esac
    return 0
}

# ── sudo(8) ───────────────────────────────────────────────────
# Spec behaviour: execute the command it receives, without
# asking for a password.  sudo's own flags (-v, -n, -H, …)
# are stripped; the rest runs through env(1) so that
# `sudo VAR=val cmd` prefixes work too.
#
# ⚠ WARNING: for commands NOT listed in PACKAGE_TOOLS the command
# executes FOR REAL.  Only exercise those code paths with benign
# commands (file copies, echo, true, …) that operate on fixture
# directories.  Set MOCK_SUDO_DRY_RUN=1 to switch to logging-only
# mode for everything.
#
# Package-management tools are ALWAYS delegated to their own mock, so
# `sudo apt-get update` or `sudo dpkg --add-architecture i386` can never
# reach the host's apt/dpkg (which would try to lock /var/lib/apt/lists
# and pollute the machine).  File utilities (sed, cp, rm, mv, tee on
# fixtures) keep running for real, because their effects are what the
# fixture-based tests assert on.
_mock_sudo() {
    # Split off sudo's own flags and any VAR=value prefixes.
    local -a env_assign=()
    while [ $# -gt 0 ]; do
        case "$1" in
            -*) shift ;;
            *=*) env_assign+=("$1"); shift ;;
            *)  break ;;
        esac
    done
    [ $# -eq 0 ] && return 0    # e.g. `sudo -v`

    local tool="$1"
    case "$tool" in
        apt | apt-get | dpkg | dpkg-query | dpkg-deb | tar | tee | extrepo | \
        timedatectl | systemctl | date | dpkg-reconfigure)
            printf 'sudo %s\n' "$*" >>"${MOCK_SUDO_LOG:-/tmp/debianito-sudo-mock.log}"
            if [ ${#env_assign[@]} -gt 0 ]; then
                env "${env_assign[@]}" "$@"
            else
                "$@"
            fi
            return $?
            ;;
    esac

    if [ "${MOCK_SUDO_DRY_RUN:-0}" = "1" ]; then
        printf '%s\n' "$*" >>"${MOCK_SUDO_LOG:-/tmp/debianito-sudo-mock.log}"
        return 0
    fi

    if [ ${#env_assign[@]} -gt 0 ]; then
        env "${env_assign[@]}" "$@"
    else
        env "$@"
    fi
}

# ── date(1) ──────────────────────────────────────────────────
# Never touches the real system clock for the dangerous forms.
#
#   date -u -d "<http date>" +%s  → deterministic epoch (MOCK_DATE_EPOCH)
#   date -u -s "@<epoch>"         → recorded, rc from MOCK_DATE_RC, NOT run
#   date +%Y%m%d-%H%M%S etc.      → passthrough to the real date (used for
#                                   backup stamps and profiling; harmless)
_mock_date() {
    printf 'date %s\n' "$*" >>"${MOCK_DATE_LOG:-/tmp/debianito-date-mock.log}"

    # Any attempt to SET the clock is intercepted.
    local a
    for a in "$@"; do
        if [ "$a" = "-s" ] || [ "$a" = "--set" ]; then
            return "${MOCK_DATE_RC:-0}"
        fi
    done

    # `date -u -d "<http date>" +%s` → deterministic epoch
    if [ "${1:-}" = "-u" ] && [ "${2:-}" = "-d" ]; then
        printf '%s\n' "${MOCK_DATE_EPOCH:-1750000000}"
        return 0
    fi

    # Everything else (format-only uses) is the real date. Resolve it
    # outside MOCK_BIN_DIR: `command date` would find this same mock
    # again on PATH and recurse.
    env PATH=/usr/bin:/bin date "$@"
}

# ── dpkg-reconfigure(8) ──────────────────────────────────────
# Never opens an interactive debconf dialog.
_mock_dpkg_reconfigure() {
    printf 'dpkg-reconfigure %s\n' "$*" >>"${MOCK_SUDO_LOG:-/tmp/debianito-sudo-mock.log}"
    return 0
}

# ── systemctl(8) ──────────────────────────────────────────────
# Just enough for _existing_display_manager(): only the
# `is-enabled <unit>` verb is exercised. Units listed in
# $MOCK_SYSTEMCTL_ENABLED report "enabled" (exit 0); every
# other unit reports "disabled" (exit 1), matching systemd.
_mock_systemctl() {
    case "${1:-}" in
        is-enabled)
            local unit="${2:-}" cand
            for cand in ${MOCK_SYSTEMCTL_ENABLED:-}; do
                if [ "$cand" = "$unit" ]; then
                    printf 'enabled\n'
                    return 0
                fi
            done
            printf 'disabled\n'
            return 1
            ;;
    esac
    return 0
}

# ── whiptail(1) ───────────────────────────────────────────────
# Prints $MOCK_WHIPTAIL_OUTPUT on stdout and exits with
# $MOCK_WHIPTAIL_RC (default 0 = "Yes" for confirm
# dialogs).  Not used by the current tests; future-proofs
# the _confirm / _menu / _checklist helpers.
_mock_whiptail() {
    printf '%s' "${MOCK_WHIPTAIL_OUTPUT:-}"
    return "${MOCK_WHIPTAIL_RC:-0}"
}

# ── apt(8) / apt-get(8) ──────────────────────────────────────
# Records every invocation in $MOCK_APT_LOG and exits with
# $MOCK_APT_RC.  The verb is not interpreted: callers that need
# per-verb behaviour set MOCK_APT_RC before the call.
_mock_apt() {
    printf 'apt %s\n' "$*" >>"${MOCK_APT_LOG:-/tmp/debianito-apt-mock.log}"
    [ -n "${MOCK_APT_OUTPUT:-}" ] && printf '%s' "$MOCK_APT_OUTPUT"
    # Per-verb override: MOCK_APT_RC_UPDATE=1 fails only `apt update`.
    local verb="${1:-}" var rc
    var="MOCK_APT_RC_${verb^^}"
    var="${var//-/_}"
    rc="${!var:-${MOCK_APT_RC:-0}}"
    return "$rc"
}

# apt-get(8) behaves exactly like apt(8). The body is duplicated on
# purpose: each mock is serialized into a standalone executable, so one
# mock cannot call another (the callee would not exist in that script).
_mock_apt_get() {
    printf 'apt-get %s\n' "$*" >>"${MOCK_APT_LOG:-/tmp/debianito-apt-mock.log}"
    [ -n "${MOCK_APT_OUTPUT:-}" ] && printf '%s' "$MOCK_APT_OUTPUT"
    local verb="${1:-}" var rc
    var="MOCK_APT_RC_${verb^^}"
    var="${var//-/_}"
    rc="${!var:-${MOCK_APT_RC:-0}}"
    return "$rc"
}

# ── extrepo(1) ───────────────────────────────────────────────
# Records every invocation in $MOCK_EXTREPO_LOG and exits with
# $MOCK_EXTREPO_RC.  Used so tests never touch the real extrepo or the
# apt sources tree of the host.
_mock_extrepo() {
    printf 'extrepo %s\n' "$*" >>"${MOCK_EXTREPO_LOG:-/tmp/debianito-extrepo-mock.log}"
    return "${MOCK_EXTREPO_RC:-0}"
}

# ── tar(1) ───────────────────────────────────────────────────
# Records every invocation in $MOCK_TAR_LOG and exits with
# $MOCK_TAR_RC.  Used to force backup/restore failures without
# touching the filesystem.
_mock_tar() {
    printf 'tar %s\n' "$*" >>"${MOCK_TAR_LOG:-/tmp/debianito-tar-mock.log}"
    local rc="${MOCK_TAR_RC:-0}"
    # Simulate archive creation/extraction so callers that check for the
    # file (backup → restore) see it appear. Writes only inside the temp
    # dir chosen by the test via MIGRATE_BACKUP_ROOT.
    if [ "$rc" -eq 0 ]; then
        case "${1:-}" in
            czf) touch "${3:-}" 2>/dev/null || true ;;
            xzf) touch "${2:-}" 2>/dev/null || true ;;
        esac
    fi
    return "$rc"
}

# ── tee(1) ───────────────────────────────────────────────────
# Keeps repo writes out of /etc/apt: records the call and exits
# with $MOCK_TEE_RC.  Default 0 means the file "was written".
_mock_tee() {
    printf 'tee %s\n' "$*" >>"${MOCK_TEE_LOG:-/tmp/debianito-tee-mock.log}"
    cat >/dev/null 2>&1 || true
    return "${MOCK_TEE_RC:-0}"
}

# ── Mock installation ─────────────────────────────────────────
# Serializes every _mock_* function into a standalone
# executable under $MOCK_BIN_DIR (shebang + `declare -f`
# output + dispatch line).  See the header comment for why
# PATH scripts are required.
_install_mocks() {
    local name func
    for name in dpkg apt apt-get apt-cache lspci lsusb ip iwgetid timedatectl sudo whiptail systemctl tar tee extrepo date dpkg-reconfigure; do
        func="_mock_${name//-/_}"    # apt-cache → _mock_apt_cache
        if ! declare -f "$func" >/dev/null; then
            echo "test_helper.bash: mock function ${func} is not defined" >&2
            return 1
        fi
        {
            printf '#!/usr/bin/env bash\n'
            declare -f "$func"
            printf '%s "$@"\n' "$func"
        } >"${MOCK_BIN_DIR}/${name}"
        chmod +x "${MOCK_BIN_DIR}/${name}"
    done
}

# ── Per-test reset ────────────────────────────────────────────
# Restores every fixture to a predictable empty state and
# puts the mock bin dir first on PATH.  Call from setup() in
# each .bats file: BATS runs every test in a fresh subshell,
# so PATH changes never leak between tests.
mock_reset() {
    # dpkg(1)
    export MOCK_DPKG_INSTALLED=""
    export MOCK_DPKG_VERSION="1.0.0-mock"

    # apt(8) / tar(1)
    export MOCK_APT_RC="0"
    export MOCK_DPKG_FOREIGN_ARCHS=""
    MOCK_DPKG_LOG="$(mktemp)"
    export MOCK_DPKG_LOG
    # The session-wide apt-update cache must start clean in every test.
    export APT_UPDATED=0
    export MOCK_APT_OUTPUT=""
    export MOCK_APT_LOG="$(mktemp)"
    unset MOCK_APT_RC_UPDATE MOCK_APT_RC_UPGRADE MOCK_APT_RC_INSTALL \
        MOCK_APT_RC_AUTOREMOVE MOCK_APT_RC_AUTOCLEAN 2>/dev/null || true
    export MOCK_TAR_RC="0"
    export MOCK_TAR_LOG="$(mktemp)"
    export MOCK_TEE_RC="0"
    export MOCK_TEE_LOG="$(mktemp)"
    export MOCK_EXTREPO_RC="0"
    MOCK_EXTREPO_LOG="$(mktemp)"
    export MOCK_EXTREPO_LOG

    # apt-cache(8)
    export MOCK_APT_CACHE_POLICY_OUTPUT=""
    export MOCK_APT_CACHE_MADISON_OUTPUT=""
    export MOCK_APT_CACHE_SEARCH_OUTPUT=""

    # hardware
    export MOCK_LSPCI_OUTPUT=""
    export MOCK_LSUSB_OUTPUT=""
    export MOCK_IP_LINK_OUTPUT=""
    export MOCK_IP_ADDR_OUTPUT=""
    export MOCK_SSID_OUTPUT=""

    # systemd
    export MOCK_TIMEZONE_OUTPUT="UTC"
    export MOCK_NTP_SYNC_OUTPUT="no"
    export MOCK_SYSTEMCTL_ENABLED=""
    export MOCK_DATE_RC="0"
    export MOCK_DATE_EPOCH="1750000000"
    MOCK_DATE_LOG="$(mktemp)"
    export MOCK_DATE_LOG

    # dialogs
    export MOCK_WHIPTAIL_OUTPUT=""
    export MOCK_WHIPTAIL_RC="0"

    # CLI flags (debianito.sh parser) — reset so unattended
    # mode never leaks between tests.
    export AUTO_YES=0
    export ALLOW_DESTRUCTIVE=0

    # sudo(8)
    export MOCK_SUDO_DRY_RUN="0"
    export MOCK_SUDO_LOG="$(mktemp)"

    # /etc/apt(5) fixture mirror.  The modules under test read
    # ${APT_DIR:-/etc/apt} (APT_DIR indirection added for
    # testability), so tests build fixture trees inside
    # $MOCK_APT_ROOT instead of touching the real /etc/apt.
    # Fresh per test: fixtures never leak between tests.
    export MOCK_APT_ROOT="$(mktemp -d)"
    export APT_DIR="${MOCK_APT_ROOT}"

    export PATH="${MOCK_BIN_DIR}:${PATH}"
}

# Generate the mock executables once, when this helper is
# loaded.
_install_mocks
