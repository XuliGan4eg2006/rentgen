// Rentgen Landing Page interactivity:
// 1. Dotted world-map canvas with animated glowing tunnel arc (matching WorldMap)
// 2. Interactive app preview (connect/disconnect, balancer node pinning, live speed graph & clock)
// 3. Multi-platform Downloads Hub synced with GitHub Releases API

(() => {
  const REPO = 'XuliGan4eg2006/rentgen';
  const RELEASES_URL = `https://github.com/${REPO}/releases`;
  const FALLBACK_TAG = 'v0.1.1';
  const XRAY_VERSION = '26.12.31';

  // ---------------- Interactive App State ----------------
  const nodes = [
    { id: 'nl-ams-01', cc: 'NL', city: 'Amsterdam', ip: '104.28.212.41', ping: 28, x: 0.51, y: 0.30 },
    { id: 'de-fra-04', cc: 'DE', city: 'Frankfurt', ip: '185.220.101.14', ping: 34, x: 0.53, y: 0.32 },
    { id: 'fi-hel-02', cc: 'FI', city: 'Helsinki', ip: '95.217.44.88', ping: 41, x: 0.56, y: 0.24 },
  ];

  const state = {
    connected: true,
    pinnedIndex: 0,
    seconds: 512,
    downHistory: [12, 18, 24, 19, 32, 41, 36, 48, 44, 52, 39, 46, 58, 51, 43, 49, 62, 55],
    upHistory: [3, 5, 4, 7, 6, 9, 8, 11, 9, 13, 10, 8, 12, 11, 9, 14, 12, 10],
  };

  // ---------------- Dotted World Map Renderer ----------------
  // Compact continent mask polygons in normalized [0..1] equirectangular coords
  const landPolys = [
    // North America
    [[0.06, 0.20], [0.16, 0.16], [0.27, 0.20], [0.30, 0.30], [0.25, 0.42], [0.20, 0.47], [0.15, 0.42], [0.10, 0.32]],
    // Greenland
    [[0.33, 0.10], [0.41, 0.10], [0.42, 0.19], [0.36, 0.21]],
    // South America
    [[0.23, 0.52], [0.31, 0.54], [0.35, 0.65], [0.31, 0.80], [0.26, 0.88], [0.23, 0.72], [0.21, 0.58]],
    // Europe
    [[0.45, 0.22], [0.58, 0.18], [0.61, 0.28], [0.58, 0.37], [0.47, 0.38], [0.44, 0.31]],
    // Africa
    [[0.45, 0.41], [0.57, 0.41], [0.62, 0.52], [0.57, 0.75], [0.51, 0.79], [0.46, 0.62], [0.42, 0.50]],
    // Asia
    [[0.59, 0.17], [0.82, 0.18], [0.88, 0.29], [0.84, 0.45], [0.76, 0.52], [0.68, 0.49], [0.61, 0.42], [0.58, 0.31]],
    // Japan / SE Asia islands
    [[0.86, 0.33], [0.90, 0.34], [0.89, 0.42], [0.85, 0.40]],
    // Australia
    [[0.77, 0.64], [0.89, 0.64], [0.91, 0.77], [0.84, 0.81], [0.76, 0.75]],
  ];

  function pointInPoly(px, py, poly) {
    let inside = false;
    for (let i = 0, j = poly.length - 1; i < poly.length; j = i++) {
      const xi = poly[i][0], yi = poly[i][1];
      const xj = poly[j][0], yj = poly[j][1];
      const intersect = (yi > py) !== (yj > py) &&
        px < ((xj - xi) * (py - yi)) / (yj - yi + 1e-9) + xi;
      if (intersect) inside = !inside;
    }
    return inside;
  }

  function isLand(nx, ny) {
    for (let i = 0; i < landPolys.length; i++) {
      if (pointInPoly(nx, ny, landPolys[i])) return true;
    }
    return false;
  }

  function setupDotMap(canvas, { interactive }) {
    if (!canvas) return;
    const ctx = canvas.getContext('2d');
    let dots = [];
    let w = 0, h = 0;
    let phase = 0;

    function resize() {
      const rect = canvas.getBoundingClientRect();
      const dpr = Math.min(window.devicePixelRatio || 1, 2);
      w = Math.max(1, rect.width);
      h = Math.max(1, rect.height);
      canvas.width = Math.round(w * dpr);
      canvas.height = Math.round(h * dpr);
      ctx.setTransform(dpr, 0, 0, dpr, 0, 0);

      dots = [];
      const step = interactive ? 12 : 18;
      for (let y = step / 2; y < h; y += step) {
        for (let x = step / 2; x < w; x += step) {
          if (isLand(x / w, y / h)) {
            dots.push([x, y]);
          }
        }
      }
    }

    function draw() {
      ctx.clearRect(0, 0, w, h);
      const active = interactive ? state.connected : true;
      ctx.fillStyle = active ? '#3c6a74' : '#263335';
      const r = interactive ? 1.55 : 1.4;
      for (let i = 0; i < dots.length; i++) {
        ctx.beginPath();
        ctx.arc(dots[i][0], dots[i][1], r, 0, Math.PI * 2);
        ctx.fill();
      }

      if (interactive) {
        const origin = { x: w * 0.61, y: h * 0.27 };
        const chosen = nodes[state.pinnedIndex];
        const target = { x: w * chosen.x, y: h * chosen.y };

        // Secondary pins
        nodes.forEach((n, idx) => {
          if (idx === state.pinnedIndex) return;
          ctx.beginPath();
          ctx.arc(w * n.x, h * n.y, 3, 0, Math.PI * 2);
          ctx.fillStyle = '#5b7076';
          ctx.fill();
        });

        // Curved tunnel arc
        const cx = (origin.x + target.x) / 2;
        const cy = Math.min(origin.y, target.y) - 46;
        ctx.beginPath();
        ctx.moveTo(origin.x, origin.y);
        ctx.quadraticCurveTo(cx, cy, target.x, target.y);
        ctx.strokeStyle = active ? 'rgba(132, 210, 230, 0.72)' : 'rgba(91, 102, 105, 0.35)';
        ctx.lineWidth = active ? 2 : 1.25;
        ctx.setLineDash(active ? [] : [4, 4]);
        ctx.stroke();
        ctx.setLineDash([]);

        // Animated packet pulse along curve when connected
        if (active) {
          const t = (phase % 120) / 120;
          const inv = 1 - t;
          const px = inv * inv * origin.x + 2 * inv * t * cx + t * t * target.x;
          const py = inv * inv * origin.y + 2 * inv * t * cy + t * t * target.y;
          ctx.beginPath();
          ctx.arc(px, py, 3.6, 0, Math.PI * 2);
          ctx.fillStyle = '#acedff';
          ctx.shadowColor = '#84d2e6';
          ctx.shadowBlur = 12;
          ctx.fill();
          ctx.shadowBlur = 0;
        }

        // Origin & target pins
        [origin, target].forEach((pt, idx) => {
          const glow = active && idx === 1;
          if (glow) {
            const ring = 6 + ((phase % 90) / 90) * 14;
            const alpha = 0.55 * (1 - (phase % 90) / 90);
            ctx.beginPath();
            ctx.arc(pt.x, pt.y, ring, 0, Math.PI * 2);
            ctx.strokeStyle = `rgba(132, 210, 230, ${alpha.toFixed(2)})`;
            ctx.lineWidth = 1.5;
            ctx.stroke();
          }
          ctx.beginPath();
          ctx.arc(pt.x, pt.y, idx === 1 ? 4.8 : 3.8, 0, Math.PI * 2);
          ctx.fillStyle = active ? '#84d2e6' : '#899295';
          ctx.fill();
        });
      }

      phase += 1;
      requestAnimationFrame(draw);
    }

    resize();
    window.addEventListener('resize', resize);
    draw();
  }

  setupDotMap(document.getElementById('ambient-map'), { interactive: false });
  setupDotMap(document.getElementById('preview-map'), { interactive: true });

  // ---------------- Sparkline SVG Builder ----------------
  function renderSparkline(svgEl, values, color, active) {
    if (!svgEl) return;
    const width = 220;
    const height = 46;
    const max = Math.max(20, ...values);
    const pts = values.map((v, i) => {
      const x = (i / (values.length - 1)) * width;
      const y = height - 4 - ((active ? v : 0) / max) * (height - 10);
      return [x.toFixed(1), y.toFixed(1)];
    });
    const line = pts.map((p, i) => `${i === 0 ? 'M' : 'L'}${p[0]},${p[1]}`).join(' ');
    const area = `${line} L${width},${height} L0,${height} Z`;
    svgEl.innerHTML = `
      <defs>
        <linearGradient id="g-${svgEl.id}" x1="0" y1="0" x2="0" y2="1">
          <stop offset="0%" stop-color="${color}" stop-opacity="0.32" />
          <stop offset="100%" stop-color="${color}" stop-opacity="0.0" />
        </linearGradient>
      </defs>
      <path d="${area}" fill="url(#g-${svgEl.id})" />
      <path d="${line}" fill="none" stroke="${active ? color : '#3f484b'}" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" />
    `;
  }

  function formatClock(sec) {
    const h = String(Math.floor(sec / 3600)).padStart(2, '0');
    const m = String(Math.floor((sec % 3600) / 60)).padStart(2, '0');
    const s = String(sec % 60).padStart(2, '0');
    return `${h}:${m}:${s}`;
  }

  function updatePreviewUI() {
    const n = nodes[state.pinnedIndex];
    const badge = document.getElementById('sb-status-badge');
    const label = document.getElementById('sb-status-text');
    const clock = document.getElementById('sb-clock');
    const exitIp = document.getElementById('sb-exit-ip');
    const wdChip = document.getElementById('sb-wd-chip');
    const balChip = document.getElementById('sb-bal-chip');
    const btn = document.getElementById('preview-connect-btn');
    const cc = document.getElementById('preview-cc');
    const sub = document.getElementById('preview-server-sub');
    const downEl = document.getElementById('preview-down');
    const upEl = document.getElementById('preview-up');

    if (state.connected) {
      badge.classList.remove('idle');
      label.textContent = 'Connected';
      clock.textContent = formatClock(state.seconds);
      exitIp.textContent = `${n.ip} · ${n.cc}`;
      wdChip.textContent = `Direct 11 ms · Proxy ${n.ping} ms`;
      wdChip.className = 'sb-chip ok';
      balChip.textContent = `${n.id} (${n.ping} ms)`;
      balChip.className = 'sb-chip';
      btn.textContent = 'Disconnect';
      btn.className = 'connect-btn connected';
      downEl.innerHTML = `${state.downHistory[state.downHistory.length - 1].toFixed(1)} <small>MB/s</small>`;
      upEl.innerHTML = `${state.upHistory[state.upHistory.length - 1].toFixed(1)} <small>MB/s</small>`;
    } else {
      badge.classList.add('idle');
      label.textContent = 'Disconnected';
      clock.textContent = '00:00:00';
      exitIp.textContent = 'Direct connection';
      wdChip.textContent = 'Watchdog · Idle';
      wdChip.className = 'sb-chip idle';
      balChip.textContent = 'Core idle';
      balChip.className = 'sb-chip idle';
      btn.textContent = 'Connect';
      btn.className = 'connect-btn disconnected';
      downEl.innerHTML = `0.0 <small>MB/s</small>`;
      upEl.innerHTML = `0.0 <small>MB/s</small>`;
    }

    cc.textContent = n.cc;
    sub.textContent = `VLESS · Reality · Balancer (${n.city})`;

    document.querySelectorAll('.node-row').forEach((row, idx) => {
      row.classList.toggle('chosen', idx === state.pinnedIndex && state.connected);
    });

    renderSparkline(document.getElementById('spark-down'), state.downHistory, '#84d2e6', state.connected);
    renderSparkline(document.getElementById('spark-up'), state.upHistory, '#5cd6a5', state.connected);
  }

  document.getElementById('preview-connect-btn')?.addEventListener('click', () => {
    state.connected = !state.connected;
    if (state.connected) state.seconds = 0;
    updatePreviewUI();
  });

  document.querySelectorAll('.node-row').forEach((row, idx) => {
    row.addEventListener('click', () => {
      state.pinnedIndex = idx;
      if (!state.connected) state.connected = true;
      updatePreviewUI();
    });
  });

  setInterval(() => {
    if (!state.connected) return;
    state.seconds += 1;
    const lastD = state.downHistory[state.downHistory.length - 1];
    const nextD = Math.max(8, Math.min(82, lastD + (Math.random() - 0.48) * 14));
    state.downHistory.push(nextD);
    state.downHistory.shift();

    const lastU = state.upHistory[state.upHistory.length - 1];
    const nextU = Math.max(1.5, Math.min(24, lastU + (Math.random() - 0.48) * 4.5));
    state.upHistory.push(nextU);
    state.upHistory.shift();
    updatePreviewUI();
  }, 1000);

  updatePreviewUI();

  // ---------------- Downloads Hub (GitHub Releases API) ----------------
  function detectPlatform() {
    const ua = (navigator.userAgent || '').toLowerCase();
    if (ua.includes('android')) return 'android';
    if (ua.includes('iphone') || ua.includes('ipad') || ua.includes('ipod')) return 'ios';
    if (ua.includes('win')) return 'windows';
    if (ua.includes('mac')) return 'macos';
    if (ua.includes('linux')) return 'linux';
    return 'linux';
  }

  let currentTag = FALLBACK_TAG;
  let releaseUrl = RELEASES_URL;
  let assetsByName = new Map();

  function assetHref(pattern) {
    for (const [name, url] of assetsByName.entries()) {
      if (pattern.test(name)) return { name, url };
    }
    return { name: null, url: releaseUrl };
  }

  function formatSize(bytes) {
    if (!bytes) return '';
    return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
  }

  let sizesByName = new Map();

  function buildPlatformData(tag) {
    return {
      windows: {
        items: [
          {
            title: 'Windows Installer (.exe)',
            sub: 'x64 · Inno Setup · includes Xray-core + wintun.dll',
            match: /windows-x64-setup\.exe$/i,
            fallbackName: `rentgen-${tag}-windows-x64-setup.exe`,
          },
          {
            title: 'Windows Portable (.zip)',
            sub: 'x64 · Extract and run rentgen.exe anywhere',
            match: /windows-x64-portable\.zip$/i,
            fallbackName: `rentgen-${tag}-windows-x64-portable.zip`,
          },
        ],
        note: 'System proxy works without admin rights; run as Administrator when using Wintun TUN mode.',
        cmd: 'winget / Inno Setup .exe · Xray-core v' + XRAY_VERSION + ' bundled',
      },
      macos: {
        items: [
          {
            title: 'macOS Apple Silicon (.zip)',
            sub: 'arm64 · M1–M4 Macs · bundled native Xray-core',
            match: /rentgen-macos-.*-arm64\.zip$/i,
            fallbackName: `rentgen-macos-${tag}-arm64.zip`,
          },
          {
            title: 'macOS Intel (.zip)',
            sub: 'x86_64 · Intel Macs · bundled native Xray-core',
            match: /rentgen-macos-.*-x86_64\.zip$/i,
            fallbackName: `rentgen-macos-${tag}-x86_64.zip`,
          },
        ],
        note: 'Ad-hoc signed .app bundles. On first launch, clear quarantine if prompted:',
        cmd: 'xattr -dr com.apple.quarantine /Applications/rentgen.app',
      },
      linux: {
        items: [
          {
            title: 'Debian / Ubuntu (.deb)',
            sub: 'x86_64 · Ubuntu 22.04+, Debian 12+, Mint, Pop!_OS',
            match: /linux-amd64\.deb$/i,
            fallbackName: `rentgen-${tag}-linux-amd64.deb`,
          },
          {
            title: 'Fedora / RHEL / openSUSE (.rpm)',
            sub: 'x86_64 · Native RPM package with libcap dependency',
            match: /linux-x86_64\.rpm$/i,
            fallbackName: `rentgen-${tag}-linux-x86_64.rpm`,
          },
          {
            title: 'Arch / Manjaro (.pkg.tar.zst)',
            sub: 'x86_64 · Native pacman package',
            match: /linux-x86_64\.pkg\.tar\.zst$/i,
            fallbackName: `rentgen-${tag}-linux-x86_64.pkg.tar.zst`,
          },
          {
            title: 'Portable Archive (.tar.gz)',
            sub: 'x86_64 · Any Linux distro with bundled Xray-core',
            match: /linux-x86_64\.tar\.gz$/i,
            fallbackName: `rentgen-${tag}-linux-x86_64.tar.gz`,
          },
        ],
        note: 'Includes one-click "Grant caps" in Settings for rootless TUN mode (pkexec setcap + rp_filter).',
        cmd: 'sudo apt install ./rentgen-*-linux-amd64.deb',
      },
      android: {
        items: [
          {
            title: 'Android ARM64 (Recommended)',
            sub: 'arm64-v8a · Modern Android phones & tablets · 120 Hz + Widgets',
            match: /arm64-v8a\.apk$/i,
            fallbackName: `rentgen-${tag}-arm64-v8a.apk`,
          },
          {
            title: 'Android Universal APK',
            sub: 'All ABIs bundled in a single APK',
            match: /universal\.apk$/i,
            fallbackName: `rentgen-${tag}-universal.apk`,
          },
          {
            title: 'Android ARMv7 (32-bit)',
            sub: 'armeabi-v7a · Older 32-bit Android devices',
            match: /armeabi-v7a\.apk$/i,
            fallbackName: `rentgen-${tag}-armeabi-v7a.apk`,
          },
          {
            title: 'Android x86_64',
            sub: 'Chromebooks & x86_64 emulators',
            match: /x86_64\.apk$/i,
            fallbackName: `rentgen-${tag}-x86_64.apk`,
          },
        ],
        note: 'Includes embedded libXray VpnService, Home Screen widgets, Quick Settings tile & Material You Dynamic Color.',
        cmd: 'adb install rentgen-' + tag + '-arm64-v8a.apk',
      },
      ios: {
        items: [
          {
            title: 'iOS Package (.ipa)',
            sub: 'Unsigned IPA with PacketTunnel.appex + LibXray.xcframework',
            match: /rentgen-ios-(?!.*browserstack).*\.ipa$/i,
            fallbackName: `rentgen-ios-${tag}.ipa`,
          },
        ],
        note: 'Ready for Apple Developer signing / TestFlight / TrollStore with full NetworkExtension VPN support.',
        cmd: 'Includes PacketTunnel.appex + geoip.dat + geosite.dat',
      },
    };
  }

  let activePlatform = detectPlatform();

  function renderDownloads() {
    const data = buildPlatformData(currentTag)[activePlatform];
    const grid = document.getElementById('dl-grid');
    const noteEl = document.getElementById('dl-note-text');
    const cmdEl = document.getElementById('dl-note-cmd');
    const tagEl = document.getElementById('release-tag');
    const allLink = document.getElementById('release-all-link');

    tagEl.textContent = `${currentTag} · Xray v${XRAY_VERSION}`;
    allLink.href = releaseUrl;

    document.querySelectorAll('.seg-btn').forEach((b) => {
      b.classList.toggle('active', b.dataset.platform === activePlatform);
    });

    grid.innerHTML = data.items
      .map((item) => {
        const hit = assetHref(item.match);
        const size = hit.name ? formatSize(sizesByName.get(hit.name)) : '';
        const badge = size ? ` · ${size}` : '';
        return `
          <a class="dl-card" href="${hit.url}" target="_blank" rel="noopener">
            <div>
              <div class="dl-card-title">${item.title}</div>
              <div class="dl-card-sub">${item.sub}${badge}</div>
            </div>
            <span class="btn btn-glass" style="padding:7px 12px;font-size:12px;flex-shrink:0;">
              Download
            </span>
          </a>
        `;
      })
      .join('');

    noteEl.textContent = data.note;
    cmdEl.textContent = data.cmd;
  }

  document.querySelectorAll('.seg-btn').forEach((btn) => {
    btn.addEventListener('click', () => {
      activePlatform = btn.dataset.platform;
      renderDownloads();
    });
  });

  renderDownloads();

  // Fetch latest release metadata from GitHub Releases API (public repos)
  fetch(`https://api.github.com/repos/${REPO}/releases?per_page=1`, {
    headers: { Accept: 'application/vnd.github+json' },
  })
    .then((r) => (r.ok ? r.json() : null))
    .then((list) => {
      if (!Array.isArray(list) || !list.length) return;
      const rel = list[0];
      if (rel.tag_name) currentTag = rel.tag_name;
      if (rel.html_url) releaseUrl = rel.html_url;
      assetsByName = new Map();
      sizesByName = new Map();
      for (const a of rel.assets || []) {
        assetsByName.set(a.name, a.browser_download_url);
        sizesByName.set(a.name, a.size);
      }
      renderDownloads();
    })
    .catch(() => {});
})();
