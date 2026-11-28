#!/usr/bin/env bash
# =============================================================================
# NetBoot Lab — status.sh
# Displays real-time health of PXE services, network interfaces, UFW firewall,
# installed ISOs, NFS exports, active dnsmasq leases, and recent PXE events.
#
# Usage: sudo ./scripts/status.sh
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"

load_config

echo "============================================================="
echo "  NetBoot Lab — Server Status ($(date '+%Y-%m-%d %H:%M:%S'))"
echo "  Config: ${NETBOOT_ACTIVE_CONF}"
echo "============================================================="

# 1. Core Services
echo ""
echo "[ SERVICES ]"
SERVICES=(
    "dnsmasq:DHCP/TFTP (dnsmasq)"
    "apache2:HTTP/HTTPS (Apache2)"
    "nfs-kernel-server:NFS Server"
    "ufw:Firewall (UFW)"
    "rsyslog:PXE Logging (rsyslog)"
)
for entry in "${SERVICES[@]}"; do
    svc="${entry%%:*}"
    label="${entry##*:}"
    state="$(systemctl is-active "${svc}" 2>/dev/null || echo "inactive")"
    if [[ "${state}" == "active" ]]; then
        log_ok "${label} (${svc})"
    else
        log_err "${label} (${svc}) — ${state}"
    fi
done

# 2. Network Interfaces
echo ""
echo "[ NETWORK ]"
for iface in "${PXE_INTERFACE}" "${MGMT_INTERFACE}"; do
    [[ -n "${iface}" ]] || continue
    ip_addr="$(ip -4 -o addr show dev "${iface}" 2>/dev/null | awk '{print $4}' | head -n 1 || true)"
    printf '  %-16s %s\n' "${iface}:" "${ip_addr:-down / unavailable}"
done
echo "  DHCP Mode:       ${DHCP_MODE} | NFS Mode: ${NFS_MODE}"

# 3. Installed ISOs
echo ""
echo "[ INSTALLED ISOS ]"
count=0
shopt -s nullglob
for meta in "${METADATA_DIR}"/*.json; do
    if command -v jq >/dev/null 2>&1; then
        key="$(jq -r '.key' "${meta}")"
        label="$(jq -r '.label' "${meta}")"
        mode="$(jq -r '.mode' "${meta}")"
        layout="$(jq -r '.boot_type' "${meta}")"
        printf '  [OK] %-22s (%-15s | %-7s)  %s\n' "${key}" "${mode}" "${layout}" "${label}"
    else
        printf '  [OK] %s\n' "$(basename "${meta}" .json)"
    fi
    count=$((count + 1))
done
shopt -u nullglob
if [[ ${count} -eq 0 ]]; then
    echo "  No ISOs registered yet. Run: sudo netboot-add-iso <iso> <name>"
else
    echo "  Total: ${count} distro(s)"
fi

# 4. Active NFS Exports
echo ""
echo "[ NFS EXPORTS ]"
if systemctl is-active --quiet nfs-kernel-server 2>/dev/null; then
    exports_out="$(exportfs -v 2>/dev/null || true)"
    if [[ -n "${exports_out}" ]]; then
        echo "${exports_out}" | awk '{printf "  %s -> %s\n", $1, $2}'
    else
        echo "  No active NFS exports"
    fi
else
    echo "  NFS server inactive"
fi

# 5. Active DHCP Clients (dnsmasq.leases format: <expiry> <mac> <ip> <hostname> <clientid>)
echo ""
echo "[ ACTIVE DHCP CLIENTS ]"
if [[ -f "${LEASES_FILE}" && -s "${LEASES_FILE}" ]]; then
    now_epoch="$(date +%s)"
    active_count=0
    while read -r expiry mac ip host _; do
        [[ -n "${expiry}" ]] || continue
        if [[ "${expiry}" -eq 0 || "${expiry}" -gt "${now_epoch}" ]]; then
            printf '  IP: %-15s  MAC: %-17s  Host: %s\n' "${ip}" "${mac}" "${host}"
            active_count=$((active_count + 1))
        fi
    done < "${LEASES_FILE}"
    [[ ${active_count} -eq 0 ]] && echo "  No active leases"
    echo "  Total active: ${active_count}"
else
    echo "  No leases file found (${LEASES_FILE})"
fi

# 6. Firewall Summary
echo ""
echo "[ UFW FIREWALL ]"
if command -v ufw >/dev/null 2>&1; then
    ufw status 2>/dev/null | sed 's/^/  /' || echo "  Run with sudo to inspect UFW rules"
else
    echo "  UFW not installed"
fi

# 7. Recent PXE Log Events
echo ""
echo "[ LAST 10 PXE EVENTS ]"
if [[ -f "${LOG_FILE}" && -s "${LOG_FILE}" ]]; then
    tail -n 10 "${LOG_FILE}" | sed 's/^/  /'
else
    echo "  No events logged yet (${LOG_FILE})"
fi
echo ""
