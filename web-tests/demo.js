// Made-up data for the screen in a browser, injected by the tests (never part of web/). It answers
// window.RadioDemo.request(method, path) as docs/bridge-contract.md says, and gives the tests controls (window.demo).
// Cut down from PhoneBox's tools/pages/demo.js; the covers are drawn here, no files and no downloads.
// window.__demoOptions: { radio: 'picker' | 'tuned' | 'vehicle', auth: 'ok' | 'none' | 'expired', mac: 'ok' | 'none' |
// 'offline' | 'refused', device: 'mac' | 'ipad' | 'phone' | null }
(() => {
  const options = window.__demoOptions || {};
  const now = () => Date.now();
  const START = now();
  const wave = (period, lo, hi, phase = 0) => lo + (hi - lo) * (0.5 + 0.5 * Math.sin((2 * Math.PI * (now() - START)) / 1000 / period + phase));

  // ---- stations: name, owner, description, scene
  const STATIONS = [['Neon Coast FM', 'Marisol', 'Dusk drives along the water', 'coast'], ['Ocean Drive Nights', 'Marisol', 'Neon, chrome and slow traffic', 'street'],
    ['Palm Shadow Club', 'Dante', 'Warm evenings, cold drinks', 'palms'], ['Desert Run', 'Rooster', 'Long road, windows down', 'desert'],
    ['Skyline Afterhours', 'Priya', '', 'city'], ['Marina Daydream', 'Dante', 'Soft keys for slow boats', 'marina'],
    ['Rain on Neon', 'Priya', 'For when the windows blur', 'rain'], ['Poolside Static', 'Juno', 'Sunburnt disco and tape hiss', 'pool'],
    ['Swamp Frequency', 'Rooster', 'Heat, crickets and low bass', 'swamp'], ['Backroad Gold', 'Juno', 'The last hour of light', 'hills']];
  const TRACKS = [], radioSongs = [], stationStart = [], stationSize = [];
  const first = ['Velvet', 'Midnight', 'Coral', 'Electric', 'Paper', 'Golden', 'Silver', 'Lazy', 'Burning', 'Glass', 'Sugar', 'Phantom', 'Tidal', 'Crimson', 'Hollow', 'Sunset', 'Cobalt', 'Feather'];
  const second = ['Horizon', 'Causeway', 'Mirage', 'Flamingo', 'Signal', 'Summer', 'Harbor', 'Engine', 'Lagoon', 'Heartline', 'Boulevard', 'Static', 'Weekend', 'Current', 'Lantern', 'Skyway'];
  const artists = ['The Low Tides', 'Vera Solano', 'Night Ferry', 'Cassette Heat', 'Lucía Marr', 'Pelican Police', 'Dime Store Saints', 'Harbor Kids', 'Juniper Vale', 'Mono Coast', 'Ray Delmar', 'Sister Static', 'Glass Motel', 'The Overpass', 'Kito Blue'];
  STATIONS.forEach((station, p) => {
    stationStart.push(TRACKS.length);
    stationSize.push(12 + (p * 5) % 7);
    for (let n = 0; n < stationSize[p]; n++) {
      const k = TRACKS.length;
      const name = `${first[(k * 7 + p) % first.length]} ${second[(k * 5 + n) % second.length]}`;
      const by = artists[(k * 4 + p) % artists.length] + (n % 5 === 3 ? ', ' + artists[(k + 7) % artists.length] : '');
      TRACKS.push([name, by, station[0], 142000 + ((k * 37) % 113) * 1000]);
      radioSongs.push([p, n]);
    }
  });

  // Covers for the radio's songs and stations, drawn on a canvas when first asked for: no files, no downloads.
  const radioCovers = new Map();
  function radioCover(scene, seed) {
    const key = scene + seed;
    if (radioCovers.has(key)) return radioCovers.get(key);
    const S = 800, c = document.createElement('canvas');
    c.width = c.height = S;
    const g = c.getContext('2d');
    let a = seed * 7919 + 13;
    const r = (lo = 0, hi = 1) => { a = (a + 0x6D2B79F5) | 0; let t = Math.imul(a ^ (a >>> 15), 1 | a); t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t; return lo + (hi - lo) * (((t ^ (t >>> 14)) >>> 0) / 4294967296); };
    const turn = Math.round(r(-18, 18));
    const hsl = (h, s, l, al = 1) => `hsla(${h + turn}, ${s}%, ${l}%, ${al})`;
    const rect = (x, y, w, h, fill) => { g.fillStyle = fill; g.fillRect(x, y, w, h); };
    const sky = (y0, y1, stops) => { const gr = g.createLinearGradient(0, y0, 0, y1); stops.forEach((col, i) => gr.addColorStop(i / (stops.length - 1), col)); rect(0, y0, S, y1 - y0, gr); };
    const circle = (x, y, rad, fill) => { g.fillStyle = fill; g.beginPath(); g.arc(x, y, rad, 0, 7); g.fill(); };
    const halo = (x, y, rad, col, clear) => { const gr = g.createRadialGradient(x, y, 0, x, y, rad); gr.addColorStop(0, col); gr.addColorStop(1, clear); g.fillStyle = gr; g.fillRect(x - rad, y - rad, rad * 2, rad * 2); };
    const poly = (points, fill) => { g.fillStyle = fill; g.beginPath(); points.forEach(([x, y], i) => i ? g.lineTo(x, y) : g.moveTo(x, y)); g.closePath(); g.fill(); };
    const ridge = (base, height, step, fill) => { const pts = [[0, S]]; for (let x = 0; x <= S + step; x += step) pts.push([x, base - r(0, height)]); pts.push([S, S]); poly(pts, fill); };
    const stars = (n, max) => { for (let i = 0; i < n; i++) circle(r(0, S), r(0, max), r(0.6, 1.8), `rgba(255,255,255,${r(0.2, 0.9)})`); };
    const glint = (y0, y1, x, spread, col) => { for (let y = y0; y < y1; y += 7) { const k = (y - y0) / (y1 - y0); for (let i = 0; i < 3; i++) rect(x + r(-spread, spread) * (0.3 + k) - 20, y + r(-2, 2), r(12, 70) * (0.4 + k), r(2, 4), col); } };
    const palm = (x, base, height, lean, col) => {
      const tx = x + lean, ty = base - height;
      g.strokeStyle = col; g.lineCap = 'round';
      g.lineWidth = height * 0.035; g.beginPath(); g.moveTo(x, base); g.quadraticCurveTo(x + lean * 0.1, base - height * 0.55, tx, ty); g.stroke();
      for (let i = 0; i < 9; i++) {
        const ang = -Math.PI * 1.15 + i * Math.PI * 0.165 + r(-0.1, 0.1), len = height * r(0.27, 0.38);
        const ex = tx + Math.cos(ang) * len, ey = ty + Math.sin(ang) * len * 0.62 + len * 0.3;
        const mx = tx + Math.cos(ang) * len * 0.55, my = ty + Math.sin(ang) * len * 0.8 - len * 0.12;
        for (let k = 1; k < 16; k++) { // leaflets along the frond
          const t = k / 16, u = 1 - t, px = u * u * tx + 2 * u * t * mx + t * t * ex, py = u * u * ty + 2 * u * t * my + t * t * ey;
          g.lineWidth = height * 0.008; g.beginPath(); g.moveTo(px, py); g.lineTo(px + Math.cos(ang) * len * 0.1, py + len * 0.22 * (1 - t * 0.6)); g.stroke();
        }
        g.lineWidth = height * 0.012; g.beginPath(); g.moveTo(tx, ty); g.quadraticCurveTo(mx, my, ex, ey); g.stroke();
      }
    };
    const skyline = (base, lo, hi, fill, lit) => {
      for (let x = -20; x < S;) {
        const w = r(36, 92), h = r(lo, hi);
        rect(x, base - h, w, h, fill);
        if (lit) for (let y = base - h + 10; y < base - 8; y += 14) for (let wx = x + 7; wx < x + w - 8; wx += 12) if (r() < 0.28) rect(wx, y, 5, 7, r() < 0.8 ? 'rgba(255,214,140,.85)' : 'rgba(150,230,255,.8)');
        x += w + r(0, 8);
      }
    };
    const neon = (x, y, w, h, col) => { g.save(); g.shadowColor = col; g.shadowBlur = 30; rect(x, y, w, h, col); rect(x, y, w, h, col); g.restore(); };
    if (scene === 'coast') {
      sky(0, 500, [hsl(255, 55, 22), hsl(300, 50, 42), hsl(345, 80, 62), hsl(28, 95, 66)]);
      halo(470, 470, 330, hsl(40, 100, 75, 0.75), hsl(40, 100, 70, 0));
      circle(470, 462, 92, hsl(46, 100, 80));
      skyline(500, 14, 92, hsl(285, 40, 20), true);
      sky(500, S, [hsl(330, 60, 46), hsl(262, 45, 24), hsl(240, 45, 9)]);
      glint(512, S, 470, 70, hsl(38, 100, 74, 0.6));
      ridge(800, 60, 80, hsl(260, 40, 6));
      palm(95, 800, r(520, 620), r(20, 90), '#0d0714'); palm(720, 800, r(330, 430), r(-70, -20), '#0d0714');
    } else if (scene === 'street') {
      sky(0, 440, [hsl(236, 55, 8), hsl(266, 55, 22), hsl(322, 60, 40)]);
      stars(60, 200);
      skyline(440, 60, 210, hsl(246, 40, 12), true);
      sky(440, S, [hsl(280, 40, 18), hsl(240, 30, 5)]);
      poly([[0, 70], [300, 340], [300, 460], [0, 640]], hsl(250, 35, 9));
      poly([[800, 30], [500, 330], [500, 460], [800, 660]], hsl(262, 35, 11));
      for (let i = 0; i < 11; i++) {
        const left = i % 2 === 0, x = left ? r(20, 230) : r(540, 750), y = r(190, 440), w = r(8, 16), h = r(36, 120);
        const hue = [325, 188, 42, 282][i % 4], col = hsl(hue, 100, 62);
        neon(x, y, i % 3 ? w : h, i % 3 ? h : w, col);
        g.globalAlpha = 0.3; for (let k = 0; k < 14; k++) rect(x + r(-9, 9), 800 - (y - 200) * 0.3 - 300 + k * 26, r(16, 46), r(3, 9), col); g.globalAlpha = 1;
      }
      poly([[370, 460], [430, 460], [620, S], [180, S]], 'rgba(8,6,16,.55)');
      for (let i = 0; i < 7; i++) rect(398 - i * 2, 480 + i * i * 7, 4 + i * 2, 8 + i * 6, 'rgba(255,230,170,.7)');
      circle(352, 610, 7, '#ff3b52'); circle(450, 610, 7, '#ff3b52'); halo(400, 610, 120, 'rgba(255,50,90,.35)', 'rgba(255,50,90,0)');
      palm(60, 660, r(330, 400), 40, '#07040d');
    } else if (scene === 'palms') {
      sky(0, S, [hsl(208, 62, 34), hsl(292, 46, 52), hsl(350, 88, 64), hsl(30, 100, 62), hsl(46, 100, 68)]);
      for (let i = 0; i < 26; i++) { g.fillStyle = hsl(330, 90, 74, r(0.08, 0.24)); g.beginPath(); g.ellipse(r(0, S), r(80, 500), r(60, 220), r(5, 16), 0, 0, 7); g.fill(); }
      halo(400, 640, 420, hsl(48, 100, 82, 0.8), hsl(48, 100, 70, 0));
      circle(r(300, 500), 620, 110, hsl(50, 100, 82));
      ridge(760, 70, 40, '#170a16');
      [[110, 650], [270, 470], [560, 560], [700, 690]].forEach(([x, h], i) => palm(x + r(-30, 30), 800, h + r(-40, 40), (i < 2 ? 1 : -1) * r(20, 100), '#150913'));
      for (let i = 0; i < 6; i++) { const x = r(380, 640), y = r(90, 250); g.strokeStyle = '#2a1122'; g.lineWidth = 3; g.beginPath(); g.moveTo(x - 12, y - 4); g.quadraticCurveTo(x - 5, y - 9, x, y); g.quadraticCurveTo(x + 5, y - 9, x + 12, y - 4); g.stroke(); }
    } else if (scene === 'desert') {
      sky(0, 450, [hsl(214, 60, 30), hsl(190, 40, 56), hsl(36, 85, 72), hsl(18, 90, 62)]);
      halo(580, 330, 260, hsl(45, 100, 85, 0.8), hsl(45, 100, 80, 0)); circle(580, 330, 46, hsl(48, 100, 90));
      ridge(440, 140, 90, hsl(322, 24, 42)); ridge(465, 80, 55, hsl(350, 34, 34));
      sky(450, S, [hsl(24, 66, 52), hsl(14, 52, 26), hsl(8, 40, 12)]);
      poly([[386, 450], [414, 450], [760, S], [40, S]], '#241b26');
      for (const x of [[389, 392, 90, 108], [411, 408, 710, 692]]) poly([[x[0], 450], [x[1], 450], [x[3], S], [x[2], S]], 'rgba(255,245,230,.75)');
      for (let i = 0; i < 8; i++) { const y = 455 + i * i * 6, w = 2 + i * 2.2; rect(400 - w / 2, y, w, 6 + i * 6, hsl(44, 100, 60)); }
      for (let i = 0; i < 5; i++) { const x = i % 2 ? r(580, 770) : r(30, 210), y = r(500, 640), k = (y - 440) / 200; g.strokeStyle = '#152019'; g.lineCap = 'round'; g.lineWidth = 20 * k; g.beginPath(); g.moveTo(x, y); g.lineTo(x, y - 110 * k); g.moveTo(x, y - 45 * k); g.lineTo(x - 32 * k, y - 45 * k); g.lineTo(x - 32 * k, y - 80 * k); g.moveTo(x, y - 65 * k); g.lineTo(x + 30 * k, y - 65 * k); g.lineTo(x + 30 * k, y - 100 * k); g.stroke(); }
    } else if (scene === 'city') {
      sky(0, 520, [hsl(232, 60, 9), hsl(230, 52, 22), hsl(268, 46, 40), hsl(342, 60, 56)]);
      stars(150, 300);
      circle(r(560, 680), r(90, 160), 38, '#f6efe2'); halo(620, 125, 140, 'rgba(246,239,226,.2)', 'rgba(246,239,226,0)');
      skyline(520, 90, 260, hsl(250, 36, 26), false); skyline(520, 60, 330, hsl(240, 42, 12), true);
      sky(520, S, [hsl(262, 46, 24), hsl(232, 55, 7)]);
      for (let i = 0; i < 320; i++) rect(r(0, S), 524 + r(0, 1) ** 1.4 * 270, r(8, 46), 2.5, r() < 0.7 ? hsl(36, 100, 68, r(0.15, 0.55)) : hsl(196, 100, 70, r(0.15, 0.5)));
      rect(0, 516, S, 6, hsl(246, 40, 8));
    } else if (scene === 'marina') {
      sky(0, 470, [hsl(202, 52, 30), hsl(212, 40, 56), hsl(330, 50, 70), hsl(26, 90, 72)]);
      halo(230, 440, 300, hsl(36, 100, 76, 0.8), hsl(36, 100, 70, 0));
      ridge(470, 46, 60, hsl(260, 26, 32));
      sky(470, S, [hsl(20, 62, 60), hsl(216, 40, 34), hsl(224, 52, 12)]);
      glint(480, 700, 230, 80, hsl(40, 100, 80, 0.55));
      for (let i = 0; i < 6; i++) {
        const x = 60 + i * 132 + r(-30, 30), y = r(530, 660), k = (y - 400) / 200, mast = r(200, 330) * k;
        rect(x, y - mast, 3 * k, mast, '#1b1830');
        g.strokeStyle = 'rgba(25,22,45,.7)'; g.lineWidth = 1; g.beginPath(); g.moveTo(x, y - mast); g.lineTo(x + 60 * k, y); g.moveTo(x, y - mast); g.lineTo(x - 52 * k, y); g.stroke();
        poly([[x - 62 * k, y], [x + 72 * k, y], [x + 46 * k, y + 22 * k], [x - 46 * k, y + 22 * k]], '#f3e9e4');
        poly([[x - 46 * k, y + 22 * k], [x + 46 * k, y + 22 * k], [x + 36 * k, y + 30 * k], [x - 38 * k, y + 30 * k]], '#20203c');
        g.globalAlpha = 0.3; for (let j = 0; j < 12; j++) rect(x + r(-8, 8), y + 36 * k + j * 11, r(4, 12), 4, '#171430'); g.globalAlpha = 1;
      }
    } else if (scene === 'rain') {
      sky(0, S, [hsl(236, 50, 12), hsl(280, 45, 22), hsl(214, 55, 9)]);
      for (let i = 0; i < 130; i++) {
        const x = r(0, S), y = r(150, 700), rad = r(10, 62), hue = [322, 190, 38, 268, 8][Math.floor(r(0, 5))];
        halo(x, y, rad * 1.7, hsl(hue, 100, 66, r(0.14, 0.4)), hsl(hue, 100, 60, 0));
        circle(x, y, rad * 0.62, hsl(hue, 100, 72, r(0.08, 0.3)));
      }
      for (let i = 0; i < 260; i++) { const x = r(0, S), y = r(-60, S), l = r(14, 70); g.strokeStyle = `rgba(215,230,255,${r(0.06, 0.24)})`; g.lineWidth = r(1, 2.4); g.beginPath(); g.moveTo(x, y); g.lineTo(x - l * 0.12, y + l); g.stroke(); }
      for (let i = 0; i < 90; i++) { const x = r(0, S), y = r(0, S), rad = r(2, 7); circle(x, y, rad, 'rgba(10,10,28,.45)'); circle(x + rad * 0.3, y + rad * 0.35, rad * 0.45, 'rgba(230,240,255,.75)'); }
    } else if (scene === 'pool') {
      sky(0, 420, [hsl(204, 80, 56), hsl(190, 75, 74), hsl(20, 100, 84)]);
      rect(120, 170, 560, 250, hsl(348, 72, 76)); rect(150, 140, 500, 30, hsl(348, 70, 70));
      for (let row = 0; row < 3; row++) for (let col = 0; col < 8; col++) { rect(146 + col * 66, 190 + row * 70, 42, 46, hsl(198, 60, r(30, 62))); rect(140 + col * 66, 236 + row * 70, 54, 7, '#fdf0ec'); }
      neon(300, 148, 200, 9, hsl(182, 90, 60));
      palm(84, 430, 330, 26, hsl(160, 45, 18)); palm(728, 430, 290, -40, hsl(160, 45, 18));
      rect(0, 420, S, 50, '#f4e3d0');
      sky(470, S, [hsl(186, 78, 52), hsl(196, 80, 36), hsl(210, 70, 20)]);
      for (let i = 0; i < 190; i++) { const y = 478 + r(0, 1) * 320, x = r(-40, S), w = 26 + (y - 470) / 3; g.strokeStyle = hsl(176, 90, 82, r(0.2, 0.6)); g.lineWidth = r(1.5, 4); g.beginPath(); g.moveTo(x, y); g.quadraticCurveTo(x + w / 2, y + r(-13, 13), x + w, y + r(-6, 6)); g.stroke(); }
      circle(r(200, 580), r(600, 700), 52, hsl(330, 90, 66));
    } else if (scene === 'swamp') {
      sky(0, 500, [hsl(196, 52, 10), hsl(174, 44, 22), hsl(96, 30, 46), hsl(48, 70, 66)]);
      halo(520, 230, 210, hsl(58, 90, 82, 0.6), hsl(58, 90, 80, 0)); circle(520, 230, 58, hsl(56, 80, 88));
      ridge(490, 90, 26, hsl(172, 36, 18));
      sky(500, S, [hsl(70, 36, 36), hsl(178, 44, 16), hsl(196, 50, 6)]);
      glint(510, S, 520, 50, hsl(56, 90, 80, 0.4));
      for (let i = 0; i < 7; i++) {
        const x = i < 4 ? r(0, 230) : r(590, 790), base = r(540, 760), h = r(300, 560), col = hsl(176, 40, 5 + i);
        poly([[x - 30, base], [x - 7, base - h * 0.2], [x - 4, base - h], [x + 4, base - h], [x + 7, base - h * 0.2], [x + 30, base]], col);
        for (let k = 0; k < 24; k++) { const y = base - h + r(-30, h * 0.34); g.fillStyle = col; g.beginPath(); g.ellipse(x + r(-70, 70), y, r(20, 60), r(5, 13), 0, 0, 7); g.fill(); rect(x + r(-70, 70), y, 2, r(14, 60), col); }
      }
      for (let i = 0; i < 70; i++) { const x = r(0, S), y = r(380, 760); halo(x, y, 11, 'rgba(226,255,130,.8)', 'rgba(226,255,130,0)'); }
    } else {
      sky(0, 460, [hsl(214, 46, 40), hsl(28, 70, 72), hsl(36, 100, 66)]);
      halo(300, 380, 380, hsl(44, 100, 80, 0.85), hsl(44, 100, 70, 0)); circle(300, 380, 70, hsl(48, 100, 84));
      ridge(450, 150, 130, hsl(14, 34, 52)); ridge(520, 110, 90, hsl(22, 46, 40)); ridge(590, 90, 70, hsl(30, 56, 28)); ridge(670, 70, 55, hsl(26, 48, 16));
      g.strokeStyle = '#2b1c22'; g.lineCap = 'round';
      const road = () => { g.beginPath(); g.moveTo(560, 860); g.bezierCurveTo(520, 700, 160, 720, 300, 630); g.bezierCurveTo(390, 580, 470, 570, 420, 540); };
      g.lineWidth = 80; road(); g.stroke(); g.strokeStyle = hsl(44, 100, 66); g.lineWidth = 6; g.setLineDash([24, 22]); road(); g.stroke(); g.setLineDash([]);
      for (let i = 0; i < 46; i++) { const x = r(0, S), y = r(620, 790); if (x > 200 && x < 640) continue; poly([[x, y - r(50, 100)], [x - 18, y], [x + 18, y]], '#1d0f10'); }
    }
    // film grain and darkened corners, so the flat shapes read more like a photograph
    const n = document.createElement('canvas'); n.width = n.height = 200;
    const ng = n.getContext('2d'), noise = ng.createImageData(200, 200);
    for (let i = 0; i < noise.data.length; i += 4) { const v = r(0, 255); noise.data[i] = noise.data[i + 1] = noise.data[i + 2] = v; noise.data[i + 3] = 22; }
    ng.putImageData(noise, 0, 0);
    g.fillStyle = g.createPattern(n, 'repeat'); g.fillRect(0, 0, S, S);
    const v = g.createRadialGradient(S / 2, S / 2, S * 0.35, S / 2, S / 2, S * 0.75);
    v.addColorStop(0, 'rgba(10,4,20,0)'); v.addColorStop(1, 'rgba(10,4,20,.45)');
    g.fillStyle = v; g.fillRect(0, 0, S, S);
    const url = c.toDataURL('image/jpeg', 0.86);
    radioCovers.set(key, url);
    return url;
  }
  const songCover = (i) => {
    const [p, n] = radioSongs[i] || [0, i];
    return radioCover(STATIONS[n % 3 === 2 ? (p + n) % STATIONS.length : p][3], 100 + i);
  };
  // the screen asks this for the pictures behind the i.scdn.co addresses below
  const art = (url) => {
    const m = /\/image\/demoradio(p?)(\d+)$/.exec(url);
    return !m ? '' : m[1] ? radioCover(STATIONS[+m[2]][3], 7 + +m[2]) : songCover(+m[2]);
  };

  // ---- the player: what Spotify knows
  const tuned = options.radio === 'tuned';
  const player = { track: 0, playing: tuned, posMs: 47000, at: now() };
  if (!tuned) player.track = stationStart[2];
  const radio = { station: tuned ? 0 : 2, volume: 60 }; // the station playing: an index, or 'liked'
  let auth = options.auth || 'ok';
  let devices = [
    { id: 'ipad', name: 'iPad', type: 'tablet', restricted: false },
    { id: 'mac', name: 'Mac mini', type: 'computer', restricted: false },
    { id: 'phone', name: 'iPhone', type: 'smartphone', restricted: false },
  ];
  let active = options.device === undefined ? 'mac' : options.device;
  let special = null; // a song Spotify describes in its own way (a podcast, a song outside the playlists)
  const position = () => Math.min(player.playing ? player.posMs + now() - player.at : player.posMs, TRACKS[player.track][3]);
  const spotifyId = (i) => 'spotify:track:' + String(i).padStart(22, '0');
  const stationId = (p) => 'spotify:playlist:radio' + String(p).padStart(17, '0');
  const likedSongs = () => TRACKS.map((_, i) => i).filter((i) => i % 9 === 2);
  const stationSongs = (p) => (p === 'liked' ? likedSongs() : Array.from({ length: stationSize[p] }, (_, n) => stationStart[p] + n));
  const upNext = () => { const all = stationSongs(radio.station), at = Math.max(0, all.indexOf(player.track)); return [...all.slice(at + 1), ...all.slice(0, at)]; };
  function advance() {
    if (!player.playing) return;
    let done = player.posMs + now() - player.at;
    for (let n = 0; n < 50 && done >= TRACKS[player.track][3]; n++) {
      done -= TRACKS[player.track][3];
      player.track = upNext()[0];
      player.posMs = done; player.at = now();
    }
  }
  const radioTrack = (i) => ({ id: spotifyId(i), name: TRACKS[i][0], artist: TRACKS[i][1], duration: TRACKS[i][3],
    image: 'https://i.scdn.co/image/demoradio' + i, imageLarge: 'https://i.scdn.co/image/demoradio' + i });
  const start = (track) => { Object.assign(player, { track, posMs: 0, at: now(), playing: true }); special = null; };
  const setPlaying = (on) => { player.posMs = position(); player.at = now(); player.playing = on; };

  // ---- the Mac: its player is Spotify's while the music is on it, else it stays paused where it was left
  let macState = options.mac || 'ok';
  let macLeft = null; // { track, posMs } when the music is elsewhere
  let macApp = 'Spotify';
  if (active !== 'mac') macLeft = { track: player.track, posMs: position() };
  function moveTo(id, play) {
    const playing = play === undefined ? player.playing : play || player.playing;
    if (active === 'mac' && id !== 'mac') macLeft = { track: player.track, posMs: position() };
    if (id === 'mac') macLeft = null;
    active = id;
    setPlaying(playing);
  }
  function media() {
    advance();
    const track = macLeft ? macLeft.track : player.track;
    const [title, artist, album, dur] = TRACKS[track];
    return { app: macApp, title, artist, album, durMs: dur, posMs: macLeft ? macLeft.posMs : position(), ageMs: 0,
      playing: macLeft ? false : player.playing };
  }
  let pcSeq = 0;
  const stateFrame = () => ({ host: 'DESK-PC', ts: now(), pc: {
    cpu: wave(37, 8, 46), cpuName: 'AMD Ryzen 9 7950X 16-Core Processor', cpuTemp: wave(60, 52, 68), cpuPower: wave(41, 38, 96, 2),
    ramUsedGb: wave(120, 21, 24), ramTotalGb: 64, netDownBps: wave(23, 0.2e6, 9e6), netUpBps: wave(17, 40e3, 600e3, 1), seq: ++pcSeq,
    gpu: { name: 'NVIDIA GeForce RTX 4080', util: wave(29, 4, 38, 2), temp: wave(50, 46, 61), power: wave(29, 38, 140, 2), vramUsed: 5.8, vramTotal: 16 },
  }, ping: { host: '1.1.1.1', ms: wave(13, 9, 16) } });
  const limit = (label, percent, resetsAt) => ({ label, percent, resetsAt, windowSec: null });
  let quotas = null;
  const defaultQuotas = () => ({ overview: null, providers: [
    { id: 'claude', name: 'Claude', plan: 'Max 5x', updatedAt: now() - 120e3, error: null, limits: [
      limit('5-hour session', 34, START + 2.6 * 3600e3), limit('Weekly', 52, START + 3.2 * 86400e3), limit('Weekly · Fable', 9, START + 3.2 * 86400e3)] },
    { id: 'codex', name: 'Codex', plan: 'Pro', updatedAt: now() - 300e3, error: null, limits: [limit('Weekly', 27, START + 5.5 * 86400e3)] },
  ] });

  // ---- controls and records
  const log = [];
  const rules = []; // { match, status, body, times, delay }
  let held = null; // { body, delay }: Spotify's state answers are stuck on what they said at one moment
  let limited = null; // sent with every state answer
  let connectAnswer = { ok: true }, pairAnswer = { ok: true };

  const trackOrSpecial = () => special || radioTrack(player.track);
  function spotifyState() {
    if (auth !== 'ok') return { connected: false, code: auth };
    advance();
    const none = !active;
    const device = devices.find((d) => d.id === active);
    return { connected: true, current: none ? null : trackOrSpecial(), playing: none ? null : player.playing,
      queue: none ? [] : upNext().slice(0, 20).map(radioTrack),
      context: none ? null : special ? special.context : radio.station === 'liked' ? 'spotify:user:demo:collection' : stationId(radio.station),
      shuffle: false, repeat: 'context', disallows: [], progress: none ? null : position(), ageMs: 0,
      volume: device ? (device.noVolume ? null : radio.volume) : null,
      device: device ? { id: device.id, name: device.name, type: device.type } : null,
      ...(limited ? { limit: limited } : {}) };
  }

  const refused = (error, code) => ({ ok: false, error, ...(code ? { code } : {}) });
  function action(name, q) {
    if (auth !== 'ok') return refused('Not signed in', auth);
    advance();
    const wanted = q.get('device');
    if (name === 'device') {
      const id = q.get('id');
      if (!devices.some((d) => d.id === id)) return refused('Device not found');
      moveTo(id, q.get('play') === 'true');
      return { ok: true };
    }
    if (wanted && !devices.some((d) => d.id === wanted)) return refused('Device not found');
    if (['play', 'play-playlist', 'play-track', 'play-queued'].includes(name)) {
      if (wanted) moveTo(wanted, false);
      if (!active) return refused('No active device', 'no-device');
    }
    const song = TRACKS.findIndex((_, n) => spotifyId(n) === q.get('id'));
    if (name === 'play' || name === 'pause') { setPlaying(name === 'play'); return { ok: true }; }
    if (name === 'next') { start(upNext()[0]); return { ok: true }; }
    if (name === 'prev') { const u = upNext(); start(u[u.length - 1] ?? player.track); return { ok: true }; }
    if (name === 'volume') { radio.volume = Number(q.get('id')); return { ok: true }; }
    if (name === 'play-playlist') {
      const p = STATIONS.findIndex((_, n) => stationId(n) === q.get('id'));
      if (p < 0) return refused('That item is no longer available; refresh the list');
      radio.station = p;
      start(stationStart[p]);
      return { ok: true };
    }
    if ((name === 'play-track' || name === 'play-queued') && song >= 0) {
      const p = STATIONS.findIndex((_, n) => stationId(n) === q.get('playlist'));
      if (name === 'play-track') radio.station = p >= 0 ? p : 'liked';
      start(song);
      return { ok: true };
    }
    return refused('That item is no longer available; refresh the list');
  }

  function library(q) {
    if (auth !== 'ok') return { connected: false, code: auth };
    const view = q.get('view');
    if (view === 'playlists') return { connected: true, more: false, items: STATIONS.map(([name, artist, description], p) => ({ id: stationId(p), name, artist, description,
      count: stationSize[p], image: 'https://i.scdn.co/image/demoradiop' + p, imageLarge: 'https://i.scdn.co/image/demoradiop' + p })) };
    if (view === 'liked') return { connected: true, more: false, items: likedSongs().map(radioTrack) };
    const p = STATIONS.findIndex((_, n) => stationId(n) === q.get('id'));
    return { connected: true, more: false, items: p < 0 ? [] : stationSongs(p).map(radioTrack) };
  }

  const MAC_ERRORS = { none: [404, 'mac-none'], offline: [503, 'mac-offline'], refused: [403, 'mac-refused'] };
  function answer(method, path) {
    const url = new URL(path, 'http://demo'), p = url.pathname, q = url.searchParams;
    const ok = (body) => ({ status: 200, body: JSON.stringify(body) });
    if (p === '/session') return ok({ spotify: auth, mac: { state: macState, name: macState === 'none' ? null : 'DESK-PC' } });
    if (p === '/session/connect') { if (connectAnswer.ok) auth = 'ok'; return ok(connectAnswer); }
    if (p === '/session/pair') { if (pairAnswer.ok) macState = 'ok'; return ok(pairAnswer); }
    if (p === '/session/open-spotify') return ok({ ok: true });
    if (p === '/media' || p === '/state' || p === '/quotas') {
      if (macState !== 'ok') { const [status, code] = MAC_ERRORS[macState]; return { status, body: JSON.stringify({ error: 'Mac: ' + macState, code }) }; }
      return ok(p === '/media' ? { media: media() } : p === '/state' ? stateFrame() : quotas || defaultQuotas());
    }
    if (p === '/controls/spotify/state') return ok(spotifyState());
    if (p === '/controls/spotify/library') return ok(library(q));
    if (p === '/controls/spotify/devices') {
      if (auth !== 'ok') return ok({ connected: false, code: auth });
      return ok({ connected: true, items: devices.map(({ noVolume, ...d }) => ({ ...d, active: d.id === active })) });
    }
    if (p.startsWith('/controls/spotify/action/') && method === 'POST') return ok(action(p.split('/').pop(), q));
    return { status: 403, body: JSON.stringify({ error: 'Not allowed' }) };
  }

  const wait = (ms) => new Promise((r) => setTimeout(r, ms));
  async function request(method, path) {
    log.push({ t: now(), method, path });
    const rule = rules.find((r) => path.startsWith(r.match) && r.times > 0);
    if (rule) {
      rule.times--;
      if (rule.delay) await wait(rule.delay);
      if (rule.status) return { status: rule.status, body: JSON.stringify(rule.body) };
      if (rule.body) return { status: 200, body: JSON.stringify(rule.body) };
    }
    if (held && path.startsWith('/controls/spotify/state')) {
      const { body, delay } = held;
      await wait(delay);
      return { status: 200, body };
    }
    return answer(method, path);
  }

  window.RadioDemo = { request, art };
  window.demo = {
    log,
    clearLog: () => { log.length = 0; },
    spotify: spotifyState,
    media,
    stationId, spotifyId,
    /** Spotify's state answers come `delay` ms late and keep saying what is true now, until release(). */
    hold(delay = 0) { held = { body: JSON.stringify(spotifyState()), delay }; },
    release() { held = null; },
    /** The next `times` requests starting with `match` get this answer. */
    respond(match, { status, body, times = 1e9, delay = 0 }) { rules.unshift({ match, status, body, times, delay }); },
    clearRules: () => { rules.length = 0; },
    setLimit: (value) => { limited = value; },
    setAuth: (value) => { auth = value; },
    setConnectAnswer: (value) => { connectAnswer = value; },
    setPairAnswer: (value) => { pairAnswer = value; },
    setMac: (value) => { macState = value; },
    setMacApp: (value) => { macApp = value; },
    setQuotas: (value) => { quotas = value; },
    /** The devices Spotify lists; `noVolume` marks one whose volume cannot be set. */
    setDevices: (value) => { devices = value; },
    setDevice: (id) => { active = id; },
    /** A move made outside the app (on the phone, say): the music goes on playing there. */
    moveTo: (id) => moveTo(id),
    /** Something done on the Mac itself. */
    macNext() { start(upNext()[0]); },
    macPause() { setPlaying(false); },
    macPlay() { setPlaying(true); },
    seek(ms) { player.posMs = ms; player.at = now(); },
    playing: () => player.playing,
    position,
    /** Spotify plays something that is in none of the playlists: a podcast, say. */
    setSpecial(value) { special = value; player.playing = true; player.at = now(); if (active === 'mac') macApp = 'Other'; },
  };
})();
