#!/usr/bin/env bash
# gpu.bats — behavioural coverage for the NVIDIA subsystem.
#
# Detection (PCI id → architecture family), backports-kernel probe, the
# uninstall contract, and the explicit-version requirement of the CUDA-repo
# installer. Everything runs against mocks: the host's /etc is never touched.

load test_helper.bash

setup() {
    mock_reset
    load_utils
    # shellcheck source=/dev/null
    source "${TEST_PROJECT_ROOT}/modules/gpu/_helpers.sh"
    # shellcheck source=/dev/null
    source "${TEST_PROJECT_ROOT}/modules/gpu/nvidia.sh"
    # shellcheck source=/dev/null
    source "${TEST_PROJECT_ROOT}/modules/gpu/nvidia_manage.sh"

    DEBIAN_VERSION=13
    DEBIAN_CODENAME=trixie

    # dpkg-query is not part of the shared mock set; provide it so the
    # pinning lookups in nvidia.sh / nvidia_manage.sh stay hermetic.
    # shellcheck disable=SC2317
    dpkg-query() {
        printf '%s' "${MOCK_DPKG_QUERY_OUTPUT:-}"
        return "${MOCK_DPKG_QUERY_RC:-0}"
    }
    MOCK_DPKG_QUERY_OUTPUT=""
    MOCK_DPKG_QUERY_RC=0
}

# ── 1. PCI id → architecture family ──────────────────────────────────
@test "_get_nvidia_arch_family maps Fermi device ids" {
    NVIDIA_GPU_DEVICE_ID="06C0"
    [ "$(_get_nvidia_arch_family)" = "fermi" ]
}

@test "_get_nvidia_arch_family separates Kepler from Fermi" {
    NVIDIA_GPU_DEVICE_ID="0FC6"
    [ "$(_get_nvidia_arch_family)" = "kepler" ]
}

@test "_get_nvidia_arch_family maps Maxwell device ids" {
    NVIDIA_GPU_DEVICE_ID="13C0"
    [ "$(_get_nvidia_arch_family)" = "maxwell" ]
}

@test "_get_nvidia_arch_family maps Pascal device ids" {
    NVIDIA_GPU_DEVICE_ID="15F0"
    [ "$(_get_nvidia_arch_family)" = "pascal" ]
}

@test "_get_nvidia_arch_family maps Turing device ids" {
    NVIDIA_GPU_DEVICE_ID="1E04"
    [ "$(_get_nvidia_arch_family)" = "turing" ]
}

@test "_get_nvidia_arch_family maps Ampere device ids" {
    NVIDIA_GPU_DEVICE_ID="2204"
    [ "$(_get_nvidia_arch_family)" = "ampere" ]
}

@test "_get_nvidia_arch_family maps Hopper device ids" {
    NVIDIA_GPU_DEVICE_ID="2330"
    [ "$(_get_nvidia_arch_family)" = "hopper" ]
}

@test "_get_nvidia_arch_family maps Ada device ids" {
    NVIDIA_GPU_DEVICE_ID="2684"
    [ "$(_get_nvidia_arch_family)" = "ada" ]
}

@test "_get_nvidia_arch_family maps Blackwell device ids" {
    NVIDIA_GPU_DEVICE_ID="2B85"
    [ "$(_get_nvidia_arch_family)" = "blackwell" ]
}

@test "_get_nvidia_arch_family returns unknown for an empty or foreign id" {
    NVIDIA_GPU_DEVICE_ID=""
    [ "$(_get_nvidia_arch_family)" = "unknown" ]
    NVIDIA_GPU_DEVICE_ID="9999"
    [ "$(_get_nvidia_arch_family)" = "unknown" ]
}

# Volta shares the classic-driver policy with Pascal, and the family map
# groups it there; gpu.sh still has a "volta" branch, so this documents
# the current (unequal) behaviour rather than asserting intent.
@test "_get_nvidia_arch_family reports Volta ids as pascal today" {
    NVIDIA_GPU_DEVICE_ID="1B80"
    [ "$(_get_nvidia_arch_family)" = "pascal" ]
}

# ── 2. backports kernel probe ────────────────────────────────────────
@test "is_backports_kernel detects a +bpo kernel" {
    # shellcheck disable=SC2317
    uname() { echo "6.12.9+bpo-amd64"; }

    [ "$(is_backports_kernel)" = "true" ]
}

@test "is_backports_kernel rejects a standard kernel" {
    # shellcheck disable=SC2317
    uname() { echo "6.12.9-amd64"; }

    [ "$(is_backports_kernel)" = "false" ]
}

# ── 3. uninstall: a failed purge must not look successful ────────────
@test "_nvidia_remove returns non-zero and never claims success on purge failure" {
    _nvidia_driver_installed() { return 0; }
    _confirm() { return 0; }
    MOCK_APT_RC=100
    export MOCK_APT_RC

    # _msg_red renders through whiptail; capture the dialog text.
    _msg_red() { printf 'MSG_RED: %s\n' "$2"; }

    run _nvidia_remove

    [ "$status" -ne 0 ]
    [[ "$output" != *"driver removed"* ]]
    [[ "$output" == *"MSG_RED:"* ]]
    [[ "$output" == *"Failed to purge"* ]]
}

# ── 4. uninstall: success path cleans packages and files ─────────────
@test "_nvidia_remove purges packages and repo files on success" {
    _nvidia_driver_installed() { return 0; }
    _confirm() { return 0; }
    MOCK_DPKG_QUERY_OUTPUT="nvidia-driver-pinning-595 "
    MOCK_APT_RC=0
    export MOCK_APT_RC MOCK_DPKG_QUERY_OUTPUT

    # Root filesystem calls are captured, not executed.
    # shellcheck disable=SC2317
    sudo() {
        printf 'sudo %s\n' "$*" >>"$MOCK_SUDO_LOG"
        case "$*" in
            apt\ *) "$@" ;;
            *) return 0 ;;
        esac
    }
    export -f sudo 2>/dev/null || true

    run _nvidia_remove

    [ "$status" -eq 0 ]
    [[ "$output" == *"driver removed"* ]]
    # package list includes the pinning lock and cuda-keyring
    grep -q 'apt purge' "$MOCK_APT_LOG"
    grep -q 'nvidia-driver-pinning-595' "$MOCK_APT_LOG"
    grep -q 'cuda-keyring' "$MOCK_APT_LOG"
    # repository sources are removed
    grep -q 'cuda-\*.list' "$MOCK_SUDO_LOG"
    grep -q 'extrepo_nvidia-cuda.sources' "$MOCK_SUDO_LOG"
}

@test "_nvidia_remove no longer touches the dead block-nvidia preferences file" {
    _nvidia_driver_installed() { return 0; }
    _confirm() { return 0; }
    MOCK_APT_RC=0
    export MOCK_APT_RC

    # shellcheck disable=SC2317
    sudo() {
        printf 'sudo %s\n' "$*" >>"$MOCK_SUDO_LOG"
        case "$*" in
            apt\ *) "$@" ;;
            *) return 0 ;;
        esac
    }

    run _nvidia_remove

    [ "$status" -eq 0 ]
    ! grep -q 'block-nvidia' "$MOCK_SUDO_LOG"
}

# ── 5. CUDA repo installer requires an explicit branch ───────────────
@test "_install_nvidia_cuda_repo fails loudly when no version is given" {
    _msg_red() { printf 'MSG_RED: %s\n' "$2"; }

    run _install_nvidia_cuda_repo

    [ "$status" -ne 0 ]
    [[ "$output" == *"No driver branch was selected"* ]]
}

@test "_install_nvidia_cuda_repo accepts an explicit version" {
    # Stub the whole downstream flow: we only assert the branch is honoured.
    _confirm_custom() { return 0; }
    _enable_cuda_repo() { return 0; }
    _run_cmd() { return 0; }
    _verify_nvidia_dkms_build() { return 0; }

    run _install_nvidia_cuda_repo 610

    [ "$status" -eq 0 ]
    [[ "$output" == *"v610"* ]]
}

@test "_install_nvidia_cuda_repo purges a previous pinning lock first" {
    _confirm_custom() { return 0; }
    _enable_cuda_repo() { return 0; }
    _verify_nvidia_dkms_build() { return 0; }
    MOCK_DPKG_QUERY_OUTPUT="nvidia-driver-pinning-595 "
    export MOCK_DPKG_QUERY_OUTPUT

    # Record what _run_cmd is asked to execute, and succeed.
    _run_cmd() {
        printf '%s\n' "$2" >>"$BATS_TMPDIR/run_cmd_calls.log"
        return 0
    }
    : >"$BATS_TMPDIR/run_cmd_calls.log"

    run _install_nvidia_cuda_repo 610

    [ "$status" -eq 0 ]
    grep -q 'apt purge -y nvidia-driver-pinning-595' "$BATS_TMPDIR/run_cmd_calls.log"
    grep -q 'apt install -y nvidia-driver-pinning-610' "$BATS_TMPDIR/run_cmd_calls.log"
}

# ── 6. the family map survives being sourced from a function ─────────
# Guards the regression fixed in _helpers.sh: with `declare -A` the array
# was function-scoped, so sourcing _helpers.sh from _load_module() (or from
# this suite's setup) left lookups falling back to indexed semantics and
# hex prefixes such as 2B/1E/1B resolving to unknown.
@test "NVIDIA_FAMILY_MAP stays global when _helpers.sh is sourced inside a function" {
    local script
    script=$(cat <<EOF2
        set -euo pipefail
        load_helpers_from_function() {
            source "${TEST_PROJECT_ROOT}/modules/gpu/_helpers.sh"
        }
        load_helpers_from_function
        # If the array had been discarded, this lookup would print an
        # arithmetic error instead of "blackwell".
        NVIDIA_GPU_DEVICE_ID="2B85"
        echo "family=\$(_get_nvidia_arch_family)"
        declare -p NVIDIA_FAMILY_MAP >/dev/null 2>&1 && echo "global=yes"
EOF2
    )

    run bash -c "$script"

    [ "$status" -eq 0 ]
    [[ "$output" == *"family=blackwell"* ]]
    [[ "$output" == *"global=yes"* ]]
    [[ "$output" != *"value too large"* ]]
    [[ "$output" != *"valor demasiado grande"* ]]
}
