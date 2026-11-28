# NetBoot Lab

[![CI](https://github.com/gogaport/netboot-lab/actions/workflows/ci.yml/badge.svg)](https://github.com/gogaport/netboot-lab/actions/workflows/ci.yml)
[![Ubuntu 24.04 LTS](https://img.shields.io/badge/Ubuntu-24.04%20LTS-E95420?logo=ubuntu&logoColor=white)](https://ubuntu.com/)
[![License: MIT](https://img.shields.io/badge/License-MIT-3fb950.svg)](LICENSE)

**NetBoot Lab** is an automated, open-source **PXE & NFS network operating system deployment server** built on Ubuntu Server 24.04 LTS. It enables simultaneous, USB-free OS booting and unattended installations across physical lab machines or virtual clients over a gigabit Ethernet switch.

> Originated as a final systems project for *Grado Medio SMX (Sistemas Microinformáticos y Redes)* on a personal laptop and a second-hand €8 gigabit switch — evolved into a modular, DevOps-ready deployment stack with `dnsmasq`, dynamic BIOS/UEFI GRUB2, hardened NFS low-RAM booting, Cloud-Init Autoinstall, an offline-capable Web Dashboard, Ansible automation, and local QEMU/KVM testing.
>
> 📖 **Documentación técnica completa en español:** [docs/memoria-tecnica.es.md](docs/memoria-tecnica.es.md)

---

## Architecture

```mermaid
flowchart LR
    subgraph Clients["PXE Clients (UEFI x86_64 & Legacy BIOS)"]
        C1["Classroom PC 1<br/>(8 GB RAM)"]
        C2["Classroom PC 2<br/>(UEFI)"]
        C3["QEMU/KVM<br/>Test VM"]
    end

    SW["Gigabit Switch<br/>192.168.100.0/24"]

    subgraph Server["NetBoot Lab Server (Ubuntu 24.04 LTS — 192.168.100.1)"]
        DNSMASQ["dnsmasq<br/>DHCP / ProxyDHCP + TFTP<br/>(Option 93 BIOS/UEFI)"]
        GRUB["Dynamic GRUB2<br/>core.efi / core.0<br/>+ entries.d/*.cfg"]
        APACHE["Apache2<br/>HTTP: ISOs & Autoinstall<br/>HTTPS: Web Dashboard"]
        NFS["NFS Server<br/>Loop-Mounted ISOs<br/>(Pinned Ports / NFSv4)"]
        LOG["rsyslog + logrotate<br/>/var/log/netboot-pxe.log"]
        UFW["UFW Firewall<br/>Default Deny + Strict Ports"]
    end

    C1 & C2 & C3 --> SW
    SW <-->|"1. DHCP / ProxyDHCP (UDP 67/4011)"| DNSMASQ
    SW <-->|"2. TFTP Bootloader, grub.cfg, Kernel (UDP 69)"| DNSMASQ
    DNSMASQ --> GRUB
    SW <-->|"3a. Small ISOs & Cloud-Init (TCP 80)"| APACHE
    SW <-->|"3b. Large ISOs Low-RAM RootFS (NFS)"| NFS
    DNSMASQ --> LOG
    LOG --> APACHE
    UFW -.-> Server
```

### Engineering Highlight: Solving the 8 GB RAM PXE Bottleneck with NFS

When network-booting large desktop images such as **Ubuntu Desktop 24.04 (6.6 GB)** over HTTP (`boot=casper url=http://...`), the initramfs downloads the entire ISO into RAM (`tmpfs`) before mounting it. On lab machines with **8 GB RAM**, this consistently triggers `No space left on device`.

NetBoot Lab solves this by loop-mounting large ISOs read-only on the server and exporting them via **NFS** (`netboot=nfs nfsroot=...`), allowing clients to stream the live filesystem directly over gigabit Ethernet with **zero full-ISO RAM overhead**. Unlike insecure blanket subnet firewall rules, NetBoot Lab pins auxiliary NFSv3 daemon ports (`mountd`, `statd`, `lockd`) via `/etc/nfs.conf.d/` (or runs pure **NFSv4-only on TCP 2049**) so **UFW stays locked down per-port**.

See [docs/architecture.md](docs/architecture.md) for the full boot flow, firewall matrix, and v1 → v2 engineering evolution.

---

## Key Features

| Area | Capabilities |
| :--- | :--- |
| **Network Boot (`dnsmasq`)** | Authoritative DHCP **or** non-intrusive **ProxyDHCP** (coexists safely with an existing router), built-in read-only TFTP, automatic **UEFI x86_64 & Legacy BIOS** detection via DHCP Option 93. |
| **Dynamic GRUB2 Menu** | Uses `grub-mknetdir` (`core.efi` + `core.0`) with modular `/etc/netboot-lab/entries.d/*.cfg` files assembled atomically into `/srv/tftp/grub/grub.cfg` — **no slow `bootx64.efi` binary rebuilds**. |
| **Multi-Distro CLI Automation** | `netboot-add-iso` auto-detects **Casper** (Ubuntu/Mint), **Dracut** (Fedora/RHEL/Rocky), **Archiso** (Arch Linux), **Debian Live** (Clonezilla/SystemRescue), and generic layouts; supports `--nfs` and `--auto`. |
| **Unattended Autoinstall** | Ready-to-customize Ubuntu Server & Desktop 24.04 `cloud-init` (`nocloud-net`) templates, including **Ubuntu Desktop Autoinstall over NFS** for 8 GB RAM machines. |
| **Operations Web Dashboard** | Dark-mode PHP + JSON API (`web/index.php`, `web/api.php`) with 100% offline SVG icons, live 5s AJAX polling (no scroll resets), log search/filtering, active DHCP leases, NFS exports, services, and UFW rules. |
| **DevOps & Verification** | Idempotent `scripts/install.sh`, full **Ansible playbook**, **QEMU/KVM** local PXE test harness, unified `rsyslog` + `logrotate`, and **GitHub Actions CI** (ShellCheck, `php -l`, YAML & Bash smoke tests). |

---

## Quick Start

### Option A — Automated Shell Installer (Ubuntu 24.04 LTS)

```bash
git clone https://github.com/gogaport/netboot-lab.git
cd netboot-lab

# 1. Configure your network interface, IP, DHCP mode ("dhcp" or "proxy"), and NFS mode
cp config/netboot-lab.conf.example config/netboot-lab.conf
nano config/netboot-lab.conf

# 2. Run the idempotent installer
sudo ./scripts/install.sh
```

### Option B — Ansible Deployment

```bash
cp ansible/inventory.ini.example ansible/inventory.ini
# Edit ansible/inventory.ini and ansible/group_vars/all.yml for your target host
ansible-playbook -i ansible/inventory.ini ansible/site.yml
```

Once installed, open the Web Dashboard at `https://<SERVER_IP>/` (self-signed TLS certificate is generated automatically; HTTP requests to `/` redirect to HTTPS while `/isos/` and `/autoinstall/` remain reachable over HTTP for PXE clients).

---

## Managing OS Images (CLI)

The installer registers three global commands in `/usr/local/bin`:

### Add an ISO (`netboot-add-iso`)

```bash
# Standard HTTP boot (Ubuntu Server, Fedora, Arch, Clonezilla)
sudo netboot-add-iso /mnt/ventoy/ubuntu-24.04-live-server-amd64.iso ubuntu-server --label "Ubuntu Server 24.04 LTS"
sudo netboot-add-iso /mnt/ventoy/Fedora-Workstation-Live.iso fedora --label "Fedora Workstation Live"

# Low-RAM NFS boot (recommended for 3–7 GB Desktop ISOs on 8 GB RAM clients)
sudo netboot-add-iso /mnt/ventoy/ubuntu-24.04-desktop-amd64.iso ubuntu-desktop-nfs --nfs --label "Ubuntu Desktop 24.04 LTS"
sudo netboot-add-iso /mnt/ventoy/linuxmint-22.3-xfce-64bit.iso mint-nfs --nfs --label "Linux Mint 22.3 XFCE"

# Unattended Ubuntu Cloud-Init Autoinstall (HTTP or NFS)
sudo netboot-add-iso /mnt/ventoy/ubuntu-24.04-live-server-amd64.iso ubuntu-server-auto --auto --label "Ubuntu Server 24.04"
sudo netboot-add-iso /mnt/ventoy/ubuntu-24.04-desktop-amd64.iso ubuntu-desktop-auto --auto --nfs --label "Ubuntu Desktop 24.04"
```

> **Security Note:** Before using `--auto`, generate a SHA-512 password hash (`mkpasswd -m sha-512`) and update `/var/www/netboot/autoinstall/<distro>/user-data`.

### Remove an ISO (`netboot-remove-iso`)

Automatically cleans TFTP files, HTTP symlinks/extracted rootfs, NFS `/etc/exports` + `/etc/fstab` + loop mount, modular GRUB entry, and dashboard metadata:

```bash
sudo netboot-remove-iso mint-nfs
# Non-interactive mode:
sudo netboot-remove-iso mint-nfs --yes
```

### Check Server Health (`netboot-status`)

```bash
sudo netboot-status
```

---

## Local PXE Testing with QEMU/KVM (No Physical Switch Needed)

Verify that your UEFI or BIOS GRUB2 bootloaders and dynamic menu work right on your server or workstation:

```bash
# Install QEMU + OVMF UEFI firmware
sudo apt install qemu-system-x86 ovmf

# Test UEFI network boot directly against /srv/tftp (no root required)
make test-uefi

# Test Legacy BIOS network boot
make test-bios

# Or test end-to-end against live dnsmasq on a Linux bridge:
./scripts/test-qemu.sh --arch uefi --mode bridge --bridge br0
```

---

## Repository Structure

```text
netboot-lab/
├── config/                     # Central configuration template (netboot-lab.conf.example)
├── configs/
│   ├── apache/                 # HTTP (PXE) + HTTPS (Dashboard) Apache2 vhost template
│   ├── dnsmasq/                # Dedicated DHCP and ProxyDHCP templates (BIOS + UEFI)
│   ├── grub/                   # Dynamic GRUB2 base menu header
│   ├── logrotate/              # PXE log rotation policy
│   ├── netplan/                # Sanitized static LAN Netplan example
│   ├── nfs/                    # Pinned-port NFS (Casper) & strict NFSv4-only configs
│   └── rsyslog/                # Unified dnsmasq PXE log filter
├── autoinstall/                # Sanitized Cloud-Init templates (Ubuntu Server & Desktop)
├── scripts/
│   ├── lib/common.sh           # Shared library (validation, config loader, GRUB & JSON metadata)
│   ├── install.sh              # One-command idempotent Ubuntu 24.04 installer
│   ├── add-iso.sh              # Auto-detecting multi-distro ISO importer
│   ├── remove-iso.sh           # Atomic ISO & NFS cleanup tool
│   ├── status.sh               # CLI server health report
│   └── test-qemu.sh            # Local QEMU/KVM PXE test harness (UEFI & BIOS)
├── web/
│   ├── index.php               # Offline-capable dark-mode Operations Dashboard
│   └── api.php                 # Live JSON telemetry API
├── ansible/                    # Full idempotent Ansible role & playbook
├── docs/
│   ├── architecture.md         # Deep-dive network, GRUB2 & NFS firewall architecture (EN)
│   └── memoria-tecnica.es.md   # Documentación técnica completa del proyecto (ES)
├── .github/workflows/ci.yml    # Automated ShellCheck, PHP lint, YAML & smoke test CI
└── Makefile                    # Convenient lint, install, status & QEMU test targets
```

---

## Validation & CI

Every push and pull request runs automated checks via GitHub Actions (`.github/workflows/ci.yml`), or locally with:

```bash
make lint
```

- **ShellCheck** (`shellcheck -x`) across all Bash libraries and CLI scripts
- **PHP syntax check** (`php -l`) and JSON API schema validation on `web/api.php`
- **YAML syntax validation** across Autoinstall templates, Netplan examples, Ansible playbooks, and CI workflows
- **Bash smoke tests** verifying distro name sanitization (path-traversal rejection), dynamic GRUB assembly, and ISO metadata JSON generation

---

## Author & License

Created by **Yehor Semenyuta** (SMX2C · Institut Joaquim Mir · 2025–2026).  
Released under the [MIT License](LICENSE).
