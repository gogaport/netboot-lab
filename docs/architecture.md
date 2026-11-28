# NetBoot Lab — Technical Architecture

This document covers the network boot flow, dynamic GRUB2 assembly, NFS low-RAM design, firewall port matrix, and the engineering evolution from **v1 (academic prototype)** to **v2 (production-hardened stack)**.

---

## 1. End-to-End Boot Sequence (BIOS & UEFI)

```mermaid
sequenceDiagram
    autonumber
    participant Client as PXE Client (NIC Firmware)
    participant DNSMASQ as dnsmasq (DHCP/TFTP)
    participant GRUB as GRUB2 (core.efi / core.0)
    participant HTTP as Apache2 (TCP 80)
    participant NFS as NFS Server (TCP 2049+)

    Client->>DNSMASQ: DHCPDISCOVER (includes Option 93: Client Arch)
    DNSMASQ-->>Client: DHCPOFFER + DHCPACK (IP + next-server + bootfile)
    Note over Client,DNSMASQ: Option 93 = 0x0000 -> grub/i386-pc/core.0 (BIOS)<br/>Option 93 = 0x0007/0x0009 -> grub/x86_64-efi/core.efi (UEFI)
    Client->>DNSMASQ: TFTP RRQ bootfile (core.efi or core.0)
    DNSMASQ-->>Client: Streams GRUB2 binary
    GRUB->>DNSMASQ: TFTP RRQ /grub/grub.cfg (dynamically assembled)
    DNSMASQ-->>GRUB: Menu with all entries from entries.d/*.cfg
    Client->>GRUB: User selects OS entry
    GRUB->>DNSMASQ: TFTP RRQ /<distro>/vmlinuz & initrd
    alt Standard HTTP Boot (<= 3 GB ISO or >= 16 GB RAM)
        Client->>HTTP: HTTP GET /isos/<distro>.iso (+ /autoinstall/<distro>/user-data)
    else Low-RAM NFS Boot (Desktop ISOs on <= 8 GB RAM clients)
        Client->>NFS: Mount ro <server>:/srv/nfs/netboot/<distro>
    end
```

---

## 2. Dynamic GRUB2 vs. Monolithic `grub-mkstandalone`

In v1, every `add-iso.sh` or `remove-iso.sh` invocation edited a monolithic config file with inline Python regexes and recompiled `bootx64.efi` via `grub-mkstandalone` (and set `chmod 777`).

In **v2**:
- `grub-mknetdir --net-directory=/srv/tftp --subdir=grub` is executed **once** during installation, creating both `grub/x86_64-efi/core.efi` (UEFI) and `grub/i386-pc/core.0` (Legacy BIOS).
- Each imported ISO owns a single declarative file: `/etc/netboot-lab/entries.d/<distro>.cfg`.
- Adding or removing an ISO simply writes or deletes its `.cfg` file and atomically reassembles `/srv/tftp/grub/grub.cfg` (`0644` permissions).
- Because TFTP does not support wildcard directory listings, pre-assembling `/srv/tftp/grub/grub.cfg` server-side guarantees fast, reliable menu loading on every client architecture without recompiling EFI binaries.

---

## 3. Solving the 8 GB RAM Limit & Hardening NFS with UFW

### Why HTTP `url=` fails on 8 GB RAM machines
Ubuntu's `casper` initramfs fetches `url=http://.../ubuntu-desktop.iso` into a memory-backed `tmpfs` (default ceiling: 50% of physical RAM, i.e., **4 GB on an 8 GB PC**). A **6.6 GB** Ubuntu Desktop ISO immediately exhausts `tmpfs` and halts with `No space left on device`.

### Why NFS works — and the Ubuntu 24.04 firewall nuance
With `netboot=nfs nfsroot=<server>:/srv/nfs/netboot/<distro>`, the kernel mounts the loop-mounted ISO directory directly over gigabit Ethernet without copying the image into RAM.

There is an important protocol nuance on Ubuntu 24.04 LTS:
- **Casper initramfs (`klibc nfsmount`)** used by Ubuntu & Linux Mint Live ISOs speaks **NFSv3**, which uses `rpcbind` (111), `mountd`, `statd`, and `lockd`. By default, those auxiliary daemons pick random ephemeral ports, causing UFW to drop connections.
- **Dracut initramfs** (Fedora / RHEL / Rocky) includes full `mount.nfs4` and can operate over **strict NFSv4-only (TCP 2049 exclusively)**.

NetBoot Lab supports both modes cleanly via `NFS_MODE` in `/etc/netboot-lab/netboot-lab.conf`:
1. `NFS_MODE="pinned"` *(default, full Ubuntu/Mint Casper compatibility)* — Configures `/etc/nfs.conf.d/netboot-nfs.conf` and `/etc/sysctl.d/99-netboot-nfs.conf` to pin `mountd` (`32767`), `statd` (`32765`), and `lockd` (`32768`) to fixed static ports so UFW only opens those exact ports for `SUBNET_CIDR`.
2. `NFS_MODE="nfsv4"` *(strictest firewall)* — Disables NFSv2/v3 completely; only **TCP 2049** is opened in UFW.

---

## 4. Strict UFW Firewall Matrix

Default policy: `deny incoming`, `allow outgoing`.

| Service | Port / Protocol | Source Scope | Required When |
| :--- | :--- | :--- | :--- |
| DHCP Server | `67/udp` | `PXE_INTERFACE` | `DHCP_MODE="dhcp"` |
| ProxyDHCP | `4011/udp` | `PXE_INTERFACE` | `DHCP_MODE="proxy"` |
| TFTP | `69/udp` | `SUBNET_CIDR` | Always |
| HTTP (ISOs / Cloud-Init) | `80/tcp` | `SUBNET_CIDR` | Always |
| NFS Core (v4 / v3) | `2049/tcp` | `SUBNET_CIDR` | Always |
| NFS rpcbind / mountd / statd / lockd | `111, 32765, 32767, 32768` (TCP/UDP) | `SUBNET_CIDR` | `NFS_MODE="pinned"` |
| HTTPS Web Dashboard | `443/tcp` | `MGMT_WEB_ALLOWED` | Management |
| SSH Administration | `22/tcp` | `MGMT_SSH_ALLOWED` | Management |

---

## 5. Evolution Summary: v1 (Academic) → v2 (Hardened)

| Component | v1 (SMX2C Prototype) | v2 (NetBoot Lab Open-Source) |
| :--- | :--- | :--- |
| DHCP & TFTP | `isc-dhcp-server` (EOL) + `tftpd-hpa` | Unified `dnsmasq` (DHCP **or** ProxyDHCP + TFTP) |
| Firmware Support | UEFI only (`filename "bootx64.efi"`) | Automatic **UEFI x86_64 + Legacy BIOS** via DHCP Option 93 |
| GRUB2 Updates | `grub-mkstandalone` rebuild + `chmod 777` + Python regex | `grub-mknetdir` + atomic assembly of `entries.d/*.cfg` (`0644`) |
| NFS Firewall | Blanket `ufw allow from 192.168.100.0/24` | Pinned static NFS ports via `/etc/nfs.conf.d/` or strict NFSv4 (`2049/tcp`) |
| Configuration | Hardcoded paths/IPs (`/home/<user>`, `eno1`, `192.168.100.1`) | Single central `/etc/netboot-lab/netboot-lab.conf` |
| Logging | Duplicate `pxe-logger.sh` (`journalctl -f`) + `rsyslog`, no rotation | Single `rsyslog` rule (`/etc/rsyslog.d/30-netboot-pxe.conf`) + `logrotate` |
| Web Dashboard | Hardcoded distro map, `<meta refresh>`, broken UFW HTML, external CDN icons | Dynamic JSON metadata API, 5s AJAX polling, search/filter, offline SVG icons |
| Provisioning & QA | Manual step-by-step commands | `scripts/install.sh`, Ansible playbook, QEMU/KVM harness, GitHub Actions CI |
