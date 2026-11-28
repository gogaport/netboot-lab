#!/usr/bin/env bash
# =============================================================================
# NetBoot Lab — Shared Bash Library
# Sourced by install.sh, add-iso.sh, remove-iso.sh, status.sh, and test-qemu.sh
# =============================================================================

# Resolve repository root relative to this library
NETBOOT_REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

# --- Logging Helpers ---
_C_RESET="\033[0m"
_C_RED="\033[0;31m"
_C_GREEN="\033[0;32m"
_C_YELLOW="\033[0;33m"
_C_BLUE="\033[0;34m"

log_info() { echo -e "${_C_BLUE}[INFO]${_C_RESET} $*"; }
log_ok()   { echo -e "${_C_GREEN}[OK]${_C_RESET}   $*"; }
log_warn() { echo -e "${_C_YELLOW}[WARN]${_C_RESET} $*" >&2; }
log_err()  { echo -e "${_C_RED}[ERR]${_C_RESET}  $*" >&2; }

die() {
    log_err "$*"
    exit 1
}

require_root() {
    if [[ "${EUID}" -ne 0 ]]; then
        die "This script must be run as root (use sudo)."
    fi
}

# --- Configuration Loader ---
load_config() {
    # Sensible defaults (overridden by config file if present)
    PXE_INTERFACE="eno1"
    MGMT_INTERFACE="wlo1"
    SERVER_IP="192.168.100.1"
    SUBNET_CIDR="192.168.100.0/24"
    SUBNET_NETWORK="192.168.100.0"
    SUBNET_NETMASK="255.255.255.0"
    DHCP_MODE="dhcp"
    DHCP_RANGE_START="192.168.100.100"
    DHCP_RANGE_END="192.168.100.200"
    DHCP_LEASE_TIME="12h"
    PXE_DOMAIN="netboot.lab"
    MGMT_SSH_ALLOWED="192.168.100.0/24"
    MGMT_WEB_ALLOWED="192.168.100.0/24"

    TFTP_DIR="/srv/tftp"
    GRUB_DIR="/srv/tftp/grub"
    GRUB_CFG="/srv/tftp/grub/grub.cfg"
    GRUB_ENTRIES_DIR="/etc/netboot-lab/entries.d"
    WEB_ROOT="/var/www/netboot"
    ISO_WEB_DIR="/var/www/netboot/isos"
    AUTOINSTALL_BASE_DIR="/var/www/netboot/autoinstall"
    NFS_BASE="/srv/nfs/netboot"
    METADATA_DIR="/var/lib/netboot-lab/isos"
    LOG_FILE="/var/log/netboot-pxe.log"
    LEASES_FILE="/var/lib/misc/dnsmasq.leases"

    NFS_MODE="pinned"
    NFS_MOUNTD_PORT="32767"
    NFS_STATD_PORT="32765"
    NFS_STATD_OUT_PORT="32766"
    NFS_LOCKD_PORT="32768"

    GRUB_TIMEOUT="15"
    GRUB_DEFAULT="0"
    ISO_SOURCE_DIR="/mnt/ventoy"

    local candidates=(
        "${NETBOOT_CONF:-}"
        "/etc/netboot-lab/netboot-lab.conf"
        "${NETBOOT_REPO_ROOT}/config/netboot-lab.conf"
    )

    local cfg=""
    for candidate in "${candidates[@]}"; do
        if [[ -n "${candidate}" && -f "${candidate}" ]]; then
            cfg="${candidate}"
            break
        fi
    done

    if [[ -n "${cfg}" ]]; then
        # shellcheck source=/dev/null
        source "${cfg}"
        NETBOOT_ACTIVE_CONF="${cfg}"
    else
        NETBOOT_ACTIVE_CONF="built-in defaults"
    fi

    export PXE_INTERFACE MGMT_INTERFACE SERVER_IP SUBNET_CIDR SUBNET_NETWORK \
        SUBNET_NETMASK DHCP_MODE DHCP_RANGE_START DHCP_RANGE_END DHCP_LEASE_TIME \
        PXE_DOMAIN MGMT_SSH_ALLOWED MGMT_WEB_ALLOWED TFTP_DIR GRUB_DIR GRUB_CFG \
        GRUB_ENTRIES_DIR WEB_ROOT ISO_WEB_DIR AUTOINSTALL_BASE_DIR NFS_BASE \
        METADATA_DIR LOG_FILE LEASES_FILE NFS_MODE NFS_MOUNTD_PORT \
        NFS_STATD_PORT NFS_STATD_OUT_PORT NFS_LOCKD_PORT GRUB_TIMEOUT \
        GRUB_DEFAULT ISO_SOURCE_DIR NETBOOT_ACTIVE_CONF
}

# --- Input Validation ---
validate_distro_name() {
    local name="$1"
    if [[ ! "${name}" =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]{0,63}$ ]]; then
        die "Invalid distro name '${name}'. Allowed: letters, digits, '.', '_', '-' (1-64 chars, must start with alphanumeric)."
    fi
    if [[ "${name}" == *".."* ]]; then
        die "Invalid distro name '${name}': consecutive dots are not allowed."
    fi
}

# --- Safe Template Rendering (only expands NetBoot Lab variables) ---
render_template() {
    local template_file="$1"
    local output_file="$2"
    # shellcheck disable=SC2016
    local vars='$PXE_INTERFACE $MGMT_INTERFACE $SERVER_IP $SUBNET_CIDR $SUBNET_NETWORK $SUBNET_NETMASK $DHCP_MODE $DHCP_RANGE_START $DHCP_RANGE_END $DHCP_LEASE_TIME $PXE_DOMAIN $TFTP_DIR $GRUB_DIR $GRUB_CFG $WEB_ROOT $ISO_WEB_DIR $AUTOINSTALL_BASE_DIR $NFS_BASE $LOG_FILE $LEASES_FILE $NFS_MOUNTD_PORT $NFS_STATD_PORT $NFS_STATD_OUT_PORT $NFS_LOCKD_PORT $GRUB_TIMEOUT $GRUB_DEFAULT'

    local tmp_out
    tmp_out="$(mktemp)"
    if command -v envsubst >/dev/null 2>&1; then
        envsubst "${vars}" < "${template_file}" > "${tmp_out}"
    else
        python3 - "${template_file}" "${tmp_out}" "${vars}" << 'PYEOF'
import os, re, sys
src, dst, var_list = sys.argv[1], sys.argv[2], sys.argv[3]
allowed = {v.lstrip("$") for v in var_list.split()}
with open(src, "r", encoding="utf-8") as fh:
    text = fh.read()
def repl(match):
    name = match.group(1) or match.group(2)
    return os.environ.get(name, match.group(0)) if name in allowed else match.group(0)
rendered = re.sub(r"\$\{([A-Z0-9_]+)\}|\$([A-Z0-9_]+)", repl, text)
with open(dst, "w", encoding="utf-8") as fh:
    fh.write(rendered)
PYEOF
    fi
    install -m 0644 "${tmp_out}" "${output_file}"
    rm -f "${tmp_out}"
}

# --- Dynamic GRUB2 Menu Assembler (no bootx64.efi rebuild required!) ---
rebuild_grub_menu() {
    local base_tpl="${NETBOOT_REPO_ROOT}/configs/grub/grub.cfg.base"
    if [[ ! -f "${base_tpl}" ]]; then
        base_tpl="/etc/netboot-lab/grub.cfg.base"
    fi
    [[ -f "${base_tpl}" ]] || die "GRUB base template not found: ${base_tpl}"

    mkdir -p "${GRUB_DIR}" "${GRUB_ENTRIES_DIR}"

    local tmp_cfg
    tmp_cfg="$(mktemp)"
    render_template "${base_tpl}" "${tmp_cfg}"

    shopt -s nullglob
    local entry_files=("${GRUB_ENTRIES_DIR}"/*.cfg)
    shopt -u nullglob

    for entry in "${entry_files[@]}"; do
        printf '\n' >> "${tmp_cfg}"
        cat "${entry}" >> "${tmp_cfg}"
    done

    install -m 0644 "${tmp_cfg}" "${GRUB_CFG}"
    rm -f "${tmp_cfg}"
    log_ok "Dynamic GRUB2 menu assembled: ${GRUB_CFG} (${#entry_files[@]} distro entries)"
}

# --- PXE Event Logger ---
log_pxe_event() {
    local message="$1"
    local log_dir
    log_dir="$(dirname "${LOG_FILE}")"
    mkdir -p "${log_dir}"
    printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "${message}" >> "${LOG_FILE}"
}

# --- ISO Metadata JSON Writer ---
write_iso_metadata() {
    local key="$1"
    local label="$2"
    local boot_type="$3"
    local mode="$4"
    local iso_path="$5"
    local nfs_export="${6:-}"
    local autoinstall_dir="${7:-}"

    mkdir -p "${METADATA_DIR}"
    local size_bytes="0"
    if [[ -f "${iso_path}" ]]; then
        size_bytes="$(stat -c%s "${iso_path}" 2>/dev/null || echo 0)"
    fi

    local added_at
    added_at="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
    local meta_file="${METADATA_DIR}/${key}.json"

    if command -v jq >/dev/null 2>&1; then
        jq -n \
            --arg key "${key}" \
            --arg label "${label}" \
            --arg boot_type "${boot_type}" \
            --arg mode "${mode}" \
            --arg iso_path "${iso_path}" \
            --argjson size_bytes "${size_bytes}" \
            --arg nfs_export "${nfs_export}" \
            --arg autoinstall_dir "${autoinstall_dir}" \
            --arg added_at "${added_at}" \
            '{
                key: $key,
                label: $label,
                boot_type: $boot_type,
                mode: $mode,
                iso_path: $iso_path,
                size_bytes: $size_bytes,
                nfs_export: (if $nfs_export == "" then null else $nfs_export end),
                autoinstall_dir: (if $autoinstall_dir == "" then null else $autoinstall_dir end),
                added_at: $added_at
            }' > "${meta_file}"
    else
        python3 - "${meta_file}" "${key}" "${label}" "${boot_type}" "${mode}" "${iso_path}" "${size_bytes}" "${nfs_export}" "${autoinstall_dir}" "${added_at}" << 'PYEOF'
import json, sys
out, key, label, boot_type, mode, iso_path, size_bytes, nfs_export, autoinstall_dir, added_at = sys.argv[1:]
data = {
    "key": key,
    "label": label,
    "boot_type": boot_type,
    "mode": mode,
    "iso_path": iso_path,
    "size_bytes": int(size_bytes),
    "nfs_export": nfs_export or None,
    "autoinstall_dir": autoinstall_dir or None,
    "added_at": added_at,
}
with open(out, "w", encoding="utf-8") as fh:
    json.dump(data, fh, indent=2)
PYEOF
    fi
    chmod 0644 "${meta_file}"
}

# --- Exact-match line remover for /etc/exports and /etc/fstab ---
remove_exact_mount_line() {
    local target_file="$1"
    local mount_point="$2"
    [[ -f "${target_file}" ]] || return 0

    local tmp_file
    tmp_file="$(mktemp)"
    awk -v mp="${mount_point}" '($1 != mp && $2 != mp) { print }' "${target_file}" > "${tmp_file}"
    if ! cmp -s "${target_file}" "${tmp_file}"; then
        cp "${target_file}" "${target_file}.netboot.bak"
        cat "${tmp_file}" > "${target_file}"
        rm -f "${tmp_file}"
        return 0
    fi
    rm -f "${tmp_file}"
    return 1
}
