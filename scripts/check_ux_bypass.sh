#!/usr/bin/env bash
# check_ux_bypass.sh — ratchet lint for raw UX bypasses.
#
# The UX layer lives in modules/utils/ (ui.sh owns _run_cmd/_confirm/_msg).
# Every module is expected to route state-changing apt/systemctl calls and
# every whiptail dialog through it, so failures get reported and exit codes
# are honoured.
#
# This check does not demand perfection: it freezes the current number of
# bypasses as a ceiling. The count may go DOWN freely; going UP fails the
# build, forcing new code to use the UX layer. Lower BASELINE when a module
# is migrated (never raise it).
#
# WHAT COUNTS (state-changing calls only):
#   apt / apt-get + install remove purge autoremove update upgrade
#                   dist-upgrade full-upgrade autoclean clean --fix-broken
#                   (with or without sudo, or behind env assignments such as
#                    DEBIAN_FRONTEND=noninteractive)
#   systemctl     + enable disable start stop restart reload mask unmask
#                   daemon-reload (with or without sudo)
#   whiptail      any direct invocation
#
# WHAT DOES NOT COUNT:
#   read-only probes: apt-cache, apt list, apt-cache policy,
#                     systemctl is-active / is-enabled / status
#   commented-out lines and plain prose inside _msg/_msg_red/echo/printf
#   calls already routed through the UX layer (_run_cmd, _run, _install_pkg,
#   _install_if_missing, _add_flathub_remote, _confirm_install_list, ...)
#
# Excluded paths:
#   modules/utils/, modules/utils.sh   the UX layer itself
#   modules/bullseye/                  frozen by ADR-3 (docs/bullseye.md)
#   tests/, scripts/                   fixtures and tooling
#
# Usage: scripts/check_ux_bypass.sh [--list]
set -uo pipefail

# Ceiling. Lower it when a module is migrated; never raise it.
BASELINE=22

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT" || exit 2

LIST_ALL=0
[ "${1:-}" = "--list" ] && LIST_ALL=1

FILES=()
while IFS= read -r f; do FILES+=("$f"); done < <(find . -path ./.git -prune -o -name '*.sh' -print |
    grep -vE '^\./modules/utils/|^\./modules/utils\.sh$|^\./modules/bullseye/|^\./tests/|^\./scripts/' | sort)

if [ ${#FILES[@]} -eq 0 ]; then
    echo "check_ux_bypass: no shell files found (wrong working directory?)" >&2
    exit 2
fi

# Statements are joined first (trailing backslash continuations), then
# classified. A statement counts only when it actually executes a
# state-changing command outside the UX layer.
read -r -d '' AWK_PROG <<'AWK'
BEGIN {
    # State-changing verbs. Read-only probes are absent on purpose.
    apt_verbs = "(install|remove|purge|autoremove|update|upgrade|dist-upgrade|full-upgrade|autoclean|clean|--fix-broken)"
    apt_re    = "(^|[^a-zA-Z0-9_.-])apt(-get)?[ \t]+" apt_verbs
    sys_re    = "(^|[^a-zA-Z0-9_.-])systemctl[ \t]+(enable|disable|start|stop|restart|reload|mask|unmask|daemon-reload)"
    whip_re   = "(^|[^a-zA-Z0-9_.-])whiptail[ \t]"
    # Anything invoked through these helpers is already inside the UX layer.
    ux_re     = "(_run_cmd|_run_install|_install_pkg|_install_if_missing|_confirm_install_list|_select_packages_checklist|_add_flathub_remote|_msg_red|_msg|_confirm_custom|_confirm|echo|printf)"
}

function flush(   l) {
    if (buf == "") { start_ln = 0; return }
    l = buf
    buf = ""; start_ln = 0

    # Commented-out code is not a bypass.
    if (l ~ /^[ \t]*#/) return

    # Plain string assignment holding prose (dialog text, plan summary):
    #   plan+="  4. Run: apt update\n"
    # Only skipped when the value is a quoted literal. A command
    # substitution still executes, so it is NOT skipped:
    #   out=$(sudo apt update)
    if (l ~ /^[A-Za-z_][A-Za-z0-9_]*\+?=[ \t]*["'\047]/ && l !~ /\$\(/ && l !~ /`/) return

    # Prose or an already-wrapped call: not a bypass.
    if (l ~ ux_re) return

    # Availability probes for whiptail are not dialogs.
    if (l ~ /command[ \t]+-v[ \t]+whiptail/) return

    if (l ~ whip_re) { hits++; cat["whiptail"]++; print FILENAME ":" startln_of_last }
    else if (l ~ sys_re) { hits++; cat["systemctl"]++; print FILENAME ":" startln_of_last }
    else if (l ~ apt_re) { hits++; cat["apt"]++; print FILENAME ":" startln_of_last }
}

{
    if (buf == "") { start_ln = FNR; startln_of_last = FNR }
    # POSIX awk: gensub() is a gawk extension and is absent in mawk
    # (Debian's default awk). sub() with an equivalent regex is portable.
    line = $0
    sub(/^[ \t]+/, "", line)
    if (buf != "") buf = buf " " line; else buf = line
    if (line ~ /\\[ \t]*$/) { sub(/\\[ \t]*$/, "", buf); next }
    flush()
}

END {
    flush()
    printf "TOTAL=%d\n", hits
    printf "APT=%d\n", cat["apt"] + 0
    printf "SYSTEMCTL=%d\n", cat["systemctl"] + 0
    printf "WHIPTAIL=%d\n", cat["whiptail"] + 0
}
AWK

OUTPUT=$(awk "$AWK_PROG" "${FILES[@]}")
get() { printf '%s\n' "$OUTPUT" | sed -n "s/^$1=\([0-9]*\)$/\1/p"; }

COUNT=$(get TOTAL)
C_APT=$(get APT)
C_SYS=$(get SYSTEMCTL)
C_WHIP=$(get WHIPTAIL)
LOCATIONS=$(printf '%s\n' "$OUTPUT" | grep -E '^\./.*:[0-9]+$')

if [ -z "$COUNT" ]; then
    echo "check_ux_bypass: could not parse the scan output" >&2
    exit 2
fi

if [ "$LIST_ALL" -eq 1 ]; then
    printf '%s\n' "$LOCATIONS" | sed 's|^\./||'
    echo "---"
fi

SUMMARY="apt=${C_APT} systemctl=${C_SYS} whiptail=${C_WHIP}"

if [ "$COUNT" -le "$BASELINE" ]; then
    echo "check_ux_bypass: OK — ${COUNT} raw bypasses (${SUMMARY}), ceiling ${BASELINE}"
    exit 0
fi

echo "check_ux_bypass: FAILED — ${COUNT} raw bypasses (${SUMMARY}), ceiling is ${BASELINE}" >&2
echo "" >&2
echo "New bypasses were introduced. Route them through the UX layer in" >&2
echo "modules/utils/ui.sh (_run_cmd, _confirm, _msg) instead of calling" >&2
echo "apt, systemctl or whiptail directly:" >&2
echo "" >&2
printf '%s\n' "$LOCATIONS" | sed 's|^\./|  |' >&2
echo "" >&2
echo "If a bypass was removed elsewhere, lower BASELINE in this script." >&2
exit 1
