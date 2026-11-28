#!/usr/bin/env bash
# =============================================================================
# NetBoot Lab — test-qemu.sh
# Launches a local QEMU/KVM virtual PXE client (UEFI OVMF or Legacy BIOS)
# to verify GRUB2 network boot without needing a physical switch or client PC.
#
# Modes:
#   --mode user   (Default, no root needed) Uses QEMU's built-in SLIRP TFTP
#                 pointed directly at TFTP_DIR to test GRUB2 menu rendering.
#   --mode bridge Attaches VM to a Linux bridge (e.g. br0) connected to the
#                 live dnsmasq DHCP/TFTP server for full end-to-end PXE testing.
#
# Usage:
#   ./scripts/test-qemu.sh [--arch uefi|bios] [--mode user|bridge] [--bridge br0] [--ram 2048]
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"

load_config

ARCH="uefi"
NET_MODE="user"
BRIDGE_NAME="br0"
RAM_MB="2048"
CPUS="2"
HEADLESS=false

usage() {
    cat << EOF
Usage: $0 [OPTIONS]

Options:
  --arch uefi|bios      Client firmware mode (default: uefi)
  --mode user|bridge    Networking mode:
                          user   = QEMU built-in TFTP against TFTP_DIR (no root)
                          bridge = Full live PXE via Linux bridge + dnsmasq
  --bridge <NAME>       Bridge name when using --mode bridge (default: br0)
  --ram <MB>            Guest memory in MB (default: 2048)
  --cpus <N>            Guest vCPUs (default: 2)
  --headless            Run with -nographic (serial console only)
  -h, --help            Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --arch)     ARCH="$2"; shift 2 ;;
        --mode)     NET_MODE="$2"; shift 2 ;;
        --bridge)   BRIDGE_NAME="$2"; shift 2 ;;
        --ram)      RAM_MB="$2"; shift 2 ;;
        --cpus)     CPUS="$2"; shift 2 ;;
        --headless) HEADLESS=true; shift ;;
        -h|--help)  usage; exit 0 ;;
        *)          die "Unknown option: $1" ;;
    esac
done

command -v qemu-system-x86_64 >/dev/null 2>&1 || die "qemu-system-x86_64 not found. Install with: sudo apt install qemu-system-x86 ovmf"

QEMU_ARGS=(
    -m "${RAM_MB}"
    -smp "${CPUS}"
    -boot order=n
    -device "virtio-net-pci,netdev=pxe0"
)

if [[ -r /dev/kvm && -w /dev/kvm ]]; then
    QEMU_ARGS+=(-enable-kvm -cpu host)
    log_ok "KVM hardware acceleration enabled."
else
    log_warn "/dev/kvm unavailable — falling back to TCG software emulation."
fi

if [[ "${ARCH}" == "uefi" ]]; then
    BOOTFILE="grub/x86_64-efi/core.efi"
    OVMF_CODE=""
    for candidate in /usr/share/OVMF/OVMF_CODE_4M.fd /usr/share/OVMF/OVMF_CODE.fd /usr/share/ovmf/OVMF.fd; do
        if [[ -f "${candidate}" ]]; then
            OVMF_CODE="${candidate}"
            break
        fi
    done
    [[ -n "${OVMF_CODE}" ]] || die "OVMF UEFI firmware not found. Install with: sudo apt install ovmf"
    QEMU_ARGS+=(-drive "if=pflash,format=raw,readonly=on,file=${OVMF_CODE}")
    log_info "Firmware: UEFI (${OVMF_CODE}) -> ${BOOTFILE}"
elif [[ "${ARCH}" == "bios" ]]; then
    BOOTFILE="grub/i386-pc/core.0"
    log_info "Firmware: Legacy BIOS -> ${BOOTFILE}"
else
    die "Invalid --arch '${ARCH}'. Expected 'uefi' or 'bios'."
fi

if [[ "${NET_MODE}" == "user" ]]; then
    [[ -f "${TFTP_DIR}/${BOOTFILE}" ]] || die "Bootfile missing: ${TFTP_DIR}/${BOOTFILE}. Run install.sh first."
    QEMU_ARGS+=(-netdev "user,id=pxe0,tftp=${TFTP_DIR},bootfile=${BOOTFILE}")
    log_info "Network: QEMU user-net TFTP root=${TFTP_DIR}"
elif [[ "${NET_MODE}" == "bridge" ]]; then
    QEMU_ARGS+=(-netdev "bridge,id=pxe0,br=${BRIDGE_NAME}")
    log_info "Network: Bridge '${BRIDGE_NAME}' (live dnsmasq DHCP/TFTP test)"
else
    die "Invalid --mode '${NET_MODE}'. Expected 'user' or 'bridge'."
fi

if [[ "${HEADLESS}" == true ]]; then
    QEMU_ARGS+=(-nographic)
fi

log_info "Launching QEMU PXE test client..."
exec qemu-system-x86_64 "${QEMU_ARGS[@]}"
