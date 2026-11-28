#!/usr/bin/env bash
# =============================================================================
# NetBoot Lab — remove-iso.sh
# Cleanly removes a distribution from TFTP, Apache HTTP, NFS (/etc/exports &
# /etc/fstab), Autoinstall, modular GRUB2 menu, and dashboard metadata.
#
# Usage: sudo ./scripts/remove-iso.sh <DISTRO_NAME> [--keep-autoinstall] [--yes]
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"

usage() {
    cat << EOF
Usage: sudo $0 <DISTRO_NAME> [OPTIONS]

Options:
  --keep-autoinstall   Keep autoinstall user-data directory (only backs up by default)
  -y, --yes            Skip interactive confirmation prompt
  -h, --help           Show this help message
EOF
}

DISTRO=""
KEEP_AUTO=false
ASSUME_YES=false

while [[ $# -gt 0 ]]; do
    case "$1" in
        --keep-autoinstall)
            KEEP_AUTO=true
            shift
            ;;
        -y|--yes)
            ASSUME_YES=true
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        -*)
            die "Unknown option: $1"
            ;;
        *)
            if [[ -z "${DISTRO}" ]]; then
                DISTRO="$1"
            else
                die "Unexpected argument: $1"
            fi
            shift
            ;;
    esac
done

require_root
load_config

if [[ -z "${DISTRO}" ]]; then
    usage
    echo ""
    echo "Installed distros:"
    shopt -s nullglob
    for meta in "${METADATA_DIR}"/*.json; do
        echo "  - $(basename "${meta}" .json)"
    done
    shopt -u nullglob
    exit 1
fi

validate_distro_name "${DISTRO}"

if [[ ! -d "${TFTP_DIR}/${DISTRO}" && ! -f "${GRUB_ENTRIES_DIR}/${DISTRO}.cfg" && ! -f "${METADATA_DIR}/${DISTRO}.json" ]]; then
    die "Distro '${DISTRO}' is not installed."
fi

if [[ "${ASSUME_YES}" != true ]]; then
    read -r -p "Remove '${DISTRO}' from NetBoot Lab? (y/N): " confirm
    if [[ "${confirm}" != "y" && "${confirm}" != "Y" ]]; then
        log_info "Cancelled."
        exit 0
    fi
fi

# 1. Remove TFTP kernel/initrd directory
if [[ -d "${TFTP_DIR}/${DISTRO}" ]]; then
    rm -rf "${TFTP_DIR:?}/${DISTRO:?}"
    log_ok "Removed TFTP directory: ${TFTP_DIR}/${DISTRO}"
fi

# 2. Remove Apache HTTP symlink and extracted rootfs (Arch / Debian Live)
if [[ -L "${ISO_WEB_DIR}/${DISTRO}.iso" || -f "${ISO_WEB_DIR}/${DISTRO}.iso" ]]; then
    rm -f "${ISO_WEB_DIR:?}/${DISTRO:?}.iso"
    log_ok "Removed HTTP ISO link: ${ISO_WEB_DIR}/${DISTRO}.iso"
fi
if [[ -d "${ISO_WEB_DIR}/${DISTRO}" ]]; then
    rm -rf "${ISO_WEB_DIR:?}/${DISTRO:?}"
    log_ok "Removed HTTP distro directory: ${ISO_WEB_DIR}/${DISTRO}"
fi

# 3. Clean up NFS export, fstab entry, and loop mount (auto-detected)
NFS_MOUNT="${NFS_BASE}/${DISTRO}"
if remove_exact_mount_line /etc/exports "${NFS_MOUNT}"; then
    exportfs -ra 2>/dev/null || true
    log_ok "Removed NFS export from /etc/exports: ${NFS_MOUNT}"
fi
if remove_exact_mount_line /etc/fstab "${NFS_MOUNT}"; then
    log_ok "Removed persistent mount from /etc/fstab: ${NFS_MOUNT}"
fi
if mountpoint -q "${NFS_MOUNT}" 2>/dev/null; then
    umount "${NFS_MOUNT}" || die "Failed to unmount ${NFS_MOUNT} (clients may still be connected)."
    log_ok "Unmounted NFS loop ISO: ${NFS_MOUNT}"
fi
if [[ -d "${NFS_MOUNT}" ]]; then
    rmdir "${NFS_MOUNT}" 2>/dev/null || log_warn "Directory not empty, skipped rmdir: ${NFS_MOUNT}"
fi

# 4. Handle Autoinstall directory
AUTO_DIR="${AUTOINSTALL_BASE_DIR}/${DISTRO}"
if [[ -d "${AUTO_DIR}" && "${KEEP_AUTO}" != true ]]; then
    rm -rf "${AUTO_DIR:?}.bak"
    mv "${AUTO_DIR}" "${AUTO_DIR}.bak"
    log_ok "Archived autoinstall config to ${AUTO_DIR}.bak"
fi

# 5. Remove modular GRUB2 entry and reassemble dynamic grub.cfg
if [[ -f "${GRUB_ENTRIES_DIR}/${DISTRO}.cfg" ]]; then
    rm -f "${GRUB_ENTRIES_DIR:?}/${DISTRO:?}.cfg"
fi
rebuild_grub_menu

# 6. Remove dashboard metadata
rm -f "${METADATA_DIR:?}/${DISTRO:?}.json"

log_pxe_event "ISO removed: ${DISTRO}"
log_ok "Distro '${DISTRO}' removed cleanly."
