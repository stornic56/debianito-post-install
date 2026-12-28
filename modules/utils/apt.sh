# shellcheck shell=bash
# modules/utils/apt.sh — APT/package helpers: versions, install wrappers, backports and apt-update dedupe.
# Sourced by modules/utils.sh (aggregator); not executed directly.


# APT/package state owned by this file: the session-wide apt-update flag
# and the pre-apply confirmation countdown.
APT_UPDATED=0

# Countdown of installs whose per-package prompt was already confirmed by
# _confirm_install_list. 0 = every _install_pkg asks individually
# (the default, safe behavior).
_SELECTION_CONFIRMED=0

# ----------------------------------
# Package installed check
# ----------------------------------
is_installed() {
    dpkg -l "$1" 2>/dev/null | grep -q '^ii'
}

# ----------------------------------
# Package version helpers
# ----------------------------------

# Get the stable (non-backports) version of a package.
#
# Returns the highest version coming from the main archive: entries from
# *-backports, anything carrying ~bpo, and non-version lines are skipped.
# "Candidate:" from `apt-cache policy` is NOT used on purpose: once the
# package is installed from backports, APT keeps the ~bpo version as the
# candidate, so the Stable column of a dialog would show the backports
# version too. Returns "" when no stable version exists.
_get_pkg_version() {
    local pkg="$1"
    # Single awk: a grep -v chain would make the pipeline fail under
    # `set -o pipefail` as soon as no stable entry exists.
    apt-cache madison "$pkg" 2>/dev/null | awk '
        { n = split($0, f, "|") }
        n >= 2 {
            ver = f[2]
            gsub(/^[ \t]+|[ \t]+$/, "", ver)
            if (ver == "") next
            if (ver ~ /~bpo/) next
            if (f[1] ~ /-backports/) next
            if (f[3] ~ /-backports/) next
            print ver
            exit
        }' 2>/dev/null
}

# True when a package is installed AND its installed version comes from
# backports. Accepts an explicit arch spec (e.g. libgl1-mesa-dri:amd64).
#
# dpkg-query reports "deinstall ok config-files" for removed-but-listed
# packages, so the status is checked, not just the presence of the package.
_pkg_is_from_backports() {
    local pkg="${1:-}"
    [ -n "$pkg" ] || return 1
    local out status version
    out=$(dpkg-query -W -f='${Status}\t${Version}\n' "$pkg" 2>/dev/null) || return 1
    status="${out%%$'\t'*}"
    version="${out#*$'\t'}"
    case "$status" in
    *"install ok installed"*) ;;
    *) return 1 ;;
    esac
    [[ "$version" == *~bpo* ]] && return 0
    return 1
}

# True when a package is installed from the main archive (not backports).
# Pairs with _pkg_is_from_backports to tell "installed from Stable" apart
# from "not installed at all" (both return 1 from the backports helper).
_pkg_is_installed_stable() {
    local pkg="${1:-}"
    [ -n "$pkg" ] || return 1
    local out status
    out=$(dpkg-query -W -f='${Status}\t${Version}\n' "$pkg" 2>/dev/null) || return 1
    status="${out%%$'\t'*}"
    case "$status" in
    *"install ok installed"*) return 0 ;;
    esac
    return 1
}

# Format "pkg version" pairs for display in confirmation dialogs.
# Wraps _get_pkg_version; never fails (missing package shows "(none)").
pkg_versions() {
    local p ver
    for p in "$@"; do
        ver=$(_get_pkg_version "$p")
        echo "${p} ${ver:-(none)}"
    done
}

# Get the installed version of a package from dpkg
# Returns: version string or "" if not installed
_get_installed_version() {
    local pkg="$1"
    dpkg -l "$pkg" 2>/dev/null | awk '/^ii/{print $3; exit}'
}

# Get the backports version of a package
# Returns: version string or "" if not found
_get_backports_version() {
    local pkg="$1"
    local codename="${2:-$DEBIAN_CODENAME}"
    apt-cache madison "$pkg" 2>/dev/null |
        grep "${codename}-backports" | awk '{print $3}' | head -1
}

_state() {
    is_installed "$1" && echo "ON" || echo "OFF"
}

# ----------------------------------------------------------------------
# Check if backports repository is enabled (active line without #)
# Note: the Debian 12 (Bookworm) NVIDIA flow no longer uses this function
# (backports EOL 2026-08-09). Still active for kernels, desktop/greetd,
# gaming, audio, communication and Mesa (AMD/Intel).
# ----------------------------------------------------------------------
is_backports_enabled() {
    local codename="${DEBIAN_CODENAME:-}"
    [ -z "$codename" ] && {
        echo false
        return
    }

    local c_pattern="^[^#]*${codename}-backports[[:space:]]+"
    local d_pattern="Suites:.*${codename}-backports"
    local apt_dir="${APT_DIR:-/etc/apt}"

    # Classic embedded (sources.list)
    if [ -f "$apt_dir/sources.list" ] && grep -Eq "$c_pattern" "$apt_dir/sources.list" 2>/dev/null; then
        echo true
        return
    fi

    # Classic standalone (any .list file in sources.list.d)
    if [ -d "$apt_dir/sources.list.d" ] && grep -qrE "$c_pattern" "$apt_dir/sources.list.d/"*.list 2>/dev/null; then
        echo true
        return
    fi

    # Deb822 any .sources file
    if [ -d "$apt_dir/sources.list.d" ] && grep -qr "$d_pattern" "$apt_dir/sources.list.d/"*.sources 2>/dev/null; then
        echo true
        return
    fi

    echo false
}

install_backports_or_stable() {
    local pkg="$1"
    local pkg_desc="${2:-$pkg}"

    local bpo_ver=""
    if [ "$(is_backports_enabled)" == true ]; then
        bpo_ver=$(_get_backports_version "$pkg")
    fi

    if is_installed "$pkg"; then
        if [ -n "$bpo_ver" ]; then
            local current_ver
            current_ver=$(_get_installed_version "$pkg")
            if _confirm "Backports: ${pkg}" \
                "${pkg} ${current_ver} installed.\nUpgrade to backports ${bpo_ver}?"; then
                _run_cmd "Backports" \
                    "sudo DEBIAN_FRONTEND=noninteractive apt install -y -t ${DEBIAN_CODENAME}-backports $pkg" \
                    "Upgrading $pkg..."
                return
            fi
        fi
        echo "$pkg already installed."
        return
    fi

    if [ -n "$bpo_ver" ]; then
        local stable_ver
        stable_ver=$(_get_pkg_version "$pkg")
        if _confirm_custom "${pkg}" "Install ${pkg_desc}?\n\n  Backports: ${bpo_ver} (newer, recommended for gaming/newer HW)\n  Stable:    ${stable_ver:-N/A}\n\nChoose version:" "Backports" "Stable"; then
            _run_cmd "Backports" \
                "sudo DEBIAN_FRONTEND=noninteractive apt install -y -t ${DEBIAN_CODENAME}-backports $pkg" \
                "Installing $pkg from backports..."
            return
        fi
        _run_cmd "APT" "sudo DEBIAN_FRONTEND=noninteractive apt install -y $pkg" "Installing $pkg from stable..."
        return
    fi
    local stable_ver
    stable_ver=$(_get_pkg_version "$pkg")
    if _confirm "Install: ${pkg}" "Install ${pkg} ${stable_ver:-}?"; then
        _run_cmd "APT" "sudo DEBIAN_FRONTEND=noninteractive apt install -y $pkg" "Installing $pkg..."
    fi
}

_run_install_batch() {
    local pkgs=("$@")
    [ ${#pkgs[@]} -eq 0 ] && return 0
    local ver_list=""
    for pkg in "${pkgs[@]}"; do
        local ver
        ver=$(_get_pkg_version "$pkg")
        ver_list+="  - ${pkg}  ${ver:-unknown}\n"
    done
    if _confirm "Install" "Install these packages?\n${ver_list}"; then
        _run_cmd "Install" "sudo DEBIAN_FRONTEND=noninteractive apt install -y ${pkgs[*]}" "Installing..."
    fi
}

# Pre-apply summary: confirm a parsed selection before
# any apt transaction starts. On success it arms
# _SELECTION_CONFIRMED (a countdown) so _install_pkg
# skips its per-package prompt; checklist flows reset
# the counter to 0 after their install loop.
_confirm_install_list() {
    local title="$1"
    shift
    local -a items=("$@")
    [ ${#items[@]} -eq 0 ] && return 1

    local list=""
    local shown=0
    local max_show=15
    local item
    for item in "${items[@]}"; do
        if [ "$shown" -lt "$max_show" ]; then
            list+="  - ${item}\n"
            shown=$((shown + 1))
        fi
    done
    local hidden=$(( ${#items[@]} - shown ))
    if [ "$hidden" -gt 0 ]; then
        list+="\n  ... and ${hidden} more package(s)\n"
    fi
    list+="\nProceed with the installation?"

    local height=$(( shown + 8 ))
    [ "$height" -gt 24 ] && height=24
    if _confirm "$title" "$list" "$height" 65; then
        _SELECTION_CONFIRMED=${#items[@]}
        return 0
    fi
    return 1
}

# Show a multi-select checklist of packages and return the
# selection as a space-separated string ("" on cancel/Esc).
# Args: title prompt "pkg|description" [pkg|description ...]
# Already-installed packages are pre-checked via _state.
_select_packages_checklist() {
    local title="$1" prompt="$2"
    shift 2
    local -a items=() entry
    for entry in "$@"; do
        local pkg="${entry%%|*}"
        items+=("$pkg" "${entry#*|}" "$(_state "$pkg")")
    done
    local choices
    # _checklist swallows whiptail's cancel (Esc) exit code
    # via `|| true`, so a cancelled dialog looks like an empty
    # selection here; an empty result means "nothing to install".
    choices=$(_checklist "$title" "$prompt" \
        $TUI_ALTO $TUI_ANCHO $TUI_ALTO_LISTA "${items[@]}")
    choices=$(echo "$choices" | tr -d '"')
    echo "$choices"
}

# Install a package with confirmation prompt.
# Handles set -e: failures are caught and reported, not fatal.
_install_pkg() {
    local pkg="$1"
    local ver
    ver=$(_get_pkg_version "$pkg")
    [ -z "$ver" ] && ver="(version unknown)"
    # Pre-apply summary support: when a checklist flow has
    # confirmed its full selection (_confirm_install_list),
    # the per-package prompt is already answered — the
    # countdown expires after exactly N installs.
    if [ "$_SELECTION_CONFIRMED" -gt 0 ]; then
        _SELECTION_CONFIRMED=$((_SELECTION_CONFIRMED - 1))
    elif ! _confirm "Install: ${pkg}" "Install ${pkg}\nVersion: ${ver}?"; then
        return 0
    fi
    _run_cmd "Install" "sudo DEBIAN_FRONTEND=noninteractive apt install -y $pkg" "Installing $pkg..."
}

# Install a package if not already installed.
# Returns: 0 if already installed, 1 if install failed, 2 if cancelled
_install_if_missing() {
    local pkg="$1"
    if is_installed "$pkg"; then
        echo -e "${GREEN}[+]${NC} $pkg already installed."
        return 0
    fi
    _run_cmd "Install" "sudo DEBIAN_FRONTEND=noninteractive apt install -y $pkg" \
        "Installing $pkg..."
    return $?
}

# _run_install() wrapper: redirect to _install_pkg for consistency
_run_install() {
    _install_pkg "$@"
}

# Add the Flathub remote system-wide and verify it. Explicit --system keeps
# the target deterministic whether the script runs as the user or via sudo.
# The XDG_DATA_DIRS prefix prevents flatpak's localized "exports folders not
# in search path" notice in non-login shells (SSH, minimal TUI contexts).
# Returns 0 if the remote is active afterwards, 1 otherwise.
_add_flathub_remote() {
    local xdg_data_dirs
    xdg_data_dirs="/var/lib/flatpak/exports/share:${HOME}/.local/share/flatpak/exports/share"
    [ -n "${XDG_DATA_DIRS:-}" ] && xdg_data_dirs+=":${XDG_DATA_DIRS}"
    _run_cmd "Flathub" \
        "sudo XDG_DATA_DIRS=${xdg_data_dirs} flatpak remote-add --system --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo" \
        "Adding Flathub repository..." || true
    flatpak remotes --system 2>/dev/null | grep -qx flathub
}

# Enable an external repository through `extrepo enable` and leave the
# APT indexes usable for it afterwards.
#
# extrepo's own problems that the previous per-module code had:
#  - checking only extrepo_<repo>.sources missed the .list variant, so an
#    already-enabled repo was re-enabled on every run;
#  - it never invalidated the APT_UPDATED cache, so the fresh sources file
#    stayed invisible to apt and the following install had no candidate;
#  - the exit code of `extrepo enable` was ignored.
#
# Paths go through ${APT_DIR:-/etc/apt} so the helper can be exercised
# against a fixture tree.
_enable_extrepo() {
    local repo="${1:-}"
    local label="${2:-$repo}"
    [ -n "$repo" ] || return 1

    local apt_dir="${APT_DIR:-/etc/apt}"
    local src_sources="${apt_dir}/sources.list.d/extrepo_${repo}.sources"
    local src_list="${apt_dir}/sources.list.d/extrepo_${repo}.list"

    # Already configured: keep the session's apt cache warm, do not re-enable.
    if [ -f "$src_sources" ] || [ -f "$src_list" ]; then
        _ensure_apt_updated || return 1
        return 0
    fi

    if ! command -v extrepo >/dev/null 2>&1; then
        _ensure_apt_updated || return 1
        if ! _run_cmd "extrepo" "sudo apt install -y extrepo" "Installing extrepo..."; then
            _msg_red "extrepo" "Failed to install the extrepo package.\n\nCannot enable ${label}."
            return 1
        fi
    fi

    if ! _run_cmd "extrepo" "sudo extrepo enable $repo" "Enabling ${label} repository..."; then
        _msg_red "extrepo" "Failed to enable the ${label} repository."
        return 1
    fi

    # A brand-new sources file is invisible until apt refreshes its index.
    _apt_invalidate_cache
    if ! _ensure_apt_updated; then
        _msg_red "extrepo" "Failed to refresh APT lists after enabling ${label}."
        return 1
    fi
    return 0
}

# ----------------------------------
# APT update deduplication
# ----------------------------------
# Invalidate the "lists are fresh" cache.
#
# APT_UPDATED=1 means "the indexes apt currently uses were refreshed in
# this session". That stops being true as soon as the configuration
# changes: adding a component (contrib/non-free), adding an architecture
# (i386) or writing a new .sources file all require a fresh index before
# apt can resolve packages from them. Call this at every such mutation,
# otherwise _ensure_apt_updated() skips the refresh and the subsequent
# install fails with "no installation candidate".
_apt_invalidate_cache() {
    APT_UPDATED=0
}

# Runs `apt-get update` at most once per session. Subsequent calls bypass the
# network refresh. Returns 0 on success, 1 if apt-get update fails.
_ensure_apt_updated() {
    if [ "$APT_UPDATED" -eq 1 ]; then
        echo -e "${GREEN}[+]${NC} APT package lists already refreshed this session."
        return 0
    fi

    # Advisory: probe the network once (cached in
    # _NET_STATUS) before attempting an apt operation.
    _require_network || true

    # A correct clock is required for HTTPS certificate
    # validation; only runs when apt is actually used.
    _ensure_time_synced

    echo -e "${GREEN}[+]${NC} Refreshing APT package lists..."
    if sudo apt-get update; then
        APT_UPDATED=1
        return 0
    fi
    echo -e "${RED}[-]${NC} apt-get update failed."
    return 1
}
