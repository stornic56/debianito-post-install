#!/usr/bin/env bash
# Common utility functions for the post-install script.
#
# Aggregator only: the implementations live in modules/utils/*.sh and are
# sourced here in dependency order. Every module keeps sourcing this file
# exactly as before (source "${MODULES_DIR}/utils.sh"), so no call site
# changes — see specs/debianito_analisis.md (ADR-2).
#
# Source order matters:
#   state     → globals, _LOADED_MODULES registry, _load_module()
#   preflight → check_root/_sudo, time sync, Debian release detection
#   detect    → hardware/OS probes (needs globals from state)
#   ui        → whiptail helpers and _run_cmd
#   apt       → package helpers (use _run_cmd/_msg from ui)
#   net       → connectivity gates
#   lang      → locale helpers
#
# Missing core files are fatal: a partial split must never leave the script
# running with undefined helpers, so this aborts instead of continuing.

# Resolve the directory holding this aggregator (modules/) so the split
# files are found regardless of how the script is invoked.
_UTILS_DIR="${BASH_SOURCE[0]%/*}"
[ "$_UTILS_DIR" = "${BASH_SOURCE[0]}" ] && _UTILS_DIR="."

for _utils_part in state preflight detect ui apt net lang; do
    _utils_file="${_UTILS_DIR}/utils/${_utils_part}.sh"
    if [ ! -f "$_utils_file" ]; then
        echo -e "\033[0;31m[-] Fatal: missing core module ${_utils_file}\033[0m" >&2
        echo -e "\033[0;31m    modules/utils.sh cannot run without it. Reinstall or restore the file.\033[0m" >&2
        unset _utils_part _utils_file _UTILS_DIR
        exit 1
    fi
    # shellcheck source=/dev/null
    source "$_utils_file"
done
unset _utils_part _utils_file _UTILS_DIR
