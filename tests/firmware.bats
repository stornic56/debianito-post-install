#!/usr/bin/env bash
# firmware.bats — regression tests for _detect_firmware_needs().
#
# The function builds an associative array keyed by the package name it
# maps each PCI/USB device to. A device with an unknown vendor (virtio-net
# in VMs, for example) used to leave `pkg` unset and abort the run under
# `set -u` with "pkg: unbound variable". These tests run the real function
# with `set -u` enabled, as the entry point does.

load test_helper.bash

setup() {
    mock_reset
    load_utils
    # shellcheck source=/dev/null
    source "${TEST_PROJECT_ROOT}/modules/firmware.sh"

    PCI_NET_DEVS=()
    USB_WIFI_DEVS=()
    PCI_BT_DEVS=()
    USB_BT_DEVS=()
}

# ── clean VM: only an unknown vendor ────────────────────────────────
@test "_detect_firmware_needs survives a VM with only virtio-net under set -u" {
    PCI_NET_DEVS=("00:03.0 Ethernet controller [0200]: Red Hat, Inc. Virtio 1.0 network device [1af4:1041] (rev 01)")

    run bash -c '
        set -u
        source "'"$TEST_PROJECT_ROOT"'/tests/test_helper.bash" >/dev/null 2>&1 || true
        MODULES_DIR="'"$TEST_PROJECT_ROOT"'/modules"
        source "$MODULES_DIR/firmware.sh"
        PCI_NET_DEVS=("00:03.0 Ethernet controller [0200]: Red Hat, Inc. Virtio 1.0 network device [1af4:1041] (rev 01)")
        USB_WIFI_DEVS=()
        _detect_firmware_needs
        echo "PKGS=${#_DETECTED_FW_PKGS[@]}"
    '

    [ "$status" -eq 0 ]
    [[ "$output" == *"PKGS=0"* ]]
    [[ "$output" != *"unbound variable"* ]]
    [[ "$output" != *"variable sin asignar"* ]]
}

# ── mixed devices: no carry-over between iterations ─────────────────
@test "an unknown-vendor device does not inherit the previous device package" {
    PCI_NET_DEVS=(
        "00:1f.6 Ethernet controller [0200]: Intel Corporation Ethernet Connection [8086:15bc] (rev 10)"
        "00:03.0 Ethernet controller [0200]: Red Hat, Inc. Virtio 1.0 network device [1af4:1041] (rev 01)"
    )

    run bash -c '
        set -u
        MODULES_DIR="'"$TEST_PROJECT_ROOT"'/modules"
        source "$MODULES_DIR/firmware.sh"
        PCI_NET_DEVS=(
            "00:1f.6 Ethernet controller [0200]: Intel Corporation Ethernet Connection [8086:15bc] (rev 10)"
            "00:03.0 Ethernet controller [0200]: Red Hat, Inc. Virtio 1.0 network device [1af4:1041] (rev 01)"
        )
        USB_WIFI_DEVS=()
        _detect_firmware_needs
        printf "COUNT=%s\n" "${#_DETECTED_FW_PKGS[@]}"
        printf "PKGS=%s\n" "${_DETECTED_FW_PKGS[*]}"
    '

    [ "$status" -eq 0 ]
    [[ "$output" == *"COUNT=1"* ]]
    [[ "$output" == *"PKGS=firmware-intel-misc"* ]]
    [[ "$output" != *"unbound variable"* ]]
}

# ── a known vendor still maps to its package ────────────────────────
@test "a known vendor still maps to its firmware package" {
    PCI_NET_DEVS=("01:00.0 Network controller [0280]: Intel Corporation Wireless 8265 [8086:24fd] (rev 78)")

    run bash -c '
        set -u
        MODULES_DIR="'"$TEST_PROJECT_ROOT"'/modules"
        source "$MODULES_DIR/firmware.sh"
        PCI_NET_DEVS=("01:00.0 Network controller [0280]: Intel Corporation Wireless 8265 [8086:24fd] (rev 78)")
        USB_WIFI_DEVS=()
        _detect_firmware_needs
        printf "PKGS=%s\n" "${_DETECTED_FW_PKGS[*]}"
    '

    [ "$status" -eq 0 ]
    [[ "$output" == *"firmware-iwlwifi"* ]]
}

# ── a device line without any vendor id is skipped safely ───────────
@test "a device line without a vendor id is skipped without error" {
    PCI_NET_DEVS=("00:00.0 Ethernet controller [0200]: Unknown Device (rev 01)")

    run bash -c '
        set -u
        MODULES_DIR="'"$TEST_PROJECT_ROOT"'/modules"
        source "$MODULES_DIR/firmware.sh"
        PCI_NET_DEVS=("00:00.0 Ethernet controller [0200]: Unknown Device (rev 01)")
        USB_WIFI_DEVS=()
        _detect_firmware_needs
        printf "COUNT=%s\n" "${#_DETECTED_FW_PKGS[@]}"
    '

    [ "$status" -eq 0 ]
    [[ "$output" == *"COUNT=0"* ]]
}
