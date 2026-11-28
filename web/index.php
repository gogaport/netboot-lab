<?php
/**
 * NetBoot Lab — Real-Time Web Operations Dashboard
 * 100% offline-capable (no external CDN fonts or icons required),
 * live AJAX polling via api.php with preserved scroll position and log filtering.
 */
declare(strict_types=1);
?><!DOCTYPE html>
<html lang="en">
<head>
    <meta charset="UTF-8">
    <meta name="viewport" content="width=device-width, initial-scale=1.0">
    <title>NetBoot Lab — PXE Operations Dashboard</title>
    <style>
        :root {
            --bg:         #0d1117;
            --bg2:        #161b22;
            --bg3:        #1c2128;
            --border:     #30363d;
            --green:      #3fb950;
            --blue:       #58a6ff;
            --yellow:     #d29922;
            --red:        #f85149;
            --purple:     #bc8cff;
            --text:       #e6edf3;
            --text-dim:   #8b949e;
            --text-muted: #6e7681;
            --mono:       ui-monospace, "JetBrains Mono", "Cascadia Code", Menlo, Consolas, monospace;
            --sans:       -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, Helvetica, Arial, sans-serif;
        }

        * { margin: 0; padding: 0; box-sizing: border-box; }

        body {
            background: var(--bg);
            color: var(--text);
            font-family: var(--sans);
            font-size: 14px;
            min-height: 100vh;
            line-height: 1.5;
        }

        /* HEADER */
        .header {
            background: var(--bg2);
            border-bottom: 1px solid var(--border);
            padding: 16px 24px;
            display: flex;
            align-items: center;
            justify-content: space-between;
            flex-wrap: wrap;
            gap: 12px;
        }

        .header-left { display: flex; align-items: center; gap: 12px; }

        .header-icon {
            width: 38px;
            height: 38px;
            background: linear-gradient(135deg, #2ea043, #3fb950);
            border-radius: 8px;
            display: flex;
            align-items: center;
            justify-content: center;
            color: #0d1117;
            flex-shrink: 0;
        }

        .header-title {
            font-family: var(--mono);
            font-size: 18px;
            font-weight: 700;
            letter-spacing: 0.5px;
        }

        .header-sub { font-size: 12px; color: var(--text-dim); }

        .header-right {
            display: flex;
            align-items: center;
            flex-wrap: wrap;
            gap: 12px;
        }

        .meta-pill {
            font-family: var(--mono);
            font-size: 11px;
            color: var(--text-dim);
            background: var(--bg3);
            border: 1px solid var(--border);
            border-radius: 6px;
            padding: 4px 10px;
        }

        .btn {
            font-family: var(--mono);
            font-size: 11px;
            color: var(--text);
            background: var(--bg3);
            border: 1px solid var(--border);
            border-radius: 6px;
            padding: 5px 10px;
            cursor: pointer;
            transition: border-color 0.15s, background 0.15s;
        }
        .btn:hover { border-color: var(--blue); background: #21262d; }
        .btn.active { border-color: var(--green); color: var(--green); }

        .status-dot {
            display: flex;
            align-items: center;
            gap: 6px;
            font-family: var(--mono);
            font-size: 12px;
            color: var(--green);
        }
        .dot {
            width: 8px;
            height: 8px;
            border-radius: 50%;
            background: var(--green);
            animation: pulse 2s infinite;
        }
        .dot.paused { background: var(--yellow); animation: none; }
        .dot.error  { background: var(--red); animation: none; }

        @keyframes pulse {
            0%, 100% { opacity: 1; }
            50% { opacity: 0.35; }
        }

        /* MAIN CONTAINER */
        .main { padding: 20px 24px; max-width: 1440px; margin: 0 auto; }

        /* KPI STATS */
        .stats {
            display: grid;
            grid-template-columns: repeat(4, 1fr);
            gap: 12px;
            margin-bottom: 20px;
        }
        @media (max-width: 768px) { .stats { grid-template-columns: repeat(2, 1fr); } }

        .stat {
            background: var(--bg2);
            border: 1px solid var(--border);
            border-radius: 8px;
            padding: 16px;
        }
        .stat-value {
            font-family: var(--mono);
            font-size: 28px;
            font-weight: 700;
            color: var(--blue);
            line-height: 1.1;
        }
        .stat-value.healthy { color: var(--green); }
        .stat-value.warn    { color: var(--yellow); }
        .stat-label {
            font-size: 11px;
            color: var(--text-dim);
            margin-top: 6px;
            text-transform: uppercase;
            letter-spacing: 0.8px;
        }

        /* TWO-COLUMN GRID */
        .grid {
            display: grid;
            grid-template-columns: 1.15fr 1fr;
            gap: 16px;
            margin-bottom: 16px;
        }
        @media (max-width: 960px) { .grid { grid-template-columns: 1fr; } }

        .stack { display: flex; flex-direction: column; gap: 16px; }

        /* PANELS */
        .panel {
            background: var(--bg2);
            border: 1px solid var(--border);
            border-radius: 8px;
            overflow: hidden;
        }

        .panel-header {
            padding: 12px 16px;
            border-bottom: 1px solid var(--border);
            display: flex;
            align-items: center;
            justify-content: space-between;
            flex-wrap: wrap;
            gap: 8px;
        }

        .panel-title {
            font-size: 13px;
            font-weight: 600;
            display: flex;
            align-items: center;
            gap: 8px;
        }

        .panel-badge {
            font-family: var(--mono);
            font-size: 11px;
            padding: 2px 8px;
            border-radius: 20px;
            background: var(--bg3);
            color: var(--text-dim);
            border: 1px solid var(--border);
        }

        .panel-body { padding: 12px; }

        .list { display: flex; flex-direction: column; gap: 6px; }

        .item-row {
            display: flex;
            align-items: center;
            justify-content: space-between;
            gap: 10px;
            padding: 10px 12px;
            background: var(--bg3);
            border: 1px solid var(--border);
            border-radius: 6px;
        }
        .item-row:hover { border-color: #58a6ff55; }

        .iso-left { display: flex; align-items: center; gap: 10px; min-width: 0; }
        .iso-icon { width: 26px; height: 26px; flex-shrink: 0; display: flex; align-items: center; justify-content: center; }
        .iso-title { font-size: 13px; font-weight: 500; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
        .iso-sub { font-family: var(--mono); font-size: 11px; color: var(--text-dim); }

        .badges { display: flex; align-items: center; gap: 6px; flex-shrink: 0; flex-wrap: wrap; }

        .tag {
            font-family: var(--mono);
            font-size: 10px;
            padding: 2px 7px;
            border-radius: 4px;
            border: 1px solid var(--border);
            color: var(--text-dim);
            background: var(--bg2);
        }
        .tag-green  { color: var(--green);  border-color: #3fb95055; background: #3fb95015; }
        .tag-blue   { color: var(--blue);   border-color: #58a6ff55; background: #58a6ff15; }
        .tag-yellow { color: var(--yellow); border-color: #d2992255; background: #d2992215; }
        .tag-purple { color: var(--purple); border-color: #bc8cff55; background: #bc8cff15; }
        .tag-red    { color: var(--red);    border-color: #f8514955; background: #f8514915; }

        /* TABLES */
        table { width: 100%; border-collapse: collapse; font-family: var(--mono); font-size: 12px; }
        th {
            text-align: left;
            padding: 8px 10px;
            color: var(--text-dim);
            font-size: 11px;
            border-bottom: 1px solid var(--border);
            text-transform: uppercase;
        }
        td { padding: 8px 10px; border-bottom: 1px solid #30363d66; }
        tr:last-child td { border-bottom: none; }

        /* LOG PANEL */
        .log-controls {
            display: flex;
            align-items: center;
            gap: 6px;
            flex-wrap: wrap;
        }
        .log-search {
            background: var(--bg);
            border: 1px solid var(--border);
            border-radius: 6px;
            color: var(--text);
            font-family: var(--mono);
            font-size: 12px;
            padding: 4px 10px;
            width: 210px;
        }
        .log-search:focus { outline: none; border-color: var(--blue); }

        .log-body {
            height: 320px;
            overflow-y: auto;
            scrollbar-width: thin;
            scrollbar-color: var(--border) transparent;
        }

        .log-line {
            display: grid;
            grid-template-columns: 160px 115px 1fr;
            gap: 10px;
            padding: 6px 14px;
            border-bottom: 1px solid #30363d44;
            font-family: var(--mono);
            font-size: 11px;
            line-height: 1.5;
        }
        @media (max-width: 720px) {
            .log-line { grid-template-columns: 1fr; gap: 2px; }
        }
        .log-line:hover { background: var(--bg3); }
        .log-line.dhcp  { border-left: 3px solid var(--green); }
        .log-line.tftp  { border-left: 3px solid var(--blue); }
        .log-line.iso   { border-left: 3px solid var(--yellow); }
        .log-line.other { border-left: 3px solid var(--border); }

        .log-time    { color: var(--text-muted); }
        .log-service { color: var(--yellow); overflow: hidden; text-overflow: ellipsis; }
        .log-msg     { color: var(--text); word-break: break-word; }

        .empty-state {
            padding: 28px;
            text-align: center;
            color: var(--text-muted);
            font-family: var(--mono);
            font-size: 12px;
        }

        .footer {
            text-align: center;
            padding: 16px;
            font-size: 11px;
            color: var(--text-muted);
            border-top: 1px solid var(--border);
            font-family: var(--mono);
            margin-top: 20px;
        }
    </style>
</head>
<body>

<header class="header">
    <div class="header-left">
        <div class="header-icon" aria-hidden="true">
            <svg width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.5">
                <polygon points="13 2 3 14 12 14 11 22 21 10 12 10 13 2"/>
            </svg>
        </div>
        <div>
            <div class="header-title">NetBoot Lab</div>
            <div class="header-sub">PXE Network OS Deployment &amp; NFSv4 Operations Console</div>
        </div>
    </div>

    <div class="header-right">
        <span class="meta-pill" id="server-meta">Loading server info...</span>
        <button class="btn active" id="toggle-live" type="button">Live: 5s</button>
        <button class="btn" id="refresh-now" type="button">Refresh</button>
        <div class="status-dot">
            <span class="dot" id="live-dot"></span>
            <span id="live-label">ONLINE</span>
        </div>
    </div>
</header>

<main class="main">
    <!-- KPI CARDS -->
    <section class="stats" aria-label="Server metrics">
        <div class="stat">
            <div class="stat-value" id="stat-isos">0</div>
            <div class="stat-label">Available ISOs</div>
        </div>
        <div class="stat">
            <div class="stat-value" id="stat-clients">0</div>
            <div class="stat-label">Active DHCP Clients</div>
        </div>
        <div class="stat">
            <div class="stat-value" id="stat-services">0/0</div>
            <div class="stat-label">Services Healthy</div>
        </div>
        <div class="stat">
            <div class="stat-value" id="stat-nfs">0</div>
            <div class="stat-label">Active NFS Exports</div>
        </div>
    </section>

    <!-- MAIN GRID -->
    <div class="grid">
        <!-- LEFT COLUMN: ISOS + ACTIVE CLIENTS -->
        <div class="stack">
            <section class="panel">
                <div class="panel-header">
                    <div class="panel-title">Available OS Images</div>
                    <span class="panel-badge" id="badge-isos">0 distros</span>
                </div>
                <div class="panel-body">
                    <div class="list" id="iso-list">
                        <div class="empty-state">Loading installed ISOs...</div>
                    </div>
                </div>
            </section>

            <section class="panel">
                <div class="panel-header">
                    <div class="panel-title">Active DHCP Leases</div>
                    <span class="panel-badge" id="badge-clients">0 active</span>
                </div>
                <div class="panel-body" id="clients-body">
                    <div class="empty-state">No active DHCP leases</div>
                </div>
            </section>
        </div>

        <!-- RIGHT COLUMN: SERVICES + NFS + UFW -->
        <div class="stack">
            <section class="panel">
                <div class="panel-header">
                    <div class="panel-title">Core Services</div>
                    <span class="panel-badge" id="badge-services">checking...</span>
                </div>
                <div class="panel-body">
                    <div class="list" id="service-list"></div>
                </div>
            </section>

            <section class="panel">
                <div class="panel-header">
                    <div class="panel-title">Active NFS Exports (Low-RAM Boot)</div>
                    <span class="panel-badge" id="badge-nfs">0 exports</span>
                </div>
                <div class="panel-body">
                    <div class="list" id="nfs-list">
                        <div class="empty-state">No active NFS exports</div>
                    </div>
                </div>
            </section>

            <section class="panel">
                <div class="panel-header">
                    <div class="panel-title">UFW Firewall Rules</div>
                    <span class="panel-badge" id="badge-ufw">checking...</span>
                </div>
                <div class="panel-body">
                    <div class="list" id="ufw-list"></div>
                </div>
            </section>
        </div>
    </div>

    <!-- FULL-WIDTH LOG VIEWER -->
    <section class="panel">
        <div class="panel-header">
            <div class="panel-title">Real-Time PXE Event Log</div>
            <div class="log-controls">
                <input class="log-search" id="log-search" type="search" placeholder="Filter by IP, MAC, filename...">
                <button class="btn active" data-filter="all" type="button">ALL</button>
                <button class="btn" data-filter="dhcp" type="button">DHCP</button>
                <button class="btn" data-filter="tftp" type="button">TFTP</button>
                <button class="btn" data-filter="iso" type="button">ISO</button>
                <span class="panel-badge" id="badge-logs">0 events</span>
            </div>
        </div>
        <div class="log-body" id="log-body">
            <div class="empty-state">Waiting for PXE events...</div>
        </div>
    </section>
</main>

<footer class="footer">
    NetBoot Lab · Open-Source PXE &amp; NFS Deployment Server · Last sync: <span id="last-sync">—</span>
</footer>

<script>
(() => {
    const POLL_MS = 5000;
    let liveEnabled = true;
    let activeFilter = 'all';
    let lastLogs = [];
    let timerId = null;

    // Offline inline SVG badges per distribution family
    const ICONS = {
        ubuntu:     '<svg width="24" height="24" viewBox="0 0 24 24"><circle cx="12" cy="12" r="10" fill="#E95420"/><circle cx="12" cy="12" r="4" fill="none" stroke="#fff" stroke-width="2"/><circle cx="18" cy="12" r="1.6" fill="#fff"/><circle cx="9" cy="6.8" r="1.6" fill="#fff"/><circle cx="9" cy="17.2" r="1.6" fill="#fff"/></svg>',
        mint:       '<svg width="24" height="24" viewBox="0 0 24 24"><rect x="2" y="2" width="20" height="20" rx="5" fill="#69B53F"/><path d="M7 8v6a3 3 0 0 0 3 3h7v-5a2 2 0 0 0-2-2h-1v4h-2v-4h-1a1 1 0 0 0-1 1v3H9V8H7z" fill="#fff"/></svg>',
        fedora:     '<svg width="24" height="24" viewBox="0 0 24 24"><circle cx="12" cy="12" r="10" fill="#3C6EB4"/><text x="12" y="16" text-anchor="middle" fill="#fff" font-family="monospace" font-weight="bold" font-size="13">f</text></svg>',
        arch:       '<svg width="24" height="24" viewBox="0 0 24 24"><polygon points="12,3 21,20 15,17 12,19 9,17 3,20" fill="#1793D1"/></svg>',
        debian:     '<svg width="24" height="24" viewBox="0 0 24 24"><circle cx="12" cy="12" r="10" fill="#A80030"/><path d="M12 6a6 6 0 1 1-4.2 10.2" fill="none" stroke="#fff" stroke-width="2" stroke-linecap="round"/></svg>',
        clonezilla: '<svg width="24" height="24" viewBox="0 0 24 24"><rect x="3" y="4" width="18" height="16" rx="3" fill="#2ea043"/><text x="12" y="15" text-anchor="middle" fill="#fff" font-family="monospace" font-weight="bold" font-size="10">CZ</text></svg>',
        linux:      '<svg width="24" height="24" viewBox="0 0 24 24"><circle cx="12" cy="12" r="10" fill="#30363d"/><text x="12" y="15" text-anchor="middle" fill="#e6edf3" font-family="monospace" font-weight="bold" font-size="10">OS</text></svg>'
    };

    const el = (id) => document.getElementById(id);

    function esc(str) {
        return String(str ?? '').replace(/[&<>"']/g, (c) => ({
            '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;'
        }[c]));
    }

    function modeBadgeClass(mode) {
        if (mode.includes('AUTO')) return 'tag-purple';
        if (mode.includes('NFS'))  return 'tag-green';
        return 'tag-blue';
    }

    function renderISOs(isos) {
        const container = el('iso-list');
        el('badge-isos').textContent = `${isos.length} distro${isos.length === 1 ? '' : 's'}`;
        if (!isos.length) {
            container.innerHTML = '<div class="empty-state">No ISOs imported yet. Run: sudo netboot-add-iso &lt;iso&gt; &lt;name&gt;</div>';
            return;
        }
        container.innerHTML = isos.map((iso) => `
            <div class="item-row">
                <div class="iso-left">
                    <div class="iso-icon">${ICONS[iso.icon] || ICONS.linux}</div>
                    <div>
                        <div class="iso-title">${esc(iso.label)}</div>
                        <div class="iso-sub">${esc(iso.key)} · ${esc(iso.size_human)}</div>
                    </div>
                </div>
                <div class="badges">
                    <span class="tag">${esc(iso.boot_type)}</span>
                    <span class="tag ${modeBadgeClass(iso.mode)}">${esc(iso.mode)}</span>
                    <span class="tag ${iso.kernel_ok ? 'tag-green' : 'tag-red'}">${iso.kernel_ok ? 'READY' : 'NO KERNEL'}</span>
                </div>
            </div>
        `).join('');
    }

    function renderClients(clients) {
        const container = el('clients-body');
        el('badge-clients').textContent = `${clients.length} active`;
        if (!clients.length) {
            container.innerHTML = '<div class="empty-state">No active DHCP leases</div>';
            return;
        }
        container.innerHTML = `
            <table>
                <thead><tr><th>IP Address</th><th>MAC Address</th><th>Hostname</th><th>Expires</th></tr></thead>
                <tbody>
                    ${clients.map((c) => `
                        <tr>
                            <td style="color:var(--blue)">${esc(c.ip)}</td>
                            <td>${esc(c.mac)}</td>
                            <td>${esc(c.hostname)}</td>
                            <td style="color:var(--text-dim)">${esc(c.expires)}</td>
                        </tr>
                    `).join('')}
                </tbody>
            </table>
        `;
    }

    function renderServices(services) {
        const active = services.filter((s) => s.status === 'active').length;
        el('badge-services').textContent = `${active}/${services.length} active`;
        el('service-list').innerHTML = services.map((s) => {
            const cls = s.status === 'active' ? 'tag-green' : (s.status === 'inactive' || s.status === 'failed' ? 'tag-red' : 'tag-yellow');
            return `
                <div class="item-row">
                    <span style="font-family:var(--mono);font-size:12px;">${esc(s.name)}</span>
                    <span class="tag ${cls}">${esc(s.status.toUpperCase())}</span>
                </div>
            `;
        }).join('');
    }

    function renderNfsExports(exportsList) {
        const container = el('nfs-list');
        el('badge-nfs').textContent = `${exportsList.length} export${exportsList.length === 1 ? '' : 's'}`;
        if (!exportsList.length) {
            container.innerHTML = '<div class="empty-state">No active NFS exports</div>';
            return;
        }
        container.innerHTML = exportsList.map((e) => `
            <div class="item-row">
                <span style="font-family:var(--mono);font-size:12px;color:var(--green)">${esc(e.path)}</span>
                <span class="tag">${esc(e.target)}</span>
            </div>
        `).join('');
    }

    function renderUfw(ufw) {
        const container = el('ufw-list');
        el('badge-ufw').textContent = ufw.active ? `${ufw.rules.length} rules` : 'INACTIVE';
        if (!ufw.active) {
            container.innerHTML = '<div class="empty-state" style="color:var(--red)">UFW firewall is inactive or unreadable</div>';
            return;
        }
        container.innerHTML = ufw.rules.map((r) => `
            <div class="item-row" style="font-family:var(--mono);font-size:11px;">
                <span style="color:var(--blue);min-width:80px">${esc(r.port)}</span>
                <span style="color:var(--text-dim);flex:1">${esc(r.from)}</span>
                <span style="color:var(--text)">${esc(r.desc)}</span>
                <span class="tag ${r.action === 'ALLOW' ? 'tag-green' : 'tag-red'}">${esc(r.action)}</span>
            </div>
        `).join('');
    }

    function renderLogs() {
        const container = el('log-body');
        const query = el('log-search').value.trim().toLowerCase();
        const filtered = lastLogs.filter((l) => {
            if (activeFilter !== 'all' && l.type !== activeFilter) return false;
            if (query && !(`${l.time} ${l.service} ${l.msg}`).toLowerCase().includes(query)) return false;
            return true;
        });

        el('badge-logs').textContent = `${filtered.length} shown`;
        if (!filtered.length) {
            container.innerHTML = '<div class="empty-state">No matching PXE log entries</div>';
            return;
        }

        const prevScroll = container.scrollTop;
        container.innerHTML = filtered.map((l) => `
            <div class="log-line ${esc(l.type)}">
                <span class="log-time">${esc(l.time)}</span>
                <span class="log-service">${esc(l.service)}</span>
                <span class="log-msg">${esc(l.msg)}</span>
            </div>
        `).join('');
        container.scrollTop = prevScroll;
    }

    async function fetchStatus() {
        try {
            const resp = await fetch('api.php', { cache: 'no-store' });
            if (!resp.ok) throw new Error(`HTTP ${resp.status}`);
            const data = await resp.json();

            el('server-meta').textContent = `${data.server.ip} · ${data.server.dhcp_mode} · NFS:${data.server.nfs_mode}`;
            el('last-sync').textContent = data.server.timestamp;
            el('stat-isos').textContent = data.stats.isos;
            el('stat-clients').textContent = data.stats.active_clients;
            el('stat-nfs').textContent = data.stats.nfs_exports;

            const svcEl = el('stat-services');
            svcEl.textContent = `${data.stats.active_services}/${data.stats.total_services}`;
            svcEl.className = 'stat-value ' + (data.stats.active_services === data.stats.total_services ? 'healthy' : 'warn');

            renderISOs(data.isos);
            renderClients(data.clients);
            renderServices(data.services);
            renderNfsExports(data.nfs_exports);
            renderUfw(data.ufw);

            lastLogs = data.logs || [];
            renderLogs();

            el('live-dot').className = liveEnabled ? 'dot' : 'dot paused';
            el('live-label').textContent = liveEnabled ? 'ONLINE' : 'PAUSED';
        } catch (err) {
            el('live-dot').className = 'dot error';
            el('live-label').textContent = 'OFFLINE';
            console.error('Failed to poll api.php:', err);
        }
    }

    function resetTimer() {
        if (timerId) clearInterval(timerId);
        if (liveEnabled) {
            timerId = setInterval(fetchStatus, POLL_MS);
        }
    }

    el('toggle-live').addEventListener('click', () => {
        liveEnabled = !liveEnabled;
        const btn = el('toggle-live');
        btn.textContent = liveEnabled ? 'Live: 5s' : 'Paused';
        btn.classList.toggle('active', liveEnabled);
        el('live-dot').className = liveEnabled ? 'dot' : 'dot paused';
        el('live-label').textContent = liveEnabled ? 'ONLINE' : 'PAUSED';
        resetTimer();
    });

    el('refresh-now').addEventListener('click', fetchStatus);
    el('log-search').addEventListener('input', renderLogs);

    document.querySelectorAll('[data-filter]').forEach((btn) => {
        btn.addEventListener('click', () => {
            activeFilter = btn.dataset.filter;
            document.querySelectorAll('[data-filter]').forEach((b) => b.classList.remove('active'));
            btn.classList.add('active');
            renderLogs();
        });
    });

    fetchStatus();
    resetTimer();
})();
</script>
</body>
</html>
