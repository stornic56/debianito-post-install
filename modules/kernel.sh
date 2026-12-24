#!/usr/bin/env bash
# kernel.sh — Submenu for kernel variants: Stable, RT, Cloud, Backports

# Gate for the backports kernel entry. Pure decision + user feedback, no
# loop and no prompts, so it is directly testable.
#
# Returns 0 when the installation may proceed, 1 when it must be blocked
# (the red dialog has already explained why).
#
# Maxwell, Pascal and Volta must run the Debian v550 driver, a proprietary
# DKMS module that does not build on 6.16+/6.19+ kernels (Debian bug
# #1143204): a backports kernel would leave the machine without a driver.
#
# Every other case is allowed:
#   Turing and newer  -> CUDA-repository branches (590+), which support
#                       current kernels
#   Fermi / Kepler    -> nouveau, which ships in the kernel itself
#   No NVIDIA GPU     -> nothing to protect
#
# Hardware state comes from _ensure_state_detected (HAS_NVIDIA and
# NVIDIA_GPU_DEVICE_ID); _get_nvidia_arch_family is always available because
# utils/state.sh sources gpu/_helpers.sh eagerly, so this works even when the
# user opens Kernel without visiting the GPU menu first.
_check_backports_nvidia_compat() {
    # Hardware may not have been probed yet in this session.
    _ensure_state_detected

    if [ "$(is_backports_enabled)" != "true" ]; then
        _msg "Kernel" "Backports repository is not enabled.\n\nUse option 3 (Configure repositories) to enable backports\nbefore installing the backports kernel."
        return 1
    fi

    if $HAS_NVIDIA; then
        case "$(_get_nvidia_arch_family)" in
        maxwell | pascal | volta)
            _msg_red "Kernel - Backports Not Supported" \
                "Your NVIDIA GPU needs the Debian v550 driver, which does\n\
NOT compile on backports kernels (6.16+/6.19+).\n\n\
Installing this kernel would leave you without a working driver\n\
after reboot.\n\n\
Stay on the standard Debian 13 kernel (6.12 LTS), or keep using\n\
the open-source nouveau driver. No kernel was installed." 16 72
            return 1
            ;;
        esac
    fi

    return 0
}

show_kernel_menu() {
    while true; do
        local items=("stable" "Install linux-image-amd64")
        [ "$DEBIAN_VERSION" = "13" ] && items+=("backports" "Install from backports")
        items+=("rt" "Install linux-image-rt-amd64 (Preempt-RT)")
        items+=("cloud" "Install linux-image-cloud-amd64")
        items+=("back" "Return to main menu")

        local choice
        choice=$(_menu "Kernel Installation" "Select kernel variant:" \
            16 65 5 "${items[@]}")
        [ -z "$choice" ] && break
        clear

        case "$choice" in
        stable) _install_kernel_package "linux-image-amd64" "Stable" "" ;;
        rt) _install_kernel_package "linux-image-rt-amd64" "RT" "" ;;
        cloud) _install_kernel_package "linux-image-cloud-amd64" "Cloud" "" ;;
        backports)
            if _check_backports_nvidia_compat; then
                _install_kernel_package "linux-image-amd64" "Backports" \
                    "-t ${DEBIAN_CODENAME}-backports"
            fi
            ;;
        back) break ;;
        esac
    done
}

_install_kernel_package() {
    # Hardware state is detected on demand; GPU_TYPE drives
    # the NVIDIA DKMS/RT warnings below.
    _ensure_state_detected

    local pkg_base="$1"
    local flavor="$2"
    local bpo_flag="$3"

    if ! apt-cache show "$pkg_base" >/dev/null 2>&1; then
        _msg "Kernel" "Kernel not available for your current version of Debian.\n\nPackage: ${pkg_base}" 10 60
        return
    fi

    if [ "$flavor" = "Backports" ] && [ "$GPU_TYPE" = "nvidia" ]; then
        if ! _confirm "Kernel" "WARNING: Backports kernel changes the kernel version.\nYour NVIDIA driver will need recompilation (DKMS).\n\nProceed?"; then
            echo "Skipping."
            return
        fi
    fi
    if [ "$flavor" = "RT" ] && [ "$GPU_TYPE" = "nvidia" ]; then
        _msg "Kernel — RT" "Note: Ensure your NVIDIA driver supports the RT (Preempt-RT) kernel.\nSome proprietary drivers may not work correctly." 10 60
    fi

    local headers_pkg="${pkg_base/linux-image-/linux-headers-}"
    local ver headers_ver
    if [ -n "$bpo_flag" ]; then
        ver=$(apt-cache madison "$pkg_base" 2>/dev/null | grep "${DEBIAN_CODENAME}-backports" | awk '{print $3}' | head -1 || true)
        headers_ver=$(apt-cache madison "$headers_pkg" 2>/dev/null | grep "${DEBIAN_CODENAME}-backports" | awk '{print $3}' | head -1 || true)
    else
        ver=$(apt-cache show "$pkg_base" 2>/dev/null | sed -n 's/^Version: //p' | grep -v '~bpo' | head -1)
        headers_ver=$(apt-cache show "$headers_pkg" 2>/dev/null | sed -n 's/^Version: //p' | grep -v '~bpo' | head -1)
    fi
    [ -n "$ver" ] && ver=" ($ver)"
    [ -n "$headers_ver" ] && headers_ver=" ($headers_ver)"
    local summary="Install ${flavor} kernel?\n  Image:   ${pkg_base}${ver}\n  Headers: ${headers_pkg}${headers_ver}"
    [ -n "$bpo_flag" ] && summary+="\n  From:    ${DEBIAN_CODENAME^}-backports"

    if ! _confirm "Kernel — ${flavor}" "$summary"; then
        echo "Skipping."
        return
    fi

    _run_cmd "Kernel" "sudo apt install -y ${bpo_flag} ${pkg_base} ${headers_pkg}" \
        "Installing ${flavor} kernel + headers..."

    echo -e "${GREEN}${flavor} kernel installed. Reboot to use it.${NC}"
    _pause
}
