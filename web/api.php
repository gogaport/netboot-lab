<?php
/**
 * NetBoot Lab — Real-Time JSON Status API
 * Exposes installed ISOs, systemd service health, active dnsmasq DHCP leases,
 * NFS exports, UFW firewall rules, and parsed PXE log events.
 */

declare(strict_types=1);

header('Content-Type: application/json; charset=utf-8');
header('Cache-Control: no-store, no-cache, must-revalidate, max-age=0');

/**
 * Parse KEY="VALUE" lines from /etc/netboot-lab/netboot-lab.conf safely.
 *
 * @return array<string, string>
 */
function loadNetbootConfig(): array {
    $defaults = [
        'SERVER_IP'     => '192.168.100.1',
        'SUBNET_CIDR'   => '192.168.100.0/24',
        'DHCP_MODE'     => 'dhcp',
        'NFS_MODE'      => 'pinned',
        'TFTP_DIR'      => '/srv/tftp',
        'METADATA_DIR'  => '/var/lib/netboot-lab/isos',
        'LOG_FILE'      => '/var/log/netboot-pxe.log',
        'LEASES_FILE'   => '/var/lib/misc/dnsmasq.leases',
    ];

    $paths = [
        '/etc/netboot-lab/netboot-lab.conf',
        dirname(__DIR__) . '/config/netboot-lab.conf',
    ];

    foreach ($paths as $path) {
        if (!is_readable($path)) {
            continue;
        }
        $lines = file($path, FILE_IGNORE_NEW_LINES | FILE_SKIP_EMPTY_LINES);
        if ($lines === false) {
            continue;
        }
        foreach ($lines as $line) {
            $line = trim($line);
            if ($line === '' || str_starts_with($line, '#')) {
                continue;
            }
            if (preg_match('/^([A-Z0-9_]+)=(.*)$/', $line, $m)) {
                $val = trim($m[2]);
                if ((str_starts_with($val, '"') && str_ends_with($val, '"')) ||
                    (str_starts_with($val, "'") && str_ends_with($val, "'"))) {
                    $val = substr($val, 1, -1);
                }
                $defaults[$m[1]] = $val;
            }
        }
        break;
    }

    return $defaults;
}

function detectDistroIcon(string $key, string $label): string {
    $haystack = strtolower($key . ' ' . $label);
    foreach (['ubuntu', 'mint', 'fedora', 'arch', 'debian', 'clonezilla'] as $brand) {
        if (str_contains($haystack, $brand)) {
            return $brand;
        }
    }
    return 'linux';
}

function formatBytes(int $bytes): string {
    if ($bytes <= 0) {
        return '—';
    }
    $units = ['B', 'KB', 'MB', 'GB', 'TB'];
    $pow = (int) floor(log($bytes, 1024));
    $pow = min($pow, count($units) - 1);
    return sprintf('%.2f %s', $bytes / (1024 ** $pow), $units[$pow]);
}

/**
 * Discover ISOs dynamically from metadata JSON files and fallback TFTP scan.
 *
 * @param array<string, string> $cfg
 * @return array<int, array<string, mixed>>
 */
function getISOs(array $cfg): array {
    $isos = [];
    $seen = [];
    $tftpDir = $cfg['TFTP_DIR'];
    $metaDir = $cfg['METADATA_DIR'];

    if (is_dir($metaDir)) {
        $metaFiles = glob($metaDir . '/*.json') ?: [];
        sort($metaFiles);
        foreach ($metaFiles as $file) {
            $raw = @file_get_contents($file);
            if ($raw === false) {
                continue;
            }
            $data = json_decode($raw, true);
            if (!is_array($data) || empty($data['key'])) {
                continue;
            }
            $key = (string) $data['key'];
            $seen[$key] = true;
            $label = (string) ($data['label'] ?? $key);
            $sizeBytes = (int) ($data['size_bytes'] ?? 0);
            $kernelOk = is_file($tftpDir . '/' . $key . '/vmlinuz');

            $isos[] = [
                'key'         => $key,
                'label'       => $label,
                'boot_type'   => strtoupper((string) ($data['boot_type'] ?? 'generic')),
                'mode'        => strtoupper((string) ($data['mode'] ?? 'http')),
                'icon'        => detectDistroIcon($key, $label),
                'size_human'  => formatBytes($sizeBytes),
                'nfs_export'  => $data['nfs_export'] ?? null,
                'added_at'    => $data['added_at'] ?? null,
                'kernel_ok'   => $kernelOk,
            ];
        }
    }

    // Fallback: detect any manually placed distro folders in TFTP_DIR
    $ignored = ['grub', 'efi64', 'bios', 'pxelinux.cfg'];
    if (is_dir($tftpDir)) {
        $dirs = glob($tftpDir . '/*', GLOB_ONLYDIR) ?: [];
        sort($dirs);
        foreach ($dirs as $dir) {
            $key = basename($dir);
            if (isset($seen[$key]) || in_array($key, $ignored, true)) {
                continue;
            }
            $kernelOk = is_file($dir . '/vmlinuz') || is_file($dir . '/linux');
            if (!$kernelOk) {
                continue;
            }
            $isos[] = [
                'key'         => $key,
                'label'       => $key,
                'boot_type'   => 'MANUAL',
                'mode'        => 'HTTP',
                'icon'        => detectDistroIcon($key, $key),
                'size_human'  => '—',
                'nfs_export'  => null,
                'added_at'    => null,
                'kernel_ok'   => true,
            ];
        }
    }

    return $isos;
}

/**
 * @return array<int, array<string, string>>
 */
function getServices(): array {
    $services = [
        'dnsmasq'           => 'DHCP & TFTP (dnsmasq)',
        'apache2'           => 'Apache HTTP/HTTPS',
        'nfs-kernel-server' => 'NFS Server',
        'ufw'               => 'UFW Firewall',
        'rsyslog'           => 'PXE Logger (rsyslog)',
    ];

    $result = [];
    foreach ($services as $unit => $label) {
        $out = shell_exec('systemctl is-active ' . escapeshellarg($unit) . ' 2>/dev/null');
        $status = trim((string) $out);
        if ($status === '') {
            $status = 'unknown';
        }
        $result[] = [
            'unit'   => $unit,
            'name'   => $label,
            'status' => $status,
        ];
    }

    return $result;
}

/**
 * Parse active DHCP clients from dnsmasq.leases.
 * Format: <expiry_epoch> <mac> <ip> <hostname> <client_id>
 *
 * @return array<int, array<string, string>>
 */
function getActiveClients(string $leasesFile): array {
    if (!is_readable($leasesFile)) {
        return [];
    }

    $lines = file($leasesFile, FILE_IGNORE_NEW_LINES | FILE_SKIP_EMPTY_LINES);
    if ($lines === false) {
        return [];
    }

    $now = time();
    $clients = [];
    foreach ($lines as $line) {
        $parts = preg_split('/\s+/', trim($line));
        if (!$parts || count($parts) < 4) {
            continue;
        }
        $expiry = (int) $parts[0];
        if ($expiry !== 0 && $expiry < $now) {
            continue;
        }
        $clients[] = [
            'mac'      => $parts[1],
            'ip'       => $parts[2],
            'hostname' => $parts[3] === '*' ? 'unknown' : $parts[3],
            'expires'  => $expiry === 0 ? 'infinite' : date('Y-m-d H:i:s', $expiry),
        ];
    }

    return $clients;
}

/**
 * @return array<int, array<string, string>>
 */
function getNfsExports(): array {
    $out = shell_exec('sudo -n /usr/sbin/exportfs -v 2>/dev/null');
    if (!$out) {
        return [];
    }

    $exports = [];
    foreach (explode("\n", trim($out)) as $line) {
        $line = trim($line);
        if ($line === '') {
            continue;
        }
        if (preg_match('/^(\S+)\s+(\S+)$/', $line, $m)) {
            $exports[] = [
                'path'    => $m[1],
                'target'  => $m[2],
            ];
        }
    }

    return $exports;
}

/**
 * @return array<string, mixed>
 */
function getUfwStatus(): array {
    $out = shell_exec('sudo -n /usr/sbin/ufw status 2>/dev/null');
    if (!$out) {
        return ['active' => false, 'rules' => []];
    }

    $active = str_contains($out, 'Status: active');
    if (!$active) {
        return ['active' => false, 'rules' => []];
    }

    $rules = [];
    foreach (explode("\n", $out) as $line) {
        $line = trim($line);
        if (preg_match('/^(.+?)\s+(ALLOW|DENY|REJECT)(?:\s+(?:IN|OUT))?\s+(.+?)(?:\s+#\s*(.+))?$/', $line, $m)) {
            $rules[] = [
                'port'   => trim($m[1]),
                'action' => trim($m[2]),
                'from'   => trim($m[3]),
                'desc'   => isset($m[4]) ? trim($m[4]) : '',
            ];
        }
    }

    return ['active' => true, 'rules' => $rules];
}

/**
 * Read last $limit lines from log file efficiently (tail-chunk read).
 *
 * @return array<int, array<string, string>>
 */
function getLogs(string $logFile, int $limit = 100): array {
    if (!is_readable($logFile)) {
        return [];
    }

    $fh = @fopen($logFile, 'rb');
    if (!$fh) {
        return [];
    }

    // Read at most the last 128 KB to avoid memory spikes on busy servers
    $size = filesize($logFile);
    $chunkSize = 131072;
    if ($size !== false && $size > $chunkSize) {
        fseek($fh, -$chunkSize, SEEK_END);
        fgets($fh); // discard partial first line
    }

    $rawLines = [];
    while (($line = fgets($fh)) !== false) {
        $trimmed = trim($line);
        if ($trimmed !== '') {
            $rawLines[] = $trimmed;
        }
    }
    fclose($fh);

    $recent = array_reverse(array_slice($rawLines, -$limit));
    $parsed = [];

    foreach ($recent as $line) {
        // ISO management log: [2026-05-13 10:34:34] ISO added: ...
        if (preg_match('/^\[(.+?)\]\s+(.+)$/', $line, $m)) {
            $parsed[] = [
                'time'    => $m[1],
                'service' => 'netboot-cli',
                'msg'     => $m[2],
                'type'    => 'iso',
            ];
            continue;
        }

        // Standard rsyslog / ISO-8601 timestamp format
        if (preg_match('/^(\S+)\s+(\S+)\s+(\S+?)(?:\[\d+\])?:\s+(.+)$/', $line, $m)) {
            $time = substr(str_replace('T', ' ', $m[1]), 0, 19);
            $svc = $m[3];
            $msg = $m[4];
            $type = 'other';
            if (stripos($svc, 'tftp') !== false || stripos($msg, 'sent ') !== false || stripos($msg, 'RRQ') !== false) {
                $type = 'tftp';
            } elseif (stripos($svc, 'dhcp') !== false || stripos($msg, 'DHCP') !== false) {
                $type = 'dhcp';
            } elseif (stripos($msg, 'ISO') !== false) {
                $type = 'iso';
            }
            $parsed[] = [
                'time'    => $time,
                'service' => $svc,
                'msg'     => $msg,
                'type'    => $type,
            ];
            continue;
        }

        $parsed[] = [
            'time'    => '',
            'service' => 'system',
            'msg'     => $line,
            'type'    => 'other',
        ];
    }

    return $parsed;
}

$cfg = loadNetbootConfig();
$isos = getISOs($cfg);
$services = getServices();
$clients = getActiveClients($cfg['LEASES_FILE']);
$nfsExports = getNfsExports();
$ufw = getUfwStatus();
$logs = getLogs($cfg['LOG_FILE'], 100);

$activeServices = count(array_filter($services, static fn(array $s): bool => $s['status'] === 'active'));

echo json_encode([
    'server' => [
        'ip'        => $cfg['SERVER_IP'],
        'subnet'    => $cfg['SUBNET_CIDR'],
        'dhcp_mode' => strtoupper($cfg['DHCP_MODE']),
        'nfs_mode'  => strtoupper($cfg['NFS_MODE']),
        'hostname'  => gethostname() ?: 'netboot-lab',
        'timestamp' => date('Y-m-d H:i:s'),
    ],
    'stats' => [
        'isos'            => count($isos),
        'active_clients'  => count($clients),
        'active_services' => $activeServices,
        'total_services'  => count($services),
        'nfs_exports'     => count($nfsExports),
        'log_events'      => count($logs),
    ],
    'isos'        => $isos,
    'services'    => $services,
    'clients'     => $clients,
    'nfs_exports' => $nfsExports,
    'ufw'         => $ufw,
    'logs'        => $logs,
], JSON_UNESCAPED_SLASHES | JSON_PRETTY_PRINT);
