# shellcheck shell=bash
# modules/utils/ui.sh — Whiptail TUI helpers and the canonical command runner (_run_cmd).
# Sourced by modules/utils.sh (aggregator); not executed directly.


# ----------------------------------------------------------------------
# Whiptail helpers (4-block pattern)
# ----------------------------------------------------------------------

_confirm() {
    # --yes (unattended mode): auto-accept without
    # invoking whiptail; the prompt gate is the flag itself.
    [ "${AUTO_YES:-0}" = "1" ] && return 0
    whiptail --title "$1" --yes-button "Yes" --no-button "No" \
        --yesno "$2" "${3:-10}" "${4:-65}"
}

_confirm_custom() {
    local title="$1" text="$2" yes_btn="$3" no_btn="$4"
    shift 4
    local height="${1:-20}"
    local width="${2:-78}"
    # The exit status is meaningful: 0 = Yes, 1 = No, 255 = Esc.
    # Do not swallow it, or every caller would read "No" as "Yes".
    whiptail --title "$title" --yes-button "$yes_btn" --no-button "$no_btn" \
        --yesno "$text" "$height" "$width"
}

_msg() {
    local _msg_title="$1"
    local _msg_text="$2"
    # BH-014: Escape '%' to prevent whiptail from interpreting them as printf format.
    _msg_text="${_msg_text//%/%%}"
    whiptail --title "$_msg_title" --msgbox "$_msg_text" "${3:-10}" "${4:-65}" || true
}

_msg_red() {
    whiptail --colors --title "\Z1$1\Zn" --msgbox "\Z1$2\Zn" "${3:-12}" "${4:-70}" || true
}

_menu() {
    local title="$1" text="$2" h="$3" w="$4" lh="$5"
    shift 5
    whiptail --title "$title" --menu "$text" "$h" "$w" "$lh" "$@" 3>&1 1>&2 2>&3 || true
}

_checklist() {
    local title="$1" text="$2" h="$3" w="$4" lh="$5"
    shift 5
    whiptail --title "$title" --ok-button "Apply" --checklist "$text" "$h" "$w" "$lh" "$@" 3>&1 1>&2 2>&3 || true
}

_radiolist() {
    local title="$1" text="$2" h="$3" w="$4" lh="$5"
    shift 5
    whiptail --title "$title" --ok-button "Install" --radiolist "$text" "$h" "$w" "$lh" "$@" 3>&1 1>&2 2>&3 || true
}

_inputbox() {
    whiptail --title "$1" --ok-button "Apply" --inputbox "$2" "${3:-10}" "${4:-60}" "${5:-}" 3>&1 1>&2 2>&3 || true
}

_validate_sudoers() {
    local content="$1" dest="$2"
    local tmpfile
    tmpfile=$(mktemp) || return 1
    echo "$content" >"$tmpfile"
    if ! /usr/sbin/visudo -cf "$tmpfile" &>/dev/null; then
        local err
        err=$(/usr/sbin/visudo -cf "$tmpfile" 2>&1 || true)
        rm -f "$tmpfile"
        _msg "Sudoers Error" "Invalid sudoers syntax in:\n\n${err}\n\nFile was NOT written.\nThis prevents broken sudo access." 12 70
        return 1
    fi
    sudo cp "$tmpfile" "$dest"
    sudo chmod 0440 "$dest"
    rm -f "$tmpfile"
}

# shellcheck disable=SC2120  # Optional prompt arg used by GPU modules.
_pause() {
    local msg="${1:-Press Enter to continue...}"
    echo -e "$msg"
    read -r || true
}

# Blocks 2-4: run → pause
# Returns the exit code of the executed command so callers can abort
# or adjust state (e.g. NVIDIA_DRIVER_MODE) when a step fails.
_run_cmd() {
    local title="$1" command="$2" success_msg="${3:-Running...}"
    echo -e "${GREEN}[+]${NC} $success_msg"
    echo "──────────────────────────────────────────────"
    local rc=0
    bash -c "$command" || rc=$?
    echo "──────────────────────────────────────────────"
    if [ $rc -eq 0 ]; then
        echo -e "${GREEN}[+]${NC} Done."
    else
        echo -e "${RED}[-]${NC} Failed (exit code: $rc)."
    fi
    _pause
    return "$rc"
}

# Blocks 1-4: confirm → run → pause
_run() {
    if _confirm "$1" "$2"; then
        _run_cmd "$1" "$3" "$4"
    fi
}

_is_headless() {
    [ -z "${DISPLAY:-}" ] && [ -z "${WAYLAND_DISPLAY:-}" ]
}
