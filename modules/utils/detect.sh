# shellcheck shell=bash
# modules/utils/detect.sh — Hardware/OS detection: CPU, RAM, kernel, LSPCI, GPU, network, display, storage, audio.
# Sourced by modules/utils.sh (aggregator); not executed directly.


# ─────────────────────────────────────────────────────────────
# Detection results. Owned here: every variable below is assigned by a
# detect_*() function in this file and read by other modules, so the
# `export` is what keeps them visible across the aggregator.
# ─────────────────────────────────────────────────────────────

export CPU_SUMMARY=""
export RAM_SUMMARY=""
export GPU_TYPE=""
export GPU_DESC=""
export GPU_VERSION=""
export INTEL_GPU_DEVICE_ID=""
export NVIDIA_GPU_DEVICE_ID=""
export HAS_NVIDIA=false
export HAS_AMD=false
export HAS_INTEL=false
export HAS_AMD_LEGACY_GCN=false
export KERNEL_VERSION=""
export DISPLAY_SERVER="unknown"
export STORAGE_SUMMARY=""
export WIFI_CHIPSET=""
export DESKTOP_ENV=""
export AUDIO_SERVER=""

# Cached `lspci -nn` output for the whole session
# (populated once via _init_lspci_cache).
LSPCI_OUTPUT=""

# ----------------------------------
# Debian version lifecycle helpers
# ----------------------------------
# Single source of truth for the release window where backports still exist.
# Plain assignment (not readonly) so the aggregator can be sourced more than
# once (BATS setup does exactly that) without "readonly variable" errors.
# When Debian 14 is supported this becomes (13 14); when trixie-backports
# reaches EOL it becomes (14).
BACKPORTS_SUPPORTED_VERSIONS=(13)

# True when the running Debian release still has a live backports archive.
# Deliberately exact-match: an unknown/future version (testing, sid, empty)
# is not offered backports until it is added to the list above.
backports_supported() {
    local ver="${DEBIAN_VERSION:-}"
    [ -n "$ver" ] || return 1
    local v
    for v in "${BACKPORTS_SUPPORTED_VERSIONS[@]}"; do
        [ "$ver" = "$v" ] && return 0
    done
    return 1
}

# True when DEBIAN_VERSION is a number greater than or equal to min_version.
# Used for capabilities/packages that exist on all newer releases (the
# "Debian 12+" style checks). Non-numeric versions (testing, sid, empty)
# answer 1: they are not a known release number.
_debian_at_least() {
    local min="${1:-}"
    local ver="${DEBIAN_VERSION:-}"
    case "$min" in
    '' | *[!0-9]*) return 1 ;;
    esac
    case "$ver" in
    '' | *[!0-9]*) return 1 ;;
    esac
    [ "$ver" -ge "$min" ]
}

# ----------------------------------
# CPU and RAM info (cosmetic)
# ----------------------------------
detect_cpu_ram() {
    CPU_SUMMARY=$(grep -m1 'model name' /proc/cpuinfo | sed 's/.*: //' || true)
    RAM_KB=$(grep MemTotal /proc/meminfo 2>/dev/null | awk '{print $2}') || RAM_KB=0
    # BH-001: If /proc/meminfo is unavailable or grep finds no MemTotal,
    # RAM_KB would be empty under set -u. Assign 0 as safe default.
    [ -z "$RAM_KB" ] && RAM_KB=0
    RAM_GB=$(awk -v kb="$RAM_KB" 'BEGIN { printf "%.2f", kb / 1048576 }')
    RAM_SUMMARY="${RAM_GB} GB"
}

# ----------------------------------
# Check if running backports kernel
# ----------------------------------
is_backports_kernel() {
    local kver
    kver=$(uname -r)
    if echo "$kver" | grep -q 'bpo'; then
        echo true
    else
        echo false
    fi
}

# ----------------------------------
# Kernel version
# ----------------------------------
detect_kernel() {
    KERNEL_VERSION=$(uname -r)
}

# ----------------------------------
# lspci output cache
# ----------------------------------
# Populates LSPCI_OUTPUT once per session. `lspci -nn` includes the textual PCI
# class (VGA/3D/Ethernet/Network/Bluetooth controller) and the device IDs
# (e.g. 14e4:), so a single capture covers every grep used across modules.
_init_lspci_cache() {
    [ -n "${LSPCI_OUTPUT:-}" ] && return
    LSPCI_OUTPUT=$(timeout 2 lspci -nn 2>/dev/null || true)
}
_lspci_desc() {
    # Strip the "bus domain] device ID" and "(rev XX)" fields,
    # keeping the human-readable device name.
    echo "$1" | sed -E 's/^.*\]: //; s/ \[[0-9a-fA-F]{4}:[0-9a-fA-F]{4}\]//; s/ \(rev [0-9a-fA-F]+\)//'
}

# GPU detection
# ----------------------------------
detect_gpu() {
    local gpu_lines
    gpu_lines=$(echo "$LSPCI_OUTPUT" | grep -E "VGA|3D") || true
    if [ -z "$gpu_lines" ]; then
        GPU_TYPE="unknown"
        GPU_DESC="No GPU detected"
        return
    fi

    local has_nvidia=false has_amd=false has_intel=false
    HAS_AMD_LEGACY_GCN=false
    local desc_lines="" nvidia_dev_id="" intel_dev_id=""

    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -z "$line" ]] && continue
        local desc
        desc=$(echo "$line" | sed -E 's/.*: //; s/ *\(rev.*//')
        [ -n "$desc_lines" ] && desc_lines+=" + "
        desc_lines+="$desc"

        if echo "$line" | grep -qiE '\[10de:'; then
            has_nvidia=true
            [ -z "$nvidia_dev_id" ] && nvidia_dev_id=$(echo "$line" | grep -oP '10de:\K[0-9a-fA-F]+' | head -n1 || true)
        elif echo "$line" | grep -qiE '\[1002:'; then
            has_amd=true
            HAS_AMD_LEGACY_GCN=$(is_amd_legacy_gcn)
        elif echo "$line" | grep -qiE '\[8086:'; then
            has_intel=true
            [ -z "$intel_dev_id" ] && intel_dev_id=$(echo "$line" | grep -oP '8086:\K[0-9a-fA-F]+' | head -n1 || true)
        fi
    done <<<"$gpu_lines"

    GPU_DESC="$desc_lines"
    HAS_NVIDIA=$has_nvidia
    HAS_AMD=$has_amd
    HAS_INTEL=$has_intel

    if $has_nvidia; then
        GPU_TYPE="nvidia"
        [ -n "$nvidia_dev_id" ] && NVIDIA_GPU_DEVICE_ID="$nvidia_dev_id"
    elif $has_amd; then
        GPU_TYPE="amd"
    elif $has_intel; then
        GPU_TYPE="intel"
        if [ -n "$intel_dev_id" ]; then
            INTEL_GPU_DEVICE_ID="0x${intel_dev_id,,}"
        fi
    else
        GPU_TYPE="unknown"
    fi

    if [ "$GPU_TYPE" = "nvidia" ]; then
        local nv_ver
        nv_ver=$(timeout 3 nvidia-smi --query-gpu=driver_version --format=csv,noheader 2>/dev/null | head -1) || true
        if [ -z "$nv_ver" ]; then
            nv_ver=$(_get_installed_version "nvidia-driver" | sed 's/-.*//') || true
        fi
        [ -n "$nv_ver" ] && GPU_VERSION="NVIDIA $nv_ver"
    fi

    if [ -z "$GPU_VERSION" ]; then
        local mesa_ver
        mesa_ver=$(_get_installed_version "libgl1-mesa-dri" | sed 's/-.*//' || true)
        [ -n "$mesa_ver" ] && GPU_VERSION="Mesa $mesa_ver"
    fi
}

get_gpu_summary() {
    if [ -n "$GPU_DESC" ]; then
        echo "$GPU_DESC"
    else
        echo "Unknown/Rare"
    fi
}

detect_network() {
    # BH-013: Reset all network arrays at the start.
    # Without this, if detect_network() is called more than once (e.g. from
    # refresh_system_state()), the arrays ETH_NAMES, WIFI_NAMES, etc. would
    # accumulate duplicates instead of being reset, causing incorrect data.
    ETH_NAMES=()
    ETH_STATES=()
    ETH_IPS=()
    ETH_DESCS=()
    WIFI_NAMES=()
    WIFI_STATES=()
    WIFI_IPS=()
    WIFI_SSIDS=()
    WIFI_DESCS=()

    local eth_line
    eth_line=$(echo "$LSPCI_OUTPUT" | grep -i 'Ethernet controller' | head -n1) || true
    if [ -n "$eth_line" ]; then
        ETH_DESC=$(_lspci_desc "$eth_line")
    fi

    local wifi_line
    # Layer 1: grep by PCI class description text
    wifi_line=$(echo "$LSPCI_OUTPUT" | grep -iE 'network controller|wireless|wi-fi|wlan|802\.11' | head -n1) || true
    # Layer 2: grep by exact PCI class code 0x0280 (Network controller)
    if [ -z "$wifi_line" ]; then
        wifi_line=$(echo "$LSPCI_OUTPUT" | grep -i 'network controller' | head -n1) || true
    fi
    # Layer 3: Broadcom vendor ID fallback (14e4)
    if [ -z "$wifi_line" ]; then
        wifi_line=$(echo "$LSPCI_OUTPUT" | grep -i '14e4:' | head -n1) || true
    fi
    if [ -n "$wifi_line" ]; then
        WIFI_CHIPSET="$wifi_line"
        WIFI_DESC=$(_lspci_desc "$wifi_line")
    fi
    # Layer 4: USB WiFi adapter (no PCI device)
    if [ -z "$wifi_line" ] && command -v lsusb &>/dev/null; then
        local usb_wifi
        usb_wifi=$(lsusb 2>/dev/null | grep -iE 'wireless|wifi|wlan|802\.11' | head -n1) || true
        if [ -n "$usb_wifi" ]; then
            WIFI_CHIPSET="$usb_wifi"
            WIFI_DESC=$(echo "$usb_wifi" | sed 's/^.*ID //')
        fi
    fi

    # ── Safeguard: if ip is not installed, skip runtime parsing ──
    if ! command -v ip &>/dev/null; then
        return
    fi

    local iface state ip4 ssid

    while IFS= read -r line; do
        iface=$(echo "$line" | awk -F': ' '{print $2}' | sed 's/@.*//')
        state=$(echo "$line" | awk '{print $9}')
        case "$iface" in
        eth* | enp* | ens* | enx* | eno*)
            ip4=$(timeout 1 ip -4 -o addr show "$iface" 2>/dev/null | awk '{print $4}')
            ETH_NAMES+=("$iface")
            ETH_STATES+=("$state")
            ETH_IPS+=("${ip4:-}")
            ETH_DESCS+=("${ETH_DESC:-}")
            ;;
        wl*)
            ip4=$(timeout 1 ip -4 -o addr show "$iface" 2>/dev/null | awk '{print $4}')
            ssid=""
            [ "$state" = "UP" ] && ssid=$(timeout 1 iwgetid -r "$iface" 2>/dev/null || true)
            WIFI_NAMES+=("$iface")
            WIFI_STATES+=("$state")
            WIFI_IPS+=("${ip4:-}")
            WIFI_SSIDS+=("${ssid:-}")
            WIFI_DESCS+=("${WIFI_DESC:-}")
            ;;
        esac
    done < <(timeout 2 ip -o link show 2>/dev/null)
}

# ---------------------------------------
# Display Server detection (Wayland / X11 / tty)
# ---------------------------------------
detect_displayserver() {
    local st="${XDG_SESSION_TYPE:-}"
    case "$st" in
    wayland) DISPLAY_SERVER="Wayland" ;;
    x11) DISPLAY_SERVER="X11" ;;
    tty) DISPLAY_SERVER="none (tty)" ;;
    *)
        if [ -n "${WAYLAND_DISPLAY:-}" ]; then
            DISPLAY_SERVER="Wayland"
        elif [ -n "${DISPLAY:-}" ]; then
            DISPLAY_SERVER="X11"
        else
            DISPLAY_SERVER="unknown"
        fi
        ;;
    esac
}

# ---------------------------------------
# Storage summary via lsblk (NVMe / SSD / HDD / USB-SD)
# ---------------------------------------
detect_storage() {
    local parts=()
    local name size rota type rm

    while read -r name size rota type; do
        [ "$name" = "NAME" ] && continue
        echo "$name" | grep -q "zram" && continue
        [ "$type" = "loop" ] || [ "$type" = "rom" ] && continue

        if echo "$name" | grep -q "nvme"; then
            type="NVMe"
        elif [ "$rota" = "1" ]; then
            type="HDD"
        else
            rm=$(timeout 2 cat /sys/block/"$name"/removable 2>/dev/null || echo 0)
            if [ "$rm" = "1" ]; then
                type="USB/SD"
            else
                type="SSD"
            fi
        fi
        parts+=("${size} ${type}")
    done < <(timeout 2 lsblk -d -o NAME,SIZE,ROTA,TYPE -e 7,11 2>/dev/null || true)

    if [ ${#parts[@]} -eq 0 ]; then
        STORAGE_SUMMARY="No disks detected"
        return
    fi

    local result=""
    local p
    for p in "${parts[@]}"; do
        [ -n "$result" ] && result+=" + "
        result+="$p"
    done
    STORAGE_SUMMARY="$result"
}

# ---------------------------------------
# Desktop environment detection
# ---------------------------------------
detect_desktop_environment() {
    case "${XDG_CURRENT_DESKTOP:-}" in
    *GNOME*) DESKTOP_ENV="gnome" ;;
    *KDE*) DESKTOP_ENV="kde" ;;
    *XFCE*) DESKTOP_ENV="xfce" ;;
    *) DESKTOP_ENV="other" ;;
    esac
}

# ---------------------------------------
# Audio server detection (PipeWire / PulseAudio)
# ---------------------------------------
detect_audio_server() {
    if command -v pw-cli &>/dev/null && timeout 2 pw-cli info &>/dev/null 2>&1; then
        AUDIO_SERVER="pipewire"
    elif command -v pactl &>/dev/null; then
        AUDIO_SERVER="pulseaudio"
    else
        AUDIO_SERVER="none"
    fi
}

# ---------------------------------------
# Intel HD Graphics generation detection
# ---------------------------------------
# Returns "gen7-" if Device ID < 0x1600, else "gen8+"
get_intel_generation() {
    if [ -z "$INTEL_GPU_DEVICE_ID" ]; then
        # fallback: assume gen8+
        echo "gen8+"
        return
    fi
    local dev_int
    dev_int=$(printf "%d" "$INTEL_GPU_DEVICE_ID")
    if [ "$dev_int" -lt 5632 ]; then # 0x1600 = 5632
        echo "gen7-"
    else
        echo "gen8+"
    fi
}
