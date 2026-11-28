#!/usr/bin/env bash
# =============================================================================
# NetBoot Lab — add-iso.sh
# Imports an OS ISO image into the PXE server:
#   - Auto-detects Casper (Ubuntu/Mint), Dracut (Fedora/RHEL), Archiso,
#     Debian Live (Clonezilla/SystemRescue), or generic Linux ISO layouts
#   - Extracts kernel & initrd into TFTP with safe permissions (0644)
#   - Publishes ISO via Apache HTTP symlink (or extracts squashfs when required)
#   - Optional --nfs mode for low-RAM clients (<= 8 GB RAM) with fstab persistence
#   - Optional --auto mode for Ubuntu Server/Desktop Cloud-Init Autoinstall
#   - Generates modular GRUB2 entry and atomically updates dynamic grub.cfg
#   - Writes structured metadata JSON for the Web Dashboard & CLI status
#
# Usage:
#   sudo ./scripts/add-iso.sh <ISO_PATH> <DISTRO_NAME> [--nfs] [--auto] [--label "Display Name"] [--force]
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"

usage() {
    cat << EOF
Usage: sudo $0 <ISO_PATH> <DISTRO_NAME> [OPTIONS]

Options:
  --nfs              Export mounted ISO over NFS (recommended for >= 3 GB ISOs on <= 8 GB RAM clients)
  --auto             Enable Ubuntu Cloud-Init Autoinstall entry (Server or Desktop)
  --label <TEXT>     Custom human-readable menu & dashboard label
  --force            Overwrite an existing distro entry if already present
  -h, --help         Show this help message

Examples:
  sudo $0 /mnt/ventoy/ubuntu-24.04-live-server-amd64.iso ubuntu-server
  sudo $0 /mnt/ventoy/ubuntu-24.04-desktop-amd64.iso ubuntu-desktop --nfs
  sudo $0 /mnt/ventoy/ubuntu-24.04-live-server-amd64.iso ubuntu-server-auto --auto
  sudo $0 /mnt/ventoy/ubuntu-24.04-desktop-amd64.iso ubuntu-desktop-auto --auto --nfs
  sudo $0 /mnt/ventoy/Fedora-Workstation-Live.iso fedora --label "Fedora Workstation Live"
EOF
}

if [[ $# -eq 0 ]]; then
    usage
    exit 1
fi

ISO_PATH=""
DISTRO=""
USE_NFS=false
USE_AUTO=false
CUSTOM_LABEL=""
FORCE=false

while [[ $# -gt 0 ]]; do
    case "$1" in
        --nfs)
            USE_NFS=true
            shift
            ;;
        --auto)
            USE_AUTO=true
            shift
            ;;
        --label)
            [[ $# -ge 2 ]] || die "--label requires a value."
            CUSTOM_LABEL="$2"
            shift 2
            ;;
        --force)
            FORCE=true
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
            if [[ -z "${ISO_PATH}" ]]; then
                ISO_PATH="$1"
            elif [[ -z "${DISTRO}" ]]; then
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

[[ -n "${ISO_PATH}" && -n "${DISTRO}" ]] || { usage; exit 1; }
validate_distro_name "${DISTRO}"
[[ -f "${ISO_PATH}" ]] || die "ISO file does not exist: ${ISO_PATH}"

ISO_PATH="$(realpath "${ISO_PATH}")"

if [[ -f "${GRUB_ENTRIES_DIR}/${DISTRO}.cfg" && "${FORCE}" != true ]]; then
    die "Distro '${DISTRO}' already exists. Pass --force to replace it, or remove it first."
fi

if ! file -b "${ISO_PATH}" | grep -qiE "ISO 9660|DOS/MBR|UDF"; then
    log_warn "File signature does not look like a standard ISO 9660 image. Continuing..."
fi

DISPLAY_LABEL="${CUSTOM_LABEL:-${DISTRO}}"

# Temporary mount directory with guaranteed cleanup on exit/failure
TMP_MOUNT=""
cleanup() {
    if [[ -n "${TMP_MOUNT}" && -d "${TMP_MOUNT}" ]]; then
        if mountpoint -q "${TMP_MOUNT}" 2>/dev/null; then
            umount "${TMP_MOUNT}" || true
        fi
        rmdir "${TMP_MOUNT}" 2>/dev/null || true
    fi
}
trap cleanup EXIT

# Helper: find single initrd filename cleanly (no `ls | grep` pitfall)
find_single_initrd() {
    local dir="$1"
    local match
    match="$(find "${dir}" -maxdepth 1 -type f -name 'initrd*' -printf '%f\n' | sort | head -n 1)"
    [[ -n "${match}" ]] || die "No initrd file found in ${dir}"
    echo "${match}"
}

# Helper: configure persistent NFS loop mount + export
setup_nfs_export() {
    local mount_point="${NFS_BASE}/${DISTRO}"
    mkdir -p "${mount_point}"

    if mountpoint -q "${mount_point}" 2>/dev/null; then
        log_info "Reusing existing mount at ${mount_point}"
    else
        mount -o loop,ro "${ISO_PATH}" "${mount_point}" || die "Failed to loop-mount ISO at ${mount_point}"
        log_ok "Mounted ISO read-only at ${mount_point}"
    fi

    # Export to PXE subnet only (read-only, root-squash disabled for live rootfs)
    if ! awk -v mp="${mount_point}" '$1 == mp { found=1 } END { exit !found }' /etc/exports 2>/dev/null; then
        printf '%s %s(ro,sync,no_subtree_check,no_root_squash)\n' "${mount_point}" "${SUBNET_CIDR}" >> /etc/exports
        log_ok "Added NFS export to /etc/exports: ${mount_point}"
    fi
    exportfs -ra

    # Persist loop mount across reboots (match by mount_point, not ISO_PATH!)
    if ! awk -v mp="${mount_point}" '$2 == mp { found=1 } END { exit !found }' /etc/fstab 2>/dev/null; then
        printf '%s %s iso9660 loop,ro,nofail 0 0\n' "${ISO_PATH}" "${mount_point}" >> /etc/fstab
        log_ok "Added persistent mount to /etc/fstab"
    fi

    NFS_MOUNT_POINT="${mount_point}"
}

log_info "Importing '${DISTRO}' from ${ISO_PATH}"

mkdir -p "${TFTP_DIR}/${DISTRO}" "${ISO_WEB_DIR}" "${GRUB_ENTRIES_DIR}" "${METADATA_DIR}"
# Clean stale boot files if replacing with --force
rm -rf "${TFTP_DIR:?}/${DISTRO:?}"/*

TMP_MOUNT="$(mktemp -d /mnt/netboot-iso.XXXXXX)"
mount -o loop,ro "${ISO_PATH}" "${TMP_MOUNT}" || die "Failed to mount ISO: ${ISO_PATH}"

BOOT_TYPE=""
INITRD_NAME=""
ARCH_LABEL=""
NFS_MOUNT_POINT=""
AUTOINSTALL_DIR=""
MODE="http"

# -----------------------------------------------------------------------------
# Step 1: Detect ISO Layout & Copy Boot Artifacts
# -----------------------------------------------------------------------------
if [[ -d "${TMP_MOUNT}/casper" ]]; then
    BOOT_TYPE="casper"
    log_ok "Detected Casper layout (Ubuntu / Linux Mint)"
    install -m 0644 "${TMP_MOUNT}/casper/vmlinuz" "${TFTP_DIR}/${DISTRO}/vmlinuz"
    shopt -s nullglob
    initrd_files=("${TMP_MOUNT}"/casper/initrd*)
    shopt -u nullglob
    [[ ${#initrd_files[@]} -gt 0 ]] || die "Casper initrd not found in ISO."
    install -m 0644 "${initrd_files[0]}" "${TFTP_DIR}/${DISTRO}/$(basename "${initrd_files[0]}")"
    INITRD_NAME="$(basename "${initrd_files[0]}")"

elif [[ -d "${TMP_MOUNT}/boot/x86_64/loader" ]]; then
    BOOT_TYPE="dracut"
    log_ok "Detected Dracut layout (Fedora / RHEL)"
    install -m 0644 "${TMP_MOUNT}/boot/x86_64/loader/linux" "${TFTP_DIR}/${DISTRO}/vmlinuz"
    install -m 0644 "${TMP_MOUNT}/boot/x86_64/loader/initrd" "${TFTP_DIR}/${DISTRO}/initrd.img"
    INITRD_NAME="initrd.img"

elif [[ -d "${TMP_MOUNT}/images/pxeboot" ]]; then
    BOOT_TYPE="dracut"
    log_ok "Detected Dracut pxeboot layout (Fedora / Rocky / Alma / RHEL)"
    install -m 0644 "${TMP_MOUNT}/images/pxeboot/vmlinuz" "${TFTP_DIR}/${DISTRO}/vmlinuz"
    install -m 0644 "${TMP_MOUNT}/images/pxeboot/initrd.img" "${TFTP_DIR}/${DISTRO}/initrd.img"
    INITRD_NAME="initrd.img"

elif [[ -d "${TMP_MOUNT}/arch/boot/x86_64" ]]; then
    BOOT_TYPE="archiso"
    log_ok "Detected Archiso layout (Arch Linux)"
    install -m 0644 "${TMP_MOUNT}/arch/boot/x86_64/vmlinuz-linux" "${TFTP_DIR}/${DISTRO}/vmlinuz"
    install -m 0644 "${TMP_MOUNT}/arch/boot/x86_64/initramfs-linux.img" "${TFTP_DIR}/${DISTRO}/initrd.img"
    INITRD_NAME="initrd.img"

    mkdir -p "${ISO_WEB_DIR}/${DISTRO}/arch/x86_64"
    cp -f "${TMP_MOUNT}/arch/x86_64/airootfs.sfs" "${ISO_WEB_DIR}/${DISTRO}/arch/x86_64/"
    if [[ -f "${TMP_MOUNT}/arch/x86_64/airootfs.sfs.sha512" ]]; then
        cp -f "${TMP_MOUNT}/arch/x86_64/airootfs.sfs.sha512" "${ISO_WEB_DIR}/${DISTRO}/arch/x86_64/"
    fi
    chmod -R a+rX,go-w "${ISO_WEB_DIR}/${DISTRO}"
    ARCH_LABEL="$(blkid -o value -s LABEL "${ISO_PATH}" 2>/dev/null || echo "ARCH_$(date +%Y%m)")"

elif [[ -f "${TMP_MOUNT}/live/filesystem.squashfs" ]]; then
    BOOT_TYPE="live"
    log_ok "Detected Debian Live layout (Clonezilla / Debian Live / SystemRescue)"
    install -m 0644 "${TMP_MOUNT}/live/vmlinuz" "${TFTP_DIR}/${DISTRO}/vmlinuz"
    install -m 0644 "${TMP_MOUNT}/live/initrd.img" "${TFTP_DIR}/${DISTRO}/initrd.img"
    INITRD_NAME="initrd.img"

    mkdir -p "${ISO_WEB_DIR}/${DISTRO}/live"
    cp -f "${TMP_MOUNT}/live/filesystem.squashfs" "${ISO_WEB_DIR}/${DISTRO}/live/"
    chmod -R a+rX,go-w "${ISO_WEB_DIR}/${DISTRO}"

else
    BOOT_TYPE="generic"
    log_warn "Unrecognized ISO layout — falling back to generic kernel/initrd search."
    VMLINUZ_PATH="$(find "${TMP_MOUNT}" -type f \( -name "vmlinuz*" -o -name "linux" \) 2>/dev/null | sort | head -n 1)"
    INITRD_PATH="$(find "${TMP_MOUNT}" -type f \( -name "initrd*" -o -name "initramfs*" \) 2>/dev/null | sort | head -n 1)"
    [[ -n "${VMLINUZ_PATH}" && -n "${INITRD_PATH}" ]] || die "Could not locate kernel/initrd in ISO."
    install -m 0644 "${VMLINUZ_PATH}" "${TFTP_DIR}/${DISTRO}/vmlinuz"
    install -m 0644 "${INITRD_PATH}" "${TFTP_DIR}/${DISTRO}/initrd.img"
    INITRD_NAME="initrd.img"
fi

# Unmount temporary inspect mount before creating permanent NFS mount if requested
umount "${TMP_MOUNT}"
rmdir "${TMP_MOUNT}"
TMP_MOUNT=""

# -----------------------------------------------------------------------------
# Step 2: Publish HTTP Symlink & Optional NFS / Autoinstall Resources
# -----------------------------------------------------------------------------
ln -sfn "${ISO_PATH}" "${ISO_WEB_DIR}/${DISTRO}.iso"
log_ok "HTTP ISO link ready: http://${SERVER_IP}/isos/${DISTRO}.iso"

if [[ "${USE_AUTO}" == true ]]; then
    [[ "${BOOT_TYPE}" == "casper" ]] || die "--auto (Ubuntu Cloud-Init Autoinstall) requires a Casper-based Ubuntu ISO."

    if [[ "${DISTRO}" == *"desktop"* ]]; then
        AUTO_FLAVOR="ubuntu-desktop"
    else
        AUTO_FLAVOR="ubuntu-server"
    fi

    AUTOINSTALL_DIR="${AUTOINSTALL_BASE_DIR}/${DISTRO}"
    mkdir -p "${AUTOINSTALL_DIR}"
    touch "${AUTOINSTALL_DIR}/meta-data"
    if [[ ! -f "${AUTOINSTALL_DIR}/user-data" ]]; then
        tpl="${NETBOOT_REPO_ROOT}/autoinstall/${AUTO_FLAVOR}/user-data.example"
        if [[ -f "${tpl}" ]]; then
            install -m 0644 "${tpl}" "${AUTOINSTALL_DIR}/user-data"
        fi
        log_warn "Created template user-data at ${AUTOINSTALL_DIR}/user-data — replace the placeholder password hash before booting!"
    fi
    chmod 0755 "${AUTOINSTALL_DIR}"
    chmod 0644 "${AUTOINSTALL_DIR}/meta-data" "${AUTOINSTALL_DIR}/user-data"
fi

if [[ "${USE_NFS}" == true ]]; then
    if [[ "${BOOT_TYPE}" != "casper" && "${BOOT_TYPE}" != "dracut" ]]; then
        die "--nfs is supported for Casper (Ubuntu/Mint) and Dracut (Fedora) layouts (detected: ${BOOT_TYPE})."
    fi
    setup_nfs_export
fi

# -----------------------------------------------------------------------------
# Step 3: Write Modular GRUB2 Entry & Assemble Dynamic Menu
# -----------------------------------------------------------------------------
ENTRY_FILE="${GRUB_ENTRIES_DIR}/${DISTRO}.cfg"

if [[ "${USE_AUTO}" == true && "${USE_NFS}" == true ]]; then
    MODE="autoinstall-nfs"
    cat > "${ENTRY_FILE}" << EOF
menuentry "${DISPLAY_LABEL} — AUTO INSTALL (NFS Low-RAM)" {
    set net_default_server=${SERVER_IP}
    linux (tftp,${SERVER_IP})/${DISTRO}/vmlinuz boot=casper netboot=nfs nfsroot=${SERVER_IP}:${NFS_MOUNT_POINT} ip=dhcp autoinstall ds=nocloud-net\;s=http://${SERVER_IP}/autoinstall/${DISTRO}/ cloud-config-url=/dev/null nomodeset ---
    initrd (tftp,${SERVER_IP})/${DISTRO}/${INITRD_NAME}
    boot
}
EOF

elif [[ "${USE_AUTO}" == true ]]; then
    MODE="autoinstall"
    if [[ "${DISTRO}" == *"desktop"* ]]; then
        ISO_PARAM="iso-url=http://${SERVER_IP}/isos/${DISTRO}.iso"
    else
        ISO_PARAM="url=http://${SERVER_IP}/isos/${DISTRO}.iso"
    fi
    cat > "${ENTRY_FILE}" << EOF
menuentry "${DISPLAY_LABEL} — AUTO INSTALL (HTTP)" {
    set net_default_server=${SERVER_IP}
    linux (tftp,${SERVER_IP})/${DISTRO}/vmlinuz ip=dhcp ${ISO_PARAM} autoinstall ds=nocloud-net\;s=http://${SERVER_IP}/autoinstall/${DISTRO}/ cloud-config-url=/dev/null nomodeset ---
    initrd (tftp,${SERVER_IP})/${DISTRO}/${INITRD_NAME}
    boot
}
EOF

elif [[ "${USE_NFS}" == true ]]; then
    MODE="nfs"
    if [[ "${BOOT_TYPE}" == "dracut" ]]; then
        cat > "${ENTRY_FILE}" << EOF
menuentry "${DISPLAY_LABEL} (NFS Low-RAM)" {
    set net_default_server=${SERVER_IP}
    linux (tftp,${SERVER_IP})/${DISTRO}/vmlinuz root=live:nfs:${SERVER_IP}:${NFS_MOUNT_POINT} rd.live.image ip=dhcp nomodeset ---
    initrd (tftp,${SERVER_IP})/${DISTRO}/${INITRD_NAME}
    boot
}
EOF
    else
        cat > "${ENTRY_FILE}" << EOF
menuentry "${DISPLAY_LABEL} (NFS Low-RAM)" {
    set net_default_server=${SERVER_IP}
    linux (tftp,${SERVER_IP})/${DISTRO}/vmlinuz boot=casper netboot=nfs nfsroot=${SERVER_IP}:${NFS_MOUNT_POINT} ip=dhcp nomodeset ---
    initrd (tftp,${SERVER_IP})/${DISTRO}/${INITRD_NAME}
    boot
}
EOF
    fi

else
    MODE="http"
    case "${BOOT_TYPE}" in
        archiso)
            cat > "${ENTRY_FILE}" << EOF
menuentry "${DISPLAY_LABEL} (Arch Linux HTTP)" {
    set net_default_server=${SERVER_IP}
    linux (tftp,${SERVER_IP})/${DISTRO}/vmlinuz archisobasedir=arch archisolabel=${ARCH_LABEL} archiso_http_srv=http://${SERVER_IP}/isos/${DISTRO}/ ip=dhcp
    initrd (tftp,${SERVER_IP})/${DISTRO}/${INITRD_NAME}
    boot
}
EOF
            ;;
        dracut)
            cat > "${ENTRY_FILE}" << EOF
menuentry "${DISPLAY_LABEL} (Dracut HTTP)" {
    set net_default_server=${SERVER_IP}
    linux (tftp,${SERVER_IP})/${DISTRO}/vmlinuz root=live:http://${SERVER_IP}/isos/${DISTRO}.iso rd.live.image ip=dhcp nomodeset ---
    initrd (tftp,${SERVER_IP})/${DISTRO}/${INITRD_NAME}
    boot
}
EOF
            ;;
        live)
            cat > "${ENTRY_FILE}" << EOF
menuentry "${DISPLAY_LABEL} (Debian Live HTTP)" {
    set net_default_server=${SERVER_IP}
    linux (tftp,${SERVER_IP})/${DISTRO}/vmlinuz boot=live union=overlay username=user hostname=${DISTRO} config components noswap edd=on nomodeset fetch=http://${SERVER_IP}/isos/${DISTRO}/live/filesystem.squashfs
    initrd (tftp,${SERVER_IP})/${DISTRO}/${INITRD_NAME}
    boot
}
EOF
            ;;
        *)
            cat > "${ENTRY_FILE}" << EOF
menuentry "${DISPLAY_LABEL} (HTTP)" {
    set net_default_server=${SERVER_IP}
    linux (tftp,${SERVER_IP})/${DISTRO}/vmlinuz boot=casper url=http://${SERVER_IP}/isos/${DISTRO}.iso ip=dhcp nomodeset ---
    initrd (tftp,${SERVER_IP})/${DISTRO}/${INITRD_NAME}
    boot
}
EOF
            ;;
    esac
fi

chmod 0644 "${ENTRY_FILE}"
rebuild_grub_menu

# -----------------------------------------------------------------------------
# Step 4: Write Dynamic Dashboard Metadata & Log Event
# -----------------------------------------------------------------------------
write_iso_metadata "${DISTRO}" "${DISPLAY_LABEL}" "${BOOT_TYPE}" "${MODE}" "${ISO_PATH}" "${NFS_MOUNT_POINT}" "${AUTOINSTALL_DIR}"
log_pxe_event "ISO added: ${DISTRO} | layout=${BOOT_TYPE} | mode=${MODE} | source=${ISO_PATH}"

echo ""
log_ok "Distro '${DISTRO}' is now live on the PXE menu (no bootloader rebuild needed)."
echo "  Label:       ${DISPLAY_LABEL}"
echo "  Layout/Mode: ${BOOT_TYPE} / ${MODE}"
echo "  TFTP:        ${TFTP_DIR}/${DISTRO}/"
echo "  HTTP URL:    http://${SERVER_IP}/isos/${DISTRO}.iso"
[[ -n "${NFS_MOUNT_POINT}" ]] && echo "  NFS Export:  ${SERVER_IP}:${NFS_MOUNT_POINT}"
[[ -n "${AUTOINSTALL_DIR}" ]] && echo "  Autoinstall: ${AUTOINSTALL_DIR}/user-data"
