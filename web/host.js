// What the radio takes from its host: the few helpers the widget used from PhoneBox's main.js, and the transport of
// docs/bridge-contract.md.

/** h('div', 'cls', child, 'text', [more]) */
export function h(tag, cls, ...kids) {
  const e = document.createElement(tag);
  if (cls) e.className = cls;
  for (const k of kids.flat(3)) if (k != null && k !== false) e.append(k.nodeType ? k : String(k));
  return e;
}

// ---------------------------------------------------------------- transport
const send = (method, path) => {
  const app = window.webkit?.messageHandlers?.radio;
  if (app) return app.postMessage({ key: window.__radioKey, method, path });
  if (window.RadioDemo) return window.RadioDemo.request(method, path);
  return Promise.reject(new Error('No bridge'));
};

/** Resolves to the answer's JSON. A status outside 200-299 throws an Error with status, code and limit; so does a
 *  request that takes longer than `timeout` (code "timeout"). 0 means no timeout. */
export async function api(path, method = 'GET', timeout = 20000) {
  let timer;
  const work = send(method, path).then(({ status, body }) => {
    let data = null;
    try { data = JSON.parse(body); } catch (_) {}
    if (status < 200 || status > 299) {
      throw Object.assign(new Error(data?.error || 'HTTP ' + status), { status, code: data?.code, limit: data?.limit });
    }
    if (data === null || typeof data !== 'object') throw Object.assign(new Error('Unreadable answer'), { status });
    return data;
  });
  if (!timeout) return work;
  const deadline = new Promise((_, fail) => {
    timer = setTimeout(() => fail(Object.assign(new Error('No answer'), { code: 'timeout' })), timeout);
  });
  try { return await Promise.race([work, deadline]); } finally { clearTimeout(timer); }
}

export const store = {
  get(k, d) { try { const v = localStorage.getItem(k); return v ? JSON.parse(v) : d; } catch (_) { return d; } },
  set(k, v) { try { localStorage.setItem(k, JSON.stringify(v)); return true; } catch (_) { return false; } },
};

const reducedMotion = matchMedia('(prefers-reduced-motion: reduce)');
export const scrollBehavior = () => (reducedMotion.matches ? 'auto' : 'smooth');

const ERROR_ICON = '<svg viewBox="0 0 24 24" aria-hidden="true" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"><circle cx="12" cy="12" r="10"/><path d="M15 9l-6 6M9 9l6 6"/></svg>';
let toastTimer = 0;
export function toast(msg) {
  const t = document.getElementById('toast');
  const icon = document.createElement('template');
  icon.innerHTML = ERROR_ICON;
  t.replaceChildren(h('span', null, icon.content.firstChild, msg));
  t.className = 'toast on err';
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => { t.className = 'toast err'; }, 2600);
}

// ---------------------------------------------------------------- formats (PhoneBox's defaults: 24-hour, °C, bytes)
const pad = (n) => String(n).padStart(2, '0');
export const fmtClock = (H, M) => `${pad(H)}:${pad(M)}`;
export const r1 = (v) => (v == null ? '—' : (Math.round(v * 10) / 10).toString());
export const degText = (c) => Math.round(c) + '°C';

// ---------------------------------------------------------------- the Mac's data
/** state: the last GET /state; quotas: the last GET /quotas; mac.state: "none" | "ok" | "offline" | "refused" | null. */
export const D = { state: null, quotas: null, mac: { state: null, name: null } };

const net = { down: [], up: [] };
let netSeq = null;
export function setState(state) {
  D.state = state;
  const pc = state?.pc;
  if (!pc || (pc.seq != null && pc.seq === netSeq)) return; // the same sample again adds no point
  netSeq = pc.seq;
  for (const [key, value] of [['down', pc.netDownBps], ['up', pc.netUpBps]]) {
    net[key].push(value ?? 0);
    if (net[key].length > 90) net[key].shift();
  }
}
export const netMax = () => Math.max(1, ...net.down, ...net.up) * 1.15;

export const gpuOf = (s) => s?.pc?.gpu;
export const shortGpu = (n) => (n || 'GPU').replace(/^(NVIDIA|AMD|Intel\(R\))\s+/i, '').replace(/\((TM|R)\)/gi, '').replace(/\s+/g, ' ').trim();
/** A graphics card: its own VRAM. An integrated GPU works with dedicated + shared memory. */
export function gpuMem(g) {
  if (!g) return null;
  if (g.integrated && g.sharedTotal) return { used: (g.vramUsed || 0) + (g.sharedUsed || 0), total: (g.vramTotal || 0) + g.sharedTotal };
  return g.vramTotal ? { used: g.vramUsed || 0, total: g.vramTotal } : null;
}
export const ramPct = (s) => (Number.isFinite(s?.pc?.ramUsedGb) && s.pc.ramTotalGb > 0 ? (s.pc.ramUsedGb / s.pc.ramTotalGb) * 100 : null);

export const quotaProviders = () => D.quotas?.providers || [];
// an extra account's card is `claude@<label>`
export const quotaWanted = (want, id) => want.includes(id) || want.includes(String(id).split('@')[0]);
