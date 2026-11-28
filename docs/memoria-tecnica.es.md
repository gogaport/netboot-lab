# Memoria Técnica — NetBoot Lab

**Servidor PXE y NFS para el Despliegue Automático de Sistemas Operativos en Red**

*Autor:* Yehor Semenyuta  
*Ciclo:* CFGM Sistemas Microinformáticos y Redes (SMX2C) · Institut Joaquim Mir · Curso 2025–2026  
*Versión:* 2.0 (adaptada y mejorada para despliegue reproducible en GitHub)

---

## 1. Introducción y Escenario de Trabajo

**NetBoot Lab** nace como proyecto final de 2.º curso de Grado Medio SMX con el objetivo de construir un servidor completo de despliegue de sistemas operativos por red (**PXE — Preboot Execution Environment**) empleando exclusivamente software libre y recursos mínimos.

### Escenario físico original (validación en aula)
- **Servidor:** Portátil personal con **Ubuntu Server 24.04 LTS** (consumo en reposo ~15–25 W frente a 150–500 W de un servidor torre convencional).
- **Switch:** TP-Link TL-SG1005D (Gigabit de 5 puertos, adquirido de segunda mano por ~8 €).
- **Clientes:** Hasta 3 equipos físicos de aula conectados en paralelo para demostrar el despliegue simultáneo sin memorias USB.
- **Almacenamiento de ISOs:** Memoria USB Ventoy automontada por UUID en `/mnt/ventoy` (con opción `nofail` en `/etc/fstab` para no bloquear el arranque si se desconecta).

### Impacto y sostenibilidad
- **Eliminación de soportes físicos (WEEE / ODS 12):** En un aula o departamento IT de 30–50 equipos, centralizar el despliegue evita decenas de memorias USB por ciclo.
- **Reutilización de hardware antiguo (NFS):** Gracias al arranque por NFS, equipos con **8 GB de RAM** pueden ejecutar e instalar distribuciones de escritorio modernas (como Ubuntu Desktop 24.04 de 6,6 GB) sin quedar obsoletos.
- **Coste de licencias 0 € (ODS 4 y 9):** Todo el stack se basa en software open-source (Ubuntu, `dnsmasq`, GRUB2, Apache2, NFS, Ansible).

---

## 2. Arquitectura y Flujo de Arranque PXE

Cuando un equipo cliente se enciende y selecciona arranque por red (*PXE IPv4*), el flujo completo de red es el siguiente:

1. **Descubrimiento DHCP / ProxyDHCP (`dnsmasq`):** El cliente envía un `DHCPDISCOVER` anunciando su arquitectura de firmware en la **Opción DHCP 93** (`0x0000` para BIOS Legacy; `0x0007`/`0x0009` para UEFI x86_64).
2. **Asignación de red y bootloader:** `dnsmasq` responde con la configuración de red (o solo metadatos PXE en modo **ProxyDHCP** si ya existe un router en la red) e indica el cargador exacto:
   - **UEFI x86_64:** `grub/x86_64-efi/core.efi`
   - **BIOS Legacy:** `grub/i386-pc/core.0`
3. **Descarga TFTP y menú GRUB2 dinámico:** El cliente descarga el cargador por TFTP (UDP 69) y a continuación lee `/srv/tftp/grub/grub.cfg` dinámicamente.
4. **Carga del kernel y `initrd`:** Al elegir un sistema operativo en el menú, GRUB descarga `vmlinuz` e `initrd` desde `/srv/tftp/<distro>/`.
5. **Carga del sistema de archivos raíz (HTTP o NFS):**
   - **HTTP (Apache2, TCP 80):** Para ISOs compactas (Ubuntu Server, Fedora, Arch Linux, Clonezilla) y ficheros de **Autoinstall** (`cloud-init`).
   - **NFS (`nfs-kernel-server`):** Para ISOs grandes de escritorio (Ubuntu Desktop, Linux Mint) en clientes con poca RAM (≤ 8 GB).

---

## 3. El Reto de los Equipos con 8 GB de RAM: HTTP vs. NFS

### El problema detectado en pruebas reales
Durante las pruebas con equipos físicos de aula de **8 GB de RAM**, las imágenes de escritorio grandes —especialmente **Ubuntu Desktop 24.04 (6,6 GB)** y **Linux Mint 22.3 (2,7 GB)**— fallaban a mitad de la carga con el error:

```text
No space left on device
Unable to find a live file system on the network
```

**Causa raíz:** Con el parámetro `boot=casper url=http://...`, el `initramfs` descarga la imagen ISO completa dentro de un sistema de archivos temporal en memoria RAM (`tmpfs`), cuyo límite por defecto es el 50 % de la RAM física (~4 GB en un PC de 8 GB).

### La solución: montaje en bucle + NFS persistente
Se integró `nfs-kernel-server` para montar la ISO en modo solo lectura sobre el servidor y exportarla directamente por red:

- **Montaje persistente (`/etc/fstab`):**
  ```fstab
  /mnt/ventoy/ubuntu-24.04-desktop-amd64.iso /srv/nfs/netboot/ubuntu-desktop iso9660 loop,ro,nofail 0 0
  ```
- **Exportación NFS (`/etc/exports`):**
  ```exports
  /srv/nfs/netboot/ubuntu-desktop 192.168.100.0/24(ro,sync,no_subtree_check,no_root_squash)
  ```
- **Entrada GRUB2:**
  ```grub
  linux (tftp,192.168.100.1)/ubuntu-desktop/vmlinuz boot=casper netboot=nfs nfsroot=192.168.100.1:/srv/nfs/netboot/ubuntu-desktop ip=dhcp nomodeset ---
  ```

De este modo, el cliente lee únicamente los bloques que necesita directamente desde el servidor a través de la red Gigabit, eliminando por completo la limitación de memoria RAM.

---

## 4. Seguridad Perimetral (UFW) y Puertos Fijos de NFS

En la primera versión académica del proyecto se detectó que UFW bloqueaba las conexiones NFS aunque se abrieran los puertos `2049` y `111`, debido a los puertos RPC dinámicos de `mountd`, `statd` y `lockd` que necesita el cliente `klibc nfsmount` (NFSv3) del `initramfs` Casper. En aquella fase se aplicó la regla amplia `ufw allow from 192.168.100.0/24`.

En la **versión 2.0**, este problema queda resuelto con buenas prácticas de producción sobre Ubuntu 24.04 LTS:
1. **Modo `pinned` (por defecto, compatible con Ubuntu/Mint Casper):** Se fijan puertos estáticos mediante `/etc/nfs.conf.d/netboot-nfs.conf` (`mountd=32767`, `statd=32765`, `lockd=32768`) y `/etc/sysctl.d/99-netboot-nfs.conf`, permitiendo abrir únicamente esos puertos concretos para la subred PXE en UFW.
2. **Modo `nfsv4` (estricto):** Desactiva NFSv2 y NFSv3 por completo, utilizando exclusivamente **TCP 2049** (ideal para clientes con `dracut` / `mount.nfs4`).

Política base de UFW:
- `default deny incoming`, `default allow outgoing`.
- Acceso SSH (`22/tcp`) y panel HTTPS (`443/tcp`) restringidos exclusivamente a las subredes de administración declaradas en `/etc/netboot-lab/netboot-lab.conf`.
- Certificado TLS autofirmado en Apache2 con redirección automática del panel web de HTTP a HTTPS, manteniendo `/isos/` y `/autoinstall/` accesibles por HTTP para los clientes en fase de prearranque.

---

## 5. Automatización mediante Scripts Bash

Toda la configuración dispersa y las rutas fijas de la versión original se han centralizado en `/etc/netboot-lab/netboot-lab.conf` y una librería común (`scripts/lib/common.sh`), ofreciendo tres utilidades globales instaladas en `/usr/local/bin/`:

### 5.1 `netboot-add-iso` (`scripts/add-iso.sh`)
Automatiza la incorporación de nuevas distribuciones con detección automática de 5 estructuras de ISO:
- **Casper:** Ubuntu Server, Ubuntu Desktop, Linux Mint (`/casper/vmlinuz`, `initrd*`).
- **Dracut:** Fedora, Rocky, Alma, RHEL (`/boot/x86_64/loader/` o `/images/pxeboot/`).
- **Archiso:** Arch Linux (extrae `airootfs.sfs` y su `.sha512` para HTTP).
- **Debian Live:** Clonezilla, SystemRescue, Debian Live (extrae `live/filesystem.squashfs` para `fetch=`).
- **Genérico:** Búsqueda heurística de respaldo.

Opciones soportadas:
- `--nfs`: Configura montaje en bucle, exportación NFS y entrada persistente en `/etc/fstab`.
- `--auto`: Genera el directorio de **Ubuntu Cloud-Init Autoinstall** (`user-data` y `meta-data`) y añade la entrada desatendida (`ds=nocloud-net;s=http://...`). Combinable con `--nfs` para instalación desatendida de Ubuntu Desktop en equipos de 8 GB de RAM.
- `--label "Nombre"`: Etiqueta legible en el menú GRUB y en el panel web.
- `--force`: Actualización idempotente de una entrada existente.

Además, ya no se recompila `bootx64.efi` en cada cambio ni se usan permisos `777`: cada distribución genera un fichero modular `/etc/netboot-lab/entries.d/<distro>.cfg` que se ensambla atómicamente en `/srv/tftp/grub/grub.cfg` (`0644`), junto a un JSON de metadatos en `/var/lib/netboot-lab/isos/<distro>.json`.

### 5.2 `netboot-remove-iso` (`scripts/remove-iso.sh`)
Valida estrictamente el nombre del distro (previniendo *path traversal*), elimina ficheros TFTP, enlaces/directorios HTTP, desmonta y limpia automáticamente `/etc/exports` y `/etc/fstab` con coincidencia exacta de campo, archiva configuraciones Autoinstall en `.bak`, borra su fichero modular de GRUB y regenera el menú.

### 5.3 `netboot-status` (`scripts/status.sh`)
Muestra en un solo comando el estado de los 5 servicios (`dnsmasq`, `apache2`, `nfs-kernel-server`, `ufw`, `rsyslog`), interfaces de red, ISOs registradas, exportaciones NFS activas, concesiones DHCP vigentes en `dnsmasq.leases`, reglas UFW y los últimos 10 eventos PXE.

---

## 6. Despliegue Desatendido (Ubuntu Autoinstall)

Las plantillas en `autoinstall/ubuntu-server/user-data.example` y `autoinstall/ubuntu-desktop/user-data.example` permiten instalar Ubuntu 24.04 sin intervención manual:
- Red DHCP automática para cualquier interfaz `en*`.
- Particionado directo (`layout: direct`).
- Instalación automática de OpenSSH Server (con soporte para claves SSH públicas y sin contraseñas en claro en el repositorio).
- Actualizaciones de seguridad aplicadas y reinicio automático al finalizar.

---

## 7. Registro Unificado e Interfaz Web de Monitorización

### Logging sin duplicados
En v1 convivían un script de bucle `journalctl -f` (`pxe-logger.sh`) y una regla `rsyslog` escribiendo en el mismo archivo sin rotación. En v2 se ha simplificado a:
- Una única regla en `/etc/rsyslog.d/30-netboot-pxe.conf` que captura todos los eventos de `dnsmasq` (DHCP y TFTP) en `/var/log/netboot-pxe.log`.
- Rotación automática semanal con compresión mediante `/etc/logrotate.d/netboot-pxe`.

### Panel Web (`web/index.php` + `web/api.php`)
- **Estética oscura "NetBoot Lab"** 100 % operativa sin conexión a internet (tipografía del sistema e iconos SVG integrados para cada distribución).
- **Actualización en tiempo real mediante AJAX (`api.php`) cada 5 segundos**, sin recargar la página completa ni perder el scroll del visor de logs, con botón de pausa.
- **Descubrimiento dinámico de ISOs:** Cualquier distribución añadida con `netboot-add-iso` aparece automáticamente con su tamaño, tipo de cargador (`CASPER`, `DRACUT`, `ARCHISO`, `LIVE`), modo (`HTTP`, `NFS`, `AUTOINSTALL`) y verificación del kernel.
- **Visibilidad completa:** Tabla de clientes DHCP activos, estado de todos los servicios (incluido NFS), exportaciones NFS activas, reglas UFW y visor de logs con búsqueda en vivo y filtros (`ALL`, `DHCP`, `TFTP`, `ISO`).

---

## 8. Evolución DevOps (v2.0)

Para llevar el proyecto de una práctica de aula a un repositorio profesional reproducible:
1. **Instalador de un comando (`scripts/install.sh`):** Despliega todo el stack de forma idempotente en cualquier Ubuntu Server 24.04 limpio.
2. **Playbook de Ansible (`ansible/site.yml`):** Permite aprovisionar uno o varios servidores NetBoot Lab como infraestructura como código (IaC).
3. **Banco de pruebas local con QEMU/KVM (`scripts/test-qemu.sh`):** Permite comprobar el arranque PXE tanto en **UEFI (OVMF)** como en **BIOS Legacy** sin necesidad de switch ni equipos físicos.
4. **Integración Continua (GitHub Actions):** Cada cambio ejecuta automáticamente `ShellCheck`, validación de sintaxis PHP (`php -l`), validación del esquema JSON de `api.php`, validación YAML de Ansible/Autoinstall/Netplan y pruebas unitarias de la librería Bash.

---

## 9. Conclusiones

NetBoot Lab demuestra que una infraestructura de despliegue en red comparable a soluciones corporativas es completamente viable con software libre y hardware modesto. Resolver problemas reales —como la memoria limitada en clientes de 8 GB con NFS, el control de puertos en UFW, el soporte dual BIOS/UEFI con `dnsmasq` y la automatización reproducible con Bash y Ansible— convierte este proyecto en una base sólida y reutilizable tanto para centros educativos como para laboratorios de administración de sistemas.
