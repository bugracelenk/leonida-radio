// The list of places the music can play, above the device button.
import { api, h, toast } from '../host.js';

const EVERY = 5000, CONFIRM_MS = 8000;
const svg = (body) => `<svg viewBox="0 0 24 24" aria-hidden="true" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">${body}</svg>`;
const ICONS = {
  computer: svg('<rect x="3" y="4" width="18" height="12" rx="1"/><path d="M8 20h8M12 16v4"/>'),
  tablet: svg('<rect x="5" y="3" width="14" height="18" rx="2"/><path d="M11 18h2"/>'),
  smartphone: svg('<rect x="7" y="2" width="10" height="20" rx="2"/><path d="M11 18h2"/>'),
  speaker: svg('<rect x="6" y="2" width="12" height="20" rx="1"/><circle cx="12" cy="15" r="3.500"/><path d="M12 6h.01"/>'),
  tv: svg('<rect x="2" y="7" width="20" height="14" rx="1"/><path d="M8 3l4 4 4-4"/>'),
  other: svg('<circle cx="12" cy="12" r="2"/><path d="M7.800 7.800a6 6 0 0 0 0 8.400M16.200 7.800a6 6 0 0 1 0 8.400M5 5a10 10 0 0 0 0 14M19 5a10 10 0 0 1 0 14"/>'),
  open: svg('<path d="M14 4h6v6M20 4l-9 9M19 14v6H4V5h6"/>'),
};
const LABELS = { computer: 'Computer', tablet: 'Tablet', smartphone: 'Phone', speaker: 'Speaker', tv: 'TV' };
export const deviceIcon = (type) => ICONS[type] || ICONS.other;

const put = (el, text) => { el.textContent = text; el.lang = /[ğĞşŞıİ]/.test(text) ? 'tr' : 'en'; return el; };
function icon(cls, name) {
  const s = h('span', cls);
  s.innerHTML = name;
  return s;
}

/** choose(device) moves the music there and rejects when Spotify refused; `close` is true when the list is done with.
 *  onClose(): the user closed the list. onAuth(code): the sign-in is gone. */
export function deviceList({ choose, onClose, onAuth }) {
  const stack = h('div', 'sr-panel-bg');
  const note = h('div', 'sr-note');
  const rows = h('div', 'sr-devrows');
  const openApp = h('button', 'sr-dev sr-devopen', icon('sr-dev-icon', ICONS.open),
    h('span', 'sr-row-text', h('span', 'sr-row-name', 'Open Spotify on this iPad')));
  openApp.type = 'button';
  openApp.onclick = () => { api('/session/open-spotify', 'POST').catch((e) => toast(e.message)); };
  const panel = h('div', 'sr-devices', stack, h('div', 'sr-panel-tint'),
    h('div', 'sr-devbody', h('div', 'sr-devtitle', 'Play music on'), note, rows, openApp));
  panel.setAttribute('role', 'dialog');
  panel.setAttribute('aria-label', 'Play music on');
  const scrim = h('div', 'sr-scrim');
  const el = h('div', 'sr-devlayer', scrim, panel);
  el.hidden = true;
  scrim.addEventListener('click', () => close(true));

  let items = null, error = '', busy = '', sig = '', timer = 0, reading = null, anchor = null, opened = 0;
  const isOpen = () => !el.hidden;

  function paint() {
    const text = error || (!items ? 'Looking for devices' : items.length ? '' : 'No devices found');
    put(note, text);
    note.hidden = !text;
    const next = JSON.stringify([items, busy]);
    if (next !== sig) {
      sig = next;
      const top = rows.scrollTop, focused = document.activeElement?.dataset?.id;
      rows.replaceChildren(...(items || []).map((d) => {
        const label = LABELS[d.type] || 'Device', waiting = busy === d.id;
        const state = waiting ? h('span', 'sr-dev-wait') : h('span', 'sr-eq', h('i'), h('i'), h('i'));
        const row = h('button', 'sr-dev' + (d.active ? ' current' : '') + (waiting ? ' waiting' : ''), icon('sr-dev-icon', deviceIcon(d.type)),
          h('span', 'sr-row-text', put(h('span', 'sr-row-name'), d.name || label),
            h('span', 'sr-row-artist', d.restricted ? label + ' · No remote control' : label)),
          h('span', 'sr-row-state', state));
        row.type = 'button';
        row.dataset.id = d.id;
        row.disabled = !!d.restricted;
        row.setAttribute('aria-label', [d.name || label, label, d.active && 'playing here', waiting && 'connecting'].filter(Boolean).join(', '));
        if (d.active) row.setAttribute('aria-current', 'true');
        if (waiting) row.setAttribute('aria-busy', 'true');
        row.onclick = () => pick(d);
        return row;
      }));
      rows.scrollTop = top;
      if (focused) [...rows.children].find((r) => r.dataset.id === focused)?.focus();
    }
    place();
  }

  // above the button, inside the screen; the blurred copy of the background lies exactly over the background
  function place() {
    if (!isOpen() || !anchor) return;
    const box = el.getBoundingClientRect(), a = anchor.getBoundingClientRect();
    const margin = Math.max(12, box.width * 0.035);
    const width = Math.min(box.width - 2 * margin, Math.max(320, box.width * 0.3));
    const right = Math.max(margin, Math.min(box.right - a.right, box.width - width - margin));
    panel.style.width = width + 'px';
    panel.style.right = right + 'px';
    panel.style.bottom = box.bottom - a.top + 8 + 'px';
    panel.style.maxHeight = Math.max(200, a.top - box.top - 8 - margin) + 'px';
    stack.style.left = -panel.offsetLeft + 'px';
    stack.style.top = -panel.offsetTop + 'px';
  }

  function read() {
    if (reading || document.hidden) return reading;
    const mine = opened;
    reading = api('/controls/spotify/devices').then((data) => {
      if (mine !== opened) return;
      if (!data.connected) { close(false); onAuth(data.code); return; }
      items = data.items || [];
      error = '';
    }).catch((e) => { if (mine === opened) error = e.message; }).finally(() => {
      reading = null;
      if (isOpen()) paint();
    });
    return reading;
  }
  // a read asked for now must not be answered by one that began before
  const reread = async () => { await reading; await read(); };

  async function pick(d) {
    if (busy || d.restricted) return;
    busy = d.id;
    const mine = opened;
    paint();
    try {
      const done = await choose(d);
      if (mine !== opened) return;
      if (done) { close(false); return; }
      // until Spotify says the music is there
      const until = Date.now() + CONFIRM_MS;
      await reread();
      while (mine === opened && Date.now() < until && !items?.some((x) => x.id === d.id && x.active)) {
        await new Promise((r) => setTimeout(r, 700));
        await read();
      }
    } catch (_) {
      if (mine === opened) await reread();
    } finally {
      if (mine === opened) { busy = ''; paint(); }
    }
  }

  function open(button) {
    anchor = button;
    if (isOpen()) { paint(); return; }
    opened++;
    items = null; error = ''; busy = ''; sig = ''; reading = null;
    el.hidden = false;
    anchor.setAttribute('aria-expanded', 'true');
    paint();
    read();
    timer = setInterval(read, EVERY);
  }
  function close(byUser) {
    if (!isOpen()) return;
    opened++;
    clearInterval(timer);
    el.hidden = true;
    anchor?.setAttribute('aria-expanded', 'false');
    if (byUser) onClose();
  }
  return { el, stack, open, close, isOpen, place, read };
}
