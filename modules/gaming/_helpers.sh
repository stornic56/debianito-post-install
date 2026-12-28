#!/usr/bin/env bash
# Shared helpers for gaming submodules

_install_mesa_32bit() {
    local base_pkgs=(
        "mesa-vulkan-drivers"
        "libgl1-mesa-dri"
        "libglx-mesa0"
        "libegl-mesa0"
        "mesa-libgallium"
    )

    local i386_active=false
    dpkg --print-foreign-architectures 2>/dev/null | grep -q i386 && i386_active=true

    local install_list=()

    for p in "${base_pkgs[@]}"; do
        if apt-cache show "$p" >/dev/null 2>&1; then
            install_list+=("$p")
        fi
        if $i386_active && apt-cache show "${p}:i386" >/dev/null 2>&1; then
            install_list+=("${p}:i386")
        fi
    done

    if [ ${#install_list[@]} -eq 0 ]; then
        echo "No Mesa 32-bit packages available for installation."
        return
    fi

    # ── Resolve versions for display ──
    local rep_pkg="${base_pkgs[0]}"
    local stable_ver=""
    stable_ver=$(_get_pkg_version "$rep_pkg" || true)
    local bpo_ver=""
    if [ "$DEBIAN_VERSION" = "13" ] && [ "$(is_backports_enabled)" = "true" ]; then
        bpo_ver=$(_get_backports_version "$rep_pkg" || true)
    fi

    local check_pkg="libgl1-mesa-dri:i386"

    # ── Already installed branch ──
    if is_installed "$check_pkg"; then
        if [ -n "$bpo_ver" ]; then
            local current_ver
            current_ver=$(dpkg -l "$check_pkg" 2>/dev/null | awk '/^ii/{print $3}') || true
            if _confirm "Mesa 32-bit" \
                "Mesa 32-bit libraries ${current_ver:+v${current_ver} }already installed.\n\nReinstall from backports v${bpo_ver}?"; then
                echo "Reinstalling Mesa 32-bit from backports..."
                _run_cmd "Mesa 32-bit" \
                    "sudo apt install -y --reinstall -t ${DEBIAN_CODENAME}-backports ${install_list[*]}" \
                    "Reinstalling Mesa 32-bit from backports..."
                echo -e "${GREEN}Mesa 32-bit libraries reinstalled.${NC}"
                return
            fi
        fi
        echo "Mesa 32-bit libraries already installed."
        return
    fi

    # ── Not installed branch ──
    #
    # Match the 64-bit Mesa already on the system instead of asking again:
    # a Multi-Arch pair must come from the same branch, and the user has
    # already made this choice in the Graphics menu.
    local apt_target=""
    local mesa64_pkg="libgl1-mesa-dri:amd64"
    if _pkg_is_from_backports "$mesa64_pkg"; then
        echo -e "${CYAN}[INFO] Mesa 64-bit is installed from backports; matching branch for 32-bit.${NC}"
        apt_target="-t ${DEBIAN_CODENAME}-backports"
    elif _pkg_is_installed_stable "$mesa64_pkg"; then
        echo -e "${CYAN}[INFO] Mesa 64-bit is installed from Stable; matching branch for 32-bit.${NC}"
    elif _pkg_is_from_backports "mesa-vulkan-drivers:amd64"; then
        echo -e "${CYAN}[INFO] Mesa 64-bit (vulkan) is installed from backports; matching branch for 32-bit.${NC}"
        apt_target="-t ${DEBIAN_CODENAME}-backports"
    elif _pkg_is_installed_stable "mesa-vulkan-drivers:amd64"; then
        echo -e "${CYAN}[INFO] Mesa 64-bit (vulkan) is installed from Stable; matching branch for 32-bit.${NC}"
    elif [ -n "$bpo_ver" ]; then
        local msg="Backports repository is enabled.\n\n"
        msg+="Available versions for Mesa 32-bit:\n"
        msg+="  - Stable:   v${stable_ver:-unknown}\n"
        msg+="  - Backports: v${bpo_ver}\n\n"
        msg+="Install from Backports or Stable?"
        if _confirm_custom "Mesa 32-bit" "$msg" "Backports" "Stable" 14 70; then
            apt_target="-t ${DEBIAN_CODENAME}-backports"
        fi
    fi

    _run_cmd "Mesa 32-bit" "sudo apt install -y $apt_target ${install_list[*]}" \
        "Installing Mesa drivers (${#install_list[@]} packages)..."
    echo -e "${GREEN}Mesa 32-bit libraries installed.${NC}"
}

# True when an i386 install must be told to target backports.
#
# A Multi-Arch: same pair (libwayland-egl1, libwayland-client0,
# libgl1-mesa-dri, ...) must carry the same version on amd64 and i386. If
# the 64-bit half was installed from backports, installing the 32-bit half
# from stable alone cannot satisfy the pair, so apt has to be allowed to
# pull the ~bpo version for it.
#
# The backports repository must still be enabled: a leftover ~bpo package
# with the repo disabled would make `apt -t <codename>-backports` fail with
# "invalid Default-Release".
_gaming_needs_backports_target() {
    [ "$(is_backports_enabled)" = "true" ] || return 1
    local p
    for p in "libwayland-egl1:amd64" "libgl1-mesa-dri:amd64" "mesa-vulkan-drivers:amd64" \
        "libwayland-client0:amd64"; do
        _pkg_is_from_backports "$p" && return 0
    done
    return 1
}

apt_cache_exists() {
    apt-cache show "$1" >/dev/null 2>&1
}

_detect_installed_nvidia_driver() {
    dpkg -l 2>/dev/null | awk '
        /^ii/ && ($2=="nvidia-driver" || $2=="nvidia-open" ||
                  $2 ~ /^nvidia-legacy-[0-9]+xx-driver$/ ||
                  $2 ~ /^nvidia-tesla-[0-9]+-driver$/) {print $2; exit}'
}

_nvidia_libs_pkg() {
    case "$1" in
        nvidia-driver|nvidia-open) echo "nvidia-driver-libs" ;;
        *) echo "${1}-libs" ;;
    esac
}

_install_nvidia_32bit() {
    local drv_pkg
    drv_pkg=$(_detect_installed_nvidia_driver)
    if [ -z "$drv_pkg" ]; then
        _msg "NVIDIA 32-bit" \
            "No NVIDIA driver detected.\n\nRun Graphics Drivers (option 5) first,\nthen return to add 32-bit libraries." 10 60
        return 0
    fi

    local drv_ver
    drv_ver=$(dpkg -s "$drv_pkg" 2>/dev/null | sed -n 's/^Version: //p')
    local libs_pkg
    libs_pkg=$(_nvidia_libs_pkg "$drv_pkg")

    if ! apt_cache_exists "${libs_pkg}:i386"; then
        _msg "NVIDIA 32-bit" \
            "No ${libs_pkg}:i386 available for your driver (${drv_pkg}).\nSkipping 32-bit NVIDIA libraries." 10 60
        return 0
    fi

    if _confirm "NVIDIA 32-bit" \
        "Driver: ${drv_pkg} ${drv_ver}\n\nInstall ${libs_pkg}:i386 (same version to prevent ABI mismatch)." 12 70; then
        _run_cmd "NVIDIA 32-bit" "sudo apt install -y ${libs_pkg}:i386=${drv_ver}" \
            "Installing 32-bit NVIDIA libraries (${drv_ver})..."
    fi
}
