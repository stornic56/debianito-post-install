#!/usr/bin/env bash
# nvidia_manage.sh — NVIDIA management menu: install/change or remove

_nvidia_driver_installed() {
    dpkg -l 2>/dev/null | grep -qE "^ii  (nvidia-driver|nvidia-tesla-470-driver|nvidia-open|nvidia-kernel-dkms|nvidia-kernel-open-dkms|nvidia-open-kernel-dkms)"
}

_nvidia_manage_menu() {
    local choice
    choice=$(_menu "NVIDIA Driver" "Manage NVIDIA Driver" 12 70 4 \
        "1" "Install / Change NVIDIA Driver Version" \
        "2" "Remove NVIDIA Driver and Restore Nouveau")

    [ -z "$choice" ] && {
        echo "Skipping NVIDIA installation."
        return 1
    }

    case "$choice" in
        2)
            _nvidia_remove
            return 1
            ;;
        *) return 0 ;;
    esac
}

_nvidia_remove() {
    if ! _nvidia_driver_installed; then
        echo -e "${YELLOW}NVIDIA driver is not installed on this system.${NC}"
        return 0
    fi

    if ! _confirm "Remove NVIDIA" "This will:\n  - Purge the NVIDIA driver packages\n  - Remove script-generated configs\n  - Remove the CUDA repo sources\n  - Regenerate initramfs\n\nProceed?"; then
        echo "NVIDIA removal cancelled."
        return 0
    fi

    local pkgs="nvidia-driver nvidia-kernel-dkms nvidia-open-kernel-dkms"
    pkgs+=" nvidia-open nvidia-kernel-open-dkms nvidia-tesla-470-driver"
    pkgs+=" nvidia-settings nvidia-vaapi-driver firmware-nvidia-gsp"
    pkgs+=" mesa-vdpau-drivers cuda-keyring"
    # Purge any version-lock package left by a previous branch install;
    # an orphaned pin would keep hijacking APT's resolution.
    pkgs+=" $(dpkg-query -W -f='${binary:Package} ' 'nvidia-driver-pinning-*' 2>/dev/null || true)"

    if ! _run_cmd "NVIDIA Remove" "sudo apt purge -y $pkgs" \
        "Removing NVIDIA driver packages..."; then
        _msg_red "NVIDIA Remove" \
            "Failed to purge the NVIDIA driver packages.\n\nThe driver may still be installed.\nCheck 'apt' output and retry."
        return 1
    fi

    # Best-effort: leftover dependencies are not a removal failure.
    _run_cmd "NVIDIA Remove" "sudo apt autoremove --purge -y" \
        "Cleaning up dependencies..." || true

    echo "Removing script-generated configuration..."
    sudo rm -f /etc/modprobe.d/nvidia-wayland.conf || true
    sudo rm -f /etc/modprobe.d/nvidia-open.conf || true
    sudo rm -f /etc/X11/xorg.conf.d/20-nvidia.conf || true

    echo "Removing NVIDIA repository sources..."
    sudo rm -f /etc/apt/sources.list.d/cuda-*.list || true
    sudo rm -f /etc/apt/sources.list.d/extrepo_nvidia-cuda.sources || true

    echo "Regenerating initramfs..."
    sudo update-initramfs -u || true

    echo -e "${GREEN}NVIDIA driver removed. Please reboot your system.${NC}"
    return 0
}
