# shellcheck shell=bash
# modules/utils/state.sh — Session state: lazy module loading and
# detection orchestration.
# Sourced by modules/utils.sh (aggregator); not executed directly.

# ─────────────────────────────────────────────────────────────
# Session state owned by this file.
#
# Hardware/OS globals live in the file that assigns them
# (modules/utils/detect.sh, preflight.sh, apt.sh, net.sh) so that
# every variable has a single owning file and shellcheck can see
# the cross-file use through the `export` (no SC2034 noise).
# ─────────────────────────────────────────────────────────────

# GPU helpers (is_amd_legacy_gcn, is_nvidia_*, detect_nvidia_arch, ...)
# sourced at boot so detect_gpu() in utils/detect.sh can call
# is_amd_legacy_gcn without waiting for the gpu module to load.
source "${MODULES_DIR}/gpu/_helpers.sh"

# Deferred hardware state: the detection battery runs on
# first need (_ensure_state_detected) instead of at boot.
STATE_DETECTED=0

# Lazy module registry (presence of a key = loaded).
# Populated by _load_module() so every module is
# sourced at most once per session.
declare -gA _LOADED_MODULES=()

# ── Lazy module loading ──────────────────────────
# Sources a module on first use and remembers it in
# _LOADED_MODULES. Call at the top of a main_menu()
# case branch, before calling into the module:
#   _load_module <name> || continue
# Cross-module dependencies (functions called at
# runtime that live in another module) are declared
# in the deps case below, so a module never calls
# an unloaded function.
_load_module() {
    # Defensive: an empty name would produce a bad
    # array subscript under `set -u`.
    local name="${1:-}"
    [ -n "$name" ] || return 1

    # Already loaded in this session?
    [ -n "${_LOADED_MODULES[$name]+x}" ] && return 0

    # Module file path. Most modules live directly in
    # modules/; a few have a dedicated subdirectory.
    local path
    case "$name" in
        system_prefs) path="${MODULES_DIR}/system/system_prefs.sh" ;;
        audio)        path="${MODULES_DIR}/system/audio.sh" ;;
        java)         path="${MODULES_DIR}/extras/java.sh" ;;
        repo_detect)  path="${MODULES_DIR}/repos/repo_detect.sh" ;;
        gnome)        path="${MODULES_DIR}/desktops/desktop_gnome.sh" ;;
        kde)          path="${MODULES_DIR}/desktops/desktop_kde.sh" ;;
        xfce)         path="${MODULES_DIR}/desktops/desktop_xfce.sh" ;;
        lxde)         path="${MODULES_DIR}/desktops/desktop_lxde.sh" ;;
        *)            path="${MODULES_DIR}/${name}.sh" ;;
    esac

    # Cross-module dependencies, loaded first.
    local -a deps=()
    case "$name" in
        system_prefs)    deps=(audio) ;;
        repos)           deps=(repo_detect) ;;
        firmware)        deps=(repo_detect bluetooth repos) ;;
        gaming)          deps=(repo_detect java repos) ;;
        extras)          deps=(java) ;;
        desktop_display) deps=(repos audio) ;;
        gnome)           deps=(desktop_display audio) ;;
        kde)             deps=(desktop_display audio) ;;
        xfce)            deps=(desktop_display audio) ;;
        lxde)            deps=(desktop_display audio) ;;
    esac

    local dep
    for dep in "${deps[@]}"; do
        _load_module "$dep" || return 1
    done

    if [ ! -f "$path" ]; then
        echo -e "${RED}[-] Module not found: ${path}${NC}" >&2
        return 1
    fi

    # shellcheck disable=SC1090
    source "$path"
    _LOADED_MODULES["$name"]=1
    return 0
}

# ── Deferred hardware state (lazy pre-flight) ──
# The detection battery runs on first need instead of at
# boot. Call _ensure_state_detected() before reading any
# DETECT_* global (LSPCI_OUTPUT, GPU_*, ETH_NAMES,
# DESKTOP_ENV, AUDIO_SERVER, ...).
_run_detection_battery() {
    _init_lspci_cache
    detect_gpu
    detect_network
    detect_displayserver
    detect_storage
    detect_desktop_environment
    detect_audio_server
    detect_cpu_ram
    detect_kernel
}
_ensure_state_detected() {
    [ "$STATE_DETECTED" -eq 1 ] && return 0
    _run_detection_battery
    STATE_DETECTED=1
}

# ── Lazy system state refresh ──
refresh_system_state() {
    detect_debian_version
    # Forced re-run: a menu action may have changed the
    # hardware or repo state since the first detection.
    _run_detection_battery
    STATE_DETECTED=1
}
