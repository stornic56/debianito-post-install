#!/usr/bin/env bash
# kernel.bats — gate protecting pre-Turing NVIDIA GPUs from backports kernels.
#
# Maxwell, Pascal and Volta need the Debian v550 proprietary module, which
# does not build on 6.16+/6.19+ kernels (Debian bug #1143204). Installing a
# backports kernel on those GPUs would leave the machine without a driver.
# Every other case must stay allowed.
#
# Tests drive _check_backports_nvidia_compat() directly. They never call
# show_kernel_menu(), so no whiptail, no stdin read and no infinite loop.

load test_helper.bash

setup() {
    mock_reset
    load_utils
    # shellcheck source=/dev/null
    source "${TEST_PROJECT_ROOT}/modules/kernel.sh"

    DEBIAN_VERSION=13
    DEBIAN_CODENAME=trixie

    # Hermetic defaults: no hardware probing, no dialogs, repo enabled.
    _ensure_state_detected() { :; }
    _msg() { :; }
    _msg_red() { printf 'RED:%s\n' "$1"; }
    _pause() { :; }
    is_backports_enabled() { echo "true"; }
    _install_kernel_package() { printf 'INSTALL:%s\n' "$1"; }
}

# ── blocked group: Maxwell / Pascal / Volta ──────────────────────────
@test "backports kernel is blocked on Maxwell" {
    HAS_NVIDIA=true
    NVIDIA_GPU_DEVICE_ID="13C0"

    run _check_backports_nvidia_compat
    [ "$status" -ne 0 ]
}

@test "backports kernel is blocked on Pascal" {
    HAS_NVIDIA=true
    NVIDIA_GPU_DEVICE_ID="15F0"

    run _check_backports_nvidia_compat
    [ "$status" -ne 0 ]
}

@test "backports kernel is blocked on Volta" {
    HAS_NVIDIA=true
    NVIDIA_GPU_DEVICE_ID="1B80"

    run _check_backports_nvidia_compat
    [ "$status" -ne 0 ]
}

@test "blocking dialog never installs anything" {
    HAS_NVIDIA=true
    NVIDIA_GPU_DEVICE_ID="15F0" # Pascal

    run _check_backports_nvidia_compat

    [ "$status" -ne 0 ]
    [[ "$output" == *"RED:"* ]]
    [[ "$output" != *"INSTALL:"* ]]
}

# ── allowed group: Turing and newer ──────────────────────────────────
@test "backports kernel is allowed on Turing" {
    HAS_NVIDIA=true
    NVIDIA_GPU_DEVICE_ID="1E04"

    run _check_backports_nvidia_compat
    [ "$status" -eq 0 ]
}

@test "backports kernel is allowed on Ampere, Ada and Blackwell" {
    HAS_NVIDIA=true
    local id
    for id in 2204 2684 2B85; do
        NVIDIA_GPU_DEVICE_ID="$id"
        run _check_backports_nvidia_compat
        [ "$status" -eq 0 ]
    done
}

# ── allowed group: legacy GPUs run nouveau ───────────────────────────
@test "backports kernel is allowed on Fermi and Kepler (nouveau)" {
    HAS_NVIDIA=true

    NVIDIA_GPU_DEVICE_ID="0FC6" # Kepler
    run _check_backports_nvidia_compat
    [ "$status" -eq 0 ]

    NVIDIA_GPU_DEVICE_ID="06C0" # Fermi
    run _check_backports_nvidia_compat
    [ "$status" -eq 0 ]
}

# ── no NVIDIA hardware at all ────────────────────────────────────────
@test "backports kernel is allowed without an NVIDIA GPU" {
    HAS_NVIDIA=false
    NVIDIA_GPU_DEVICE_ID=""

    run _check_backports_nvidia_compat
    [ "$status" -eq 0 ]
}

# ── backports repository disabled ────────────────────────────────────
@test "backports entry refuses when the repository is not enabled" {
    HAS_NVIDIA=false
    is_backports_enabled() { echo "false"; }

    run _check_backports_nvidia_compat

    [ "$status" -ne 0 ]
    [[ "$output" != *"INSTALL:"* ]]
}

# ── lazy-loading independence ────────────────────────────────────────
# The user may open Kernel without ever visiting the GPU menu. The gate must
# work with only utils (which sources gpu/_helpers.sh) loaded, never gpu.sh.
@test "the gate works loaded only through utils, without gpu.sh" {
    local script
    script=$(cat <<EOF2
        set -euo pipefail
        MODULES_DIR="${TEST_PROJECT_ROOT}/modules"
        source "\${MODULES_DIR}/utils.sh"
        if declare -f _install_nvidia_stack >/dev/null 2>&1; then
            echo "GPU_MODULE_LOADED"
            exit 1
        fi
        source "\${MODULES_DIR}/kernel.sh"
        HAS_NVIDIA=true
        NVIDIA_GPU_DEVICE_ID="13C0"
        _ensure_state_detected() { :; }
        _msg() { :; }
        _msg_red() { echo "RED"; }
        is_backports_enabled() { echo "true"; }
        if _check_backports_nvidia_compat; then echo "ALLOWED"; else echo "BLOCKED"; fi
EOF2
    )

    run bash -c "$script"

    [ "$status" -eq 0 ]
    [[ "$output" == *"BLOCKED"* ]]
    [[ "$output" != *"GPU_MODULE_LOADED"* ]]
}
