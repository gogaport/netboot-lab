#!/usr/bin/env bash
# =============================================================================
# NetBoot Lab — Automated Server Installer (Ubuntu 24.04 LTS)
# Sets up dnsmasq (DHCP/ProxyDHCP + TFTP), dynamic GRUB2 (UEFI + BIOS Legacy),
# NFS (pinned ports or NFSv4-only), Apache2 + HTTPS Web Dashboard, UFW, rsyslog,
# and logrotate in a single idempotent run.
#
# Usage: sudo ./scripts/install.sh [--config /path/to/netboot-lab.conf] [--skip-ufw]
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"

SKIP_UFW=false

while [[ $# -gt 0 ]]; do
    case "$1" in
        --config)
            [[ $# -ge 2 ]] || die "--config requires a file path."
            export NETBOOT_CONF="$2"
            shift 2
            ;;
        --skip-ufw)
            SKIP_UFW=true
            shift
            ;;
        -h|--help)
            echo "Usage: sudo $0 [--config /path/to/netboot-lab.conf] [--skip-ufw]"
            exit 0
            ;;
        *)
            die "Unknown option: $1"
            ;;
    esac
done

require_root
load_config

log_info "Starting NetBoot Lab installation (config: ${NETBOOT_ACTIVE_CONF})"
log_info "Server IP: ${SERVER_IP} | Interface: ${PXE_INTERFACE} | DHCP Mode: ${DHCP_MODE} | NFS Mode: ${NFS_MODE}"

# -----------------------------------------------------------------------------
# 1. Install Required Packages
# -----------------------------------------------------------------------------
log_info "[1/8] Installing required packages..."
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq \
    dnsmasq \
    apache2 \
    php \
    libapache2-mod-php \
    nfs-kernel-server \
    grub-common \
    grub-efi-amd64-bin \
    grub-pc-bin \
    ufw \
    rsyslog \
    logrotate \
    openssl \
    jq \
    gettext-base \
    file \
    curl

log_ok "Packages installed."

# -----------------------------------------------------------------------------
# 2. Directory Structure & Configuration
# -----------------------------------------------------------------------------
log_info "[2/8] Creating directory structure and installing central config..."
mkdir -p \
    /etc/netboot-lab \
    "${GRUB_ENTRIES_DIR}" \
    "${TFTP_DIR}" \
    "${GRUB_DIR}" \
    "${WEB_ROOT}" \
    "${ISO_WEB_DIR}" \
    "${AUTOINSTALL_BASE_DIR}" \
    "${NFS_BASE}" \
    "${METADATA_DIR}" \
    /usr/local/lib/netboot-lab

if [[ ! -f /etc/netboot-lab/netboot-lab.conf ]]; then
    if [[ -n "${NETBOOT_CONF:-}" && -f "${NETBOOT_CONF}" ]]; then
        install -m 0644 "${NETBOOT_CONF}" /etc/netboot-lab/netboot-lab.conf
    elif [[ -f "${NETBOOT_REPO_ROOT}/config/netboot-lab.conf" ]]; then
        install -m 0644 "${NETBOOT_REPO_ROOT}/config/netboot-lab.conf" /etc/netboot-lab/netboot-lab.conf
    else
        install -m 0644 "${NETBOOT_REPO_ROOT}/config/netboot-lab.conf.example" /etc/netboot-lab/netboot-lab.conf
    fi
    log_ok "Installed /etc/netboot-lab/netboot-lab.conf"
fi

install -m 0644 "${NETBOOT_REPO_ROOT}/configs/grub/grub.cfg.base" /etc/netboot-lab/grub.cfg.base
touch "${LOG_FILE}"
chmod 0644 "${LOG_FILE}"

# -----------------------------------------------------------------------------
# 3. Dynamic GRUB2 Network Bootloaders (UEFI x86_64 + Legacy BIOS i386-pc)
# -----------------------------------------------------------------------------
log_info "[3/8] Building GRUB2 network boot directories (UEFI + BIOS Legacy)..."
grub-mknetdir --net-directory="${TFTP_DIR}" --subdir=grub >/dev/null
chmod -R a+rX,go-w "${TFTP_DIR}"
rebuild_grub_menu
log_ok "Dynamic GRUB2 bootloaders ready: grub/x86_64-efi/core.efi & grub/i386-pc/core.0"

# -----------------------------------------------------------------------------
# 4. Configure dnsmasq (DHCP or ProxyDHCP + TFTP)
# -----------------------------------------------------------------------------
log_info "[4/8] Configuring dnsmasq (${DHCP_MODE} mode)..."
mkdir -p /etc/dnsmasq.d
if [[ "${DHCP_MODE}" == "proxy" ]]; then
    render_template "${NETBOOT_REPO_ROOT}/configs/dnsmasq/netboot-proxy.conf.template" /etc/dnsmasq.d/netboot-lab.conf
else
    render_template "${NETBOOT_REPO_ROOT}/configs/dnsmasq/netboot-dhcp.conf.template" /etc/dnsmasq.d/netboot-lab.conf
fi
dnsmasq --test >/dev/null
systemctl enable dnsmasq >/dev/null
systemctl restart dnsmasq
log_ok "dnsmasq configured and running."

# -----------------------------------------------------------------------------
# 5. Configure NFS Server (Pinned Static Ports or Strict NFSv4-Only)
# -----------------------------------------------------------------------------
log_info "[5/8] Configuring NFS server (mode: ${NFS_MODE})..."
mkdir -p /etc/nfs.conf.d
if [[ "${NFS_MODE}" == "nfsv4" ]]; then
    install -m 0644 "${NETBOOT_REPO_ROOT}/configs/nfs/netboot-nfsv4-only.conf" /etc/nfs.conf.d/netboot-nfs.conf
else
    render_template "${NETBOOT_REPO_ROOT}/configs/nfs/netboot-nfs-pinned.conf.template" /etc/nfs.conf.d/netboot-nfs.conf
    cat > /etc/sysctl.d/99-netboot-nfs.conf << EOF
fs.nfs.nlm_tcpport = ${NFS_LOCKD_PORT}
fs.nfs.nlm_udpport = ${NFS_LOCKD_PORT}
EOF
    sysctl --system >/dev/null 2>&1 || true
fi
systemctl enable nfs-kernel-server >/dev/null
systemctl restart nfs-kernel-server
log_ok "NFS server configured."

# -----------------------------------------------------------------------------
# 6. Configure Apache2 + Self-Signed TLS + Web Dashboard
# -----------------------------------------------------------------------------
log_info "[6/8] Configuring Apache2, TLS certificate, and Web Dashboard..."
if [[ ! -f /etc/ssl/certs/netboot-lab.crt || ! -f /etc/ssl/private/netboot-lab.key ]]; then
    openssl req -x509 -nodes -days 365 -newkey rsa:2048 \
        -keyout /etc/ssl/private/netboot-lab.key \
        -out /etc/ssl/certs/netboot-lab.crt \
        -subj "/C=ES/O=NetBoot Lab/CN=${SERVER_IP}" \
        -addext "subjectAltName=IP:${SERVER_IP}" >/dev/null 2>&1
    chmod 0600 /etc/ssl/private/netboot-lab.key
    chmod 0644 /etc/ssl/certs/netboot-lab.crt
    log_ok "Generated self-signed TLS certificate for ${SERVER_IP}"
fi

install -m 0644 "${NETBOOT_REPO_ROOT}/web/index.php" "${WEB_ROOT}/index.php"
install -m 0644 "${NETBOOT_REPO_ROOT}/web/api.php" "${WEB_ROOT}/api.php"

render_template "${NETBOOT_REPO_ROOT}/configs/apache/netboot-lab.conf.template" /etc/apache2/sites-available/netboot-lab.conf
a2enmod ssl rewrite headers >/dev/null
a2dissite 000-default >/dev/null 2>&1 || true
a2ensite netboot-lab >/dev/null
apache2ctl configtest >/dev/null
systemctl enable apache2 >/dev/null
systemctl restart apache2

# Least-privilege sudoers entry for www-data (UFW status & NFS export list only)
cat > /etc/sudoers.d/netboot-lab-web << 'EOF'
www-data ALL=(root) NOPASSWD: /usr/sbin/ufw status, /usr/sbin/exportfs -v
EOF
chmod 0440 /etc/sudoers.d/netboot-lab-web
visudo -cf /etc/sudoers.d/netboot-lab-web >/dev/null
log_ok "Apache2 and Web Dashboard installed."

# -----------------------------------------------------------------------------
# 7. Configure Unified Logging (rsyslog + logrotate) & CLI Scripts
# -----------------------------------------------------------------------------
log_info "[7/8] Configuring rsyslog, logrotate, and CLI commands..."
install -m 0644 "${NETBOOT_REPO_ROOT}/configs/rsyslog/30-netboot-pxe.conf" /etc/rsyslog.d/30-netboot-pxe.conf
install -m 0644 "${NETBOOT_REPO_ROOT}/configs/logrotate/netboot-pxe" /etc/logrotate.d/netboot-pxe
systemctl restart rsyslog

# Install CLI tools into /usr/local/bin
install -m 0644 "${NETBOOT_REPO_ROOT}/scripts/lib/common.sh" /usr/local/lib/netboot-lab/common.sh
for tool in add-iso remove-iso status; do
    # shellcheck disable=SC2016
    sed 's|${SCRIPT_DIR}/lib/common.sh|/usr/local/lib/netboot-lab/common.sh|g' \
        "${NETBOOT_REPO_ROOT}/scripts/${tool}.sh" > "/usr/local/bin/netboot-${tool}"
    chmod 0755 "/usr/local/bin/netboot-${tool}"
done
log_ok "CLI tools installed: netboot-add-iso, netboot-remove-iso, netboot-status"

# -----------------------------------------------------------------------------
# 8. Configure Strict UFW Firewall Rules
# -----------------------------------------------------------------------------
if [[ "${SKIP_UFW}" == true ]]; then
    log_warn "[8/8] Skipping UFW configuration (--skip-ufw requested)."
else
    log_info "[8/8] Configuring strict UFW firewall rules..."
    ufw default deny incoming >/dev/null
    ufw default allow outgoing >/dev/null

    # DHCP & TFTP strictly on PXE interface/subnet
    ufw allow in on "${PXE_INTERFACE}" to any port 67 proto udp comment "NetBoot DHCP" >/dev/null
    ufw allow in on "${PXE_INTERFACE}" to any port 4011 proto udp comment "NetBoot ProxyDHCP" >/dev/null
    ufw allow from "${SUBNET_CIDR}" to any port 69 proto udp comment "NetBoot TFTP" >/dev/null

    # HTTP ISO / Autoinstall serving for PXE clients
    ufw allow from "${SUBNET_CIDR}" to any port 80 proto tcp comment "NetBoot HTTP ISOs" >/dev/null

    # Strict NFS rules (no blanket subnet allow!)
    ufw allow from "${SUBNET_CIDR}" to any port 2049 proto tcp comment "NetBoot NFSv4/v3" >/dev/null
    if [[ "${NFS_MODE}" != "nfsv4" ]]; then
        ufw allow from "${SUBNET_CIDR}" to any port 111 proto tcp comment "NetBoot NFS rpcbind TCP" >/dev/null
        ufw allow from "${SUBNET_CIDR}" to any port 111 proto udp comment "NetBoot NFS rpcbind UDP" >/dev/null
        ufw allow from "${SUBNET_CIDR}" to any port "${NFS_MOUNTD_PORT}" proto tcp comment "NetBoot NFS mountd TCP" >/dev/null
        ufw allow from "${SUBNET_CIDR}" to any port "${NFS_MOUNTD_PORT}" proto udp comment "NetBoot NFS mountd UDP" >/dev/null
        ufw allow from "${SUBNET_CIDR}" to any port "${NFS_STATD_PORT}" proto tcp comment "NetBoot NFS statd TCP" >/dev/null
        ufw allow from "${SUBNET_CIDR}" to any port "${NFS_STATD_PORT}" proto udp comment "NetBoot NFS statd UDP" >/dev/null
        ufw allow from "${SUBNET_CIDR}" to any port "${NFS_LOCKD_PORT}" proto tcp comment "NetBoot NFS lockd TCP" >/dev/null
        ufw allow from "${SUBNET_CIDR}" to any port "${NFS_LOCKD_PORT}" proto udp comment "NetBoot NFS lockd UDP" >/dev/null
    fi

    # Management SSH & HTTPS Dashboard
    IFS=',' read -r -a ssh_cidrs <<< "${MGMT_SSH_ALLOWED}"
    for cidr in "${ssh_cidrs[@]}"; do
        [[ -n "${cidr}" ]] && ufw allow from "${cidr}" to any port 22 proto tcp comment "NetBoot SSH" >/dev/null
    done

    IFS=',' read -r -a web_cidrs <<< "${MGMT_WEB_ALLOWED}"
    for cidr in "${web_cidrs[@]}"; do
        [[ -n "${cidr}" ]] && ufw allow from "${cidr}" to any port 443 proto tcp comment "NetBoot HTTPS Dashboard" >/dev/null
    done

    ufw --force enable >/dev/null
    log_ok "UFW firewall enabled with strict per-port rules."
fi

log_pxe_event "NetBoot Lab server installed/updated (mode=${DHCP_MODE}, nfs=${NFS_MODE})"
echo ""
log_ok "NetBoot Lab installation complete!"
echo "  Dashboard:  https://${SERVER_IP}/"
echo "  Add ISO:    sudo netboot-add-iso /path/to/distro.iso distro-name [--nfs] [--auto]"
echo "  Status:     sudo netboot-status"
