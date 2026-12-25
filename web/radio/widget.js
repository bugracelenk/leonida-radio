import { D, api, degText, fmtClock, gpuMem, gpuOf, h, netMax, quotaProviders, quotaWanted, r1, ramPct, scrollBehavior, shortGpu, store,
  toast } from '../host.js';
import { deviceIcon, deviceList } from './devices.js';

// ---------------------------------------------------------------- Spotify radio
// The user's Spotify playlists as radio stations, the current song's cover as the background: the picker or tuned in. The
// picker's menu also has Vehicle: the Mac's and Claude's usage.

// Spotify's image servers only. The browser demo (web-tests/demo.js) keeps the same addresses and supplies its own
// locally drawn pictures for them through RadioDemo.art, which the app never defines.
const SPOTIFY_COVER = /^https:\/\/(?:(?:i\.scdn\.co|image-cdn-ak\.spotifycdn\.com|image-cdn-fa\.spotifycdn\.com)\/image|mosaic\.scdn\.co\/[0-9]+)\/[A-Za-z0-9]+$/;
const coverSrc = (url) => {
  if (!SPOTIFY_COVER.test(url || '')) return '';
  return window.RadioDemo?.art?.(url) || url;
};
const svgUrl = (body, box = '0 0 100 100') => 'data:image/svg+xml,' + encodeURIComponent(`<svg xmlns="http://www.w3.org/2000/svg" viewBox="${box}" width="640" height="640">${body}</svg>`);
// Liked Songs has no cover of its own
const LIKED_COVER = svgUrl('<defs><linearGradient id="g" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#ff4f9a"/><stop offset=".55" stop-color="#7a35d6"/><stop offset="1" stop-color="#1d1b5e"/></linearGradient></defs>'
  + '<rect width="100" height="100" fill="url(#g)"/><path fill="#fff" d="M50 70C35 60 27 52 27 43c0-6 5-11 11-11 5 0 9 3 12 7 3-4 7-7 12-7 6 0 11 5 11 11 0 9-8 17-23 27z"/>');

const ICONS = {
  play: '<svg viewBox="0 0 24 24" aria-hidden="true"><path fill="currentColor" d="M7 4.5v15L20 12z"/></svg>',
  prev: '<svg viewBox="0 0 24 24" aria-hidden="true"><path fill="currentColor" d="M5.500 5H8v14H5.500zM19 5v14l-10-7z"/></svg>',
  next: '<svg viewBox="0 0 24 24" aria-hidden="true"><path fill="currentColor" d="M16 5h2.500v14H16zM5 5l10 7-10 7z"/></svg>',
  pause: '<svg viewBox="0 0 24 24" aria-hidden="true"><path fill="currentColor" d="M6 5h4.200v14H6zm7.800 0H18v14h-4.200z"/></svg>',
  speaker: '<svg viewBox="0 0 24 24" aria-hidden="true"><path fill="currentColor" d="M3 9h4l5-4.500v15L7 15H3zm12.500-.800a5.200 5.200 0 0 1 0 7.600l-1.200-1.200a3.500 3.500 0 0 0 0-5.200zm2.500-2.600a9 9 0 0 1 0 12.800l-1.200-1.200a7.200 7.200 0 0 0 0-10.400z"/></svg>',
  cross: '<svg viewBox="0 0 24 24" aria-hidden="true"><path stroke="currentColor" stroke-width="3" stroke-linecap="square" d="M7 7l10 10M17 7L7 17"/></svg>',
};

const clock = (s) => Math.floor(s / 60) + ':' + String(s % 60).padStart(2, '0');
const fmt = (ms) => (ms > 0 ? clock(Math.round(ms / 1000)) : '');

// ---------------------------------------------------------------- Spotify data
const hub = {
  st: null, stErr: '', stAt: 0, stRead: 0, stBusy: false, stAgain: false,
  offline: false, // Spotify cannot be reached: the last picture stays
  limit: null, limitedSince: 0, // the last limit Spotify reported ({ kind, until, seen }), and since when it has lasted
  lib: null, libAt: 0, libWait: 0, libErr: '', libBusy: false,
  tracks: new Map(), // station id -> { items, page, more, note, at, busy }
  tuned: undefined, // the station last tuned in here (kept on the device), for answers with no playing context
  expect: null, // { id, until }: just tuned, Spotify may still report the playlist from before
  playHold: null, // { value, pos, at, until }: play/pause was tapped
  media: null, // the Mac's own Spotify player, see absorbMedia
  mediaKey: null,
  movedAt: -Infinity, // when the music was last moved to another device from here
  away: false, // the music is not on the Mac: its report does not count until it plays again
  pending: null, // what was asked for while Spotify had no device: done on the device picked
  claim: null, // a song shown before the data has it, see claim()
  shown: null, history: [], ended: '', endTimer: 0, lastCover: '',
  volume: null, // { value, until }: the Spotify volume just set here
  views: null, // the screen, once it is built
};
const later = (fn, ms) => setTimeout(fn, ms);
const publish = () => hub.views?.render();
const NO_ANSWER = 'Spotify did not answer';

function sawLimit(limit) {
  if (!limit) { hub.limitedSince = 0; return; }
  if (!hub.limit || hub.limit.kind !== limit.kind || hub.limit.until !== limit.until) hub.limit = { ...limit, seen: Date.now() };
  hub.limitedSince ||= Date.now();
}
// never signed in, or the sign-in is gone: nothing Spotify said before counts
function signedOut(code) {
  hub.st = { connected: false, code: code === 'expired' ? 'expired' : 'none' };
  hub.lib = null; hub.libErr = ''; hub.libAt = Date.now(); hub.libWait = 30000;
  hub.expect = null; hub.claim = null; hub.playHold = null; hub.offline = false; hub.limitedSince = 0;
}
function failedRead(e) {
  if (e.code === 'offline') { hub.offline = true; return ''; }
  if (e.limit) { sawLimit(e.limit); return ''; }
  return e.message || NO_ANSWER;
}

// force: the song changed or a control was used, so Spotify is asked for a young answer
async function readState(force) {
  if (document.hidden) return; // everything is read again on the way back
  if (hub.stBusy) { if (force) hub.stAgain = true; return; }
  hub.stBusy = true;
  hub.stAt = Date.now();
  try {
    const data = await api('/controls/spotify/state' + (force ? '?fresh=1' : ''), 'GET', 20000);
    hub.stErr = ''; hub.offline = false;
    if (data.connected === false) signedOut(data.code);
    else {
      if (hub.st?.connected === false) hub.libAt = 0; // signed in again: the stations are read now, not in half a minute
      hub.st = data; hub.stRead = performance.now(); sawLimit(data.limit);
    }
  } catch (e) { hub.stErr = failedRead(e); }
  finally {
    hub.stBusy = false;
    publish();
    if (hub.stAgain) { hub.stAgain = false; readState(true); }
  }
}
// Spotify's own servers are a few seconds behind the Mac's player, so a change is read more than once
const refreshSoon = () => { readState(true); for (const ms of [1200, 3000, 4500]) later(() => readState(true), ms); };

const libraryQuery = (values) => api('/controls/spotify/library?' + new URLSearchParams(values), 'GET', 20000);

async function readLib() {
  if (document.hidden || hub.libBusy || (hub.libAt && Date.now() - hub.libAt < hub.libWait)) return;
  hub.libBusy = true;
  try {
    let list = [], data = null;
    for (let page = 0; page < 10; page++) {
      data = await libraryQuery({ view: 'playlists', page: String(page) });
      if (!data.connected) break;
      list = list.concat(data.items || []);
      if (!data.more) break;
    }
    if (!data.connected) signedOut(data.code);
    else { hub.lib = list; hub.libErr = ''; hub.libWait = 600000; hub.offline = false; }
  } catch (e) { hub.libErr = failedRead(e); hub.libWait = 10000; }
  finally { hub.libAt = Date.now(); hub.libBusy = false; publish(); }
}

// next: the page to add; without it the list is read again from the start, as far as it was
async function readTracks(id, next) {
  if (document.hidden) return;
  let entry = hub.tracks.get(id);
  if (!entry) hub.tracks.set(id, entry = { items: [], page: 0, more: false, note: '', at: 0, busy: false });
  if (entry.busy) return;
  if (next == null && entry.at && Date.now() - entry.at < 600000) return;
  entry.busy = true;
  try {
    let items = next == null ? [] : entry.items, data = null;
    const last = next == null ? entry.page : next;
    for (let page = next == null ? 0 : next; page <= last; page++) {
      const q = { view: id === 'liked' ? 'liked' : 'playlist', page: String(page) };
      if (id !== 'liked') q.id = id;
      data = await libraryQuery(q);
      if (!data.connected) break;
      items = items.concat(data.items || []);
      if (!data.more) break;
    }
    entry.at = Date.now();
    if (!data.connected) { entry.note = ''; entry.more = false; entry.at -= 570000; signedOut(data.code); } // again in 30 s
    else { entry.items = items; entry.page = last; entry.more = !!data.more; entry.note = data.note || ''; }
  } catch (e) {
    const text = failedRead(e);
    entry.note = entry.items.length ? '' : text;
    entry.at = Date.now() - 590000; // again in 10 s
  } finally { entry.busy = false; publish(); }
}

const likedStation = () => {
  const e = hub.tracks.get('liked');
  return { id: 'liked', liked: true, name: 'Liked Songs', artist: '', count: e && !e.more && e.items.length ? e.items.length : null };
};
const stations = (mode) => mode === 'demand' ? [likedStation()] : (hub.lib || []);
const findStation = (id) => id === 'liked' ? likedStation() : (hub.lib || []).find((p) => p.id === id) || null;
const stationCover = (s) => !s ? '' : s.liked ? LIKED_COVER : coverSrc(s.imageLarge || s.image);
const tunedId = () => { if (hub.tuned === undefined) hub.tuned = store.get('spotify-radio-tuned', null); return hub.tuned; };

// ---------------------------------------------------------------- what is playing right now
// The computer's own player (when it is Spotify) knows a change within a fraction of a second, Spotify's servers only after
// seconds; and a tap, Next or the end of a song is shown before either knows.
const AGE_MOST = 5000; // ms: a bogus age must not jump the position
const CLAIM_MS = 5000, OTHER_DEVICE_MS = 6000, MOVED_MS = 15_000;
const age = (x) => Math.max(0, Number(x?.ageMs) || 0);
const norm = (t) => String(t || '').normalize('NFKD').replace(/[\u0300-\u036f]/g, '').toLowerCase().replace(/[^\p{L}\p{N}]+/gu, ' ').trim();
const firstArtist = (a) => norm(String(a || '').split(/[,;&]| feat\.? | ft\.? /i)[0]);
const keyOf = (song) => norm(song.name) + '|' + firstArtist(song.artist);
// the same song as two sources tell it: the computer often names only the first artist
function same(a, b) {
  if (a.id && a.id === b.id) return true;
  if (norm(a.name) !== norm(b.name)) return false;
  const x = firstArtist(a.artist), y = firstArtist(b.artist);
  return !x || !y || x === y || norm(a.artist).includes(y) || norm(b.artist).includes(x);
}
const position = (x) => (x?.pos == null ? null : Math.min(x.dur || Infinity, x.pos + (x.playing ? Math.max(0, performance.now() - x.at) : 0)));

// The Mac's player, from GET /media. An older reading than the one held is left out.
// Returns whether what is shown changes.
function absorbMedia(m) {
  const now = performance.now(), sampled = now - age(m), prev = hub.media;
  if (!m || m.app !== 'Spotify' || !m.title) { hub.media = null; return !!prev; }
  if (prev && sampled < prev.sampled - 50) return false;
  const next = { name: m.title, artist: m.artist || '', playing: !!m.playing, pos: Number(m.posMs) || 0, dur: Number(m.durMs) || 0,
    at: now - Math.min(age(m), AGE_MOST), sampled };
  next.key = keyOf(next);
  const turned = !prev || prev.key !== next.key || prev.playing !== next.playing;
  next.changedAt = turned ? now : prev.changedAt;
  // since when it plays or is paused, for resolve. Paused when first heard of: for how long is not known, so it does
  // not outweigh Spotify saying that music plays
  next.since = !prev && !next.playing ? -Infinity : turned ? now : prev.since;
  hub.media = next;
  if (turned && prev) { readState(true); for (const ms of [1500, 4500]) later(() => readState(true), ms); }
  // once it has been paused long enough to tell, ask again: the music may be somewhere else (see resolve)
  if (turned && !next.playing) later(() => { if (hub.media && !hub.media.playing) readState(true); }, OTHER_DEVICE_MS + 100);
  return turned || prev.dur !== next.dur || Math.abs(position(next) - position(prev)) > 1500; // a seek
}

// the song among those already known, for its id and cover
function findSong(song) {
  const st = hub.st;
  const lists = [hub.claim ? [hub.claim.item] : [], st?.queue || [], st?.current ? [st.current] : [], ...[...hub.tracks.values()].map((e) => e.items), hub.history];
  for (const list of lists) {
    const found = list.find((x) => same(x, song));
    if (found) return found;
  }
  return null;
}
function upNext(item) {
  const queue = hub.st?.queue || [];
  const at = item ? queue.findIndex((x) => same(x, item)) : -1; // Spotify's queue may still begin with the song that is on
  return queue[at + 1] || null;
}

// Shows `item` before the data does. It holds while each source still says what it said then; the first one that has the
// song, or has another one, takes over, and so does time.
function claim(item) {
  const stale = new Set(hub.claim?.stale);
  for (const song of [hub.shown, hub.st?.current, hub.media, hub.claim?.item]) if (song) stale.add(keyOf(song));
  stale.delete(keyOf(item));
  const now = performance.now();
  hub.claim = { item, stale, until: now + CLAIM_MS, pos: 0, at: now, playing: true, dur: item.duration || 0 };
}

function resolve() {
  const st = hub.st?.connected === false ? null : hub.st, m = hub.media, now = performance.now();
  let real = null;
  // The Mac's report counts only while the music is on the Mac. It plays: it is. It is paused while Spotify plays: the
  // music is elsewhere, known at once after a move made here, else once the pause has lasted and an answer from after
  // that still says playing (a pause tapped here reaches Spotify's answers late). It stays so until the Mac plays.
  if (m?.playing) hub.away = false;
  else if (m && st?.playing && st.current && (now - hub.movedAt < MOVED_MS
    || (now - m.since > OTHER_DEVICE_MS && hub.stRead - age(st) > m.since + OTHER_DEVICE_MS))) hub.away = true;
  if (m && !(hub.away && st?.current)) {
    const item = findSong(m) || { id: '', name: m.name, artist: m.artist, image: null, duration: m.dur };
    real = { item, playing: m.playing, pos: m.pos, at: m.at, dur: m.dur || item.duration || 0 };
  } else if (st?.current) {
    real = { item: st.current, playing: st.playing === true, pos: Number.isFinite(st.progress) ? st.progress : null,
      at: hub.stRead - Math.min(age(st), AGE_MOST), dur: st.current.duration || 0 };
  }
  const c = hub.claim;
  if (c) {
    const key = real && keyOf(real.item);
    if (now > c.until || (real && (key === keyOf(c.item) || !c.stale.has(key)))) hub.claim = null;
    else real = { item: c.item, playing: c.playing, pos: c.pos, at: c.at, dur: c.dur };
  }
  const hold = hub.playHold;
  if (real && hold && Date.now() < hold.until && hold.value !== real.playing) real = { ...real, playing: hold.value, pos: hold.pos ?? real.pos, at: hold.at };
  return real;
}

// The song that is on, and the change to the next one the moment it ends.
function playingNow() {
  let real = resolve();
  clearTimeout(hub.endTimer);
  if (real?.playing && real.dur > 0 && real.pos != null && hub.st?.repeat !== 'track') {
    const left = real.dur - position(real), key = keyOf(real.item);
    if (left > 0) {
      if (left > 2000 && hub.ended === key) hub.ended = '';
      hub.endTimer = setTimeout(publish, Math.min(left + 30, 3_600_000));
    } else if (hub.ended !== key) { // once: a wrong guess is not made again while the data insists
      hub.ended = key;
      const next = upNext(real.item);
      if (next) { claim(next); real = resolve(); }
      later(refreshSoon, 0);
    }
  }
  const item = real?.item;
  if (item) {
    const last = hub.history[hub.history.length - 1];
    if (hub.shown && keyOf(item) !== keyOf(hub.shown)) {
      if (last && keyOf(last) === keyOf(item)) hub.history.pop(); // gone back
      else hub.history.push(hub.shown);
      if (hub.history.length > 20) hub.history.shift();
    }
    hub.shown = item;
  }
  return real;
}

/** The station playing now: a listed playlist, 'liked', 'queue' (something else), or null when there is nothing. */
function playingId() {
  const st = hub.st;
  if (!st || st.connected === false) return null;
  const cur = playingNow()?.item;
  const x = hub.expect;
  if (x) {
    if (st.context === x.id || Date.now() > x.until) hub.expect = null;
    else return x.id;
  }
  // while the device list waits for a device to start a station on, that station stays on show
  if (hub.pending?.station) return hub.pending.station;
  if (st.context) {
    if (/:collection(:|$)/.test(st.context)) return 'liked';
    if ((hub.lib || []).some((p) => p.id === st.context)) return st.context;
    return cur ? 'queue' : null;
  }
  const t = tunedId(), e = t && hub.tracks.get(t);
  if (t && (!cur || !e || !e.items.length || e.items.some((i) => same(i, cur)))) return t;
  return cur ? 'queue' : null;
}
const isPlaying = () => playingNow()?.playing === true;

// ---------------------------------------------------------------- controls
async function command(action, args) {
  const result = await api('/controls/spotify/action/' + action + (args ? '?' + new URLSearchParams(args) : ''), 'POST', 20000);
  if (result.ok) return;
  if (result.code === 'none' || result.code === 'expired') signedOut(result.code);
  if (result.code === 'offline') hub.offline = true;
  throw Object.assign(new Error(result.error || 'Spotify refused this control'), { code: result.code });
}
// Everything is shown in capitals, and CSS capitals follow the element's language: under a Turkish locale "Tune in" would
// become "TUNE İN". The screen is marked English; a text with letters only Turkish
// has is marked Turkish, so "Işık" and "şişli" keep the right capitals too.
const put = (el, text) => { el.textContent = text; el.lang = /[ğĞşŞıİ]/.test(text) ? 'tr' : 'en'; return el; };
const failed = (e) => toast(e?.message || NO_ANSWER);

function togglePlay(fromTune = false) {
  const real = playingNow(), playing = !real?.playing;
  hub.playHold = { value: playing, pos: position(real), at: performance.now(), until: Date.now() + 3000 };
  publish();
  command(playing ? 'play' : 'pause').catch((e) => {
    hub.playHold = null;
    if (!(playing && e.code === 'no-device' && hub.views.wantDevice({ action: 'play', fromTune }))) failed(e);
    publish();
  }).finally(refreshSoon);
}

// Previous (-1) or Next (1). Next is the head of the queue; the previous song is shown only if it was seen here.
function skip(step) {
  const real = playingNow();
  const target = step > 0 ? upNext(real?.item) : hub.history[hub.history.length - 1];
  if (target) { hub.playHold = null; claim(target); publish(); }
  command(step > 0 ? 'next' : 'prev').catch((e) => { hub.claim = null; failed(e); publish(); }).finally(refreshSoon);
}

const expectStation = (id) => { hub.tuned = id; store.set('spotify-radio-tuned', id); hub.expect = { id, until: Date.now() + 6000 }; };

// Starts a station. Resolves false when Spotify refused it.
async function tune(id) {
  hub.tuned = id;
  store.set('spotify-radio-tuned', id);
  // Already on: go on with it. Not when Spotify has no song at all (no active device): then the Mac's paused song is
  // all there is, and the station itself has to be asked for, so that it can start on the device picked.
  if ((hub.st?.current !== null || isPlaying()) && playingId() === id && playingNow()) { if (!isPlaying()) togglePlay(true); return true; }
  hub.expect = { id, until: Date.now() + 6000 };
  hub.playHold = null;
  let action = 'play-playlist', args = { id };
  try {
    if (id === 'liked') {
      await readTracks('liked');
      const first = hub.tracks.get('liked')?.items[0];
      if (!first) throw new Error(hub.tracks.get('liked')?.note || 'Nothing to play');
      action = 'play-track'; args = { id: first.id };
    }
    await command(action, args);
    return true;
  } catch (e) {
    hub.expect = null;
    if (e.code === 'no-device' && hub.views.wantDevice({ action, args, station: id, fromTune: true })) return true;
    failed(e);
    return false;
  } finally { refreshSoon(); }
}

// what waited for a device, started on it
async function resume(pending, device) {
  if (pending.action === 'play') { await command('device', { id: device, play: 'true' }); return; }
  if (pending.station) expectStation(pending.station);
  if (pending.item) claim(pending.item);
  hub.playHold = null;
  publish();
  try { await command(pending.action, { ...pending.args, device }); }
  catch (e) { hub.expect = null; hub.claim = null; publish(); throw e; }
}

// Moves the music to a device, or starts there what was waiting for one. True when the list is done with.
async function choose(d) {
  const pending = hub.pending, movedBefore = hub.movedAt, wasPlaying = isPlaying();
  hub.movedAt = performance.now();
  try {
    if (pending) await resume(pending, d.id);
    else await command('device', { id: d.id, play: String(wasPlaying) });
  } catch (e) {
    hub.movedAt = movedBefore;
    failed(e);
    publish();
    throw e;
  }
  hub.movedAt = performance.now();
  refreshSoon();
  if (!pending) return false;
  if (hub.pending === pending) hub.pending = null;
  return true;
}

// ---------------------------------------------------------------- covers
// Each cover is blurred once into a small canvas, which the background then scales up: no live blur anywhere.
const covers = new Map(); // src -> Promise<{ blur }>
function boxBlur(px, size, radius) {
  const tmp = new Uint8ClampedArray(px.length);
  const pass = (from, to, step, line) => {
    for (let l = 0; l < size; l++) {
      for (let c = 0; c < 4; c++) {
        const start = l * line + c, at = (i) => from[start + Math.min(size - 1, Math.max(0, i)) * step];
        let sum = 0;
        for (let i = -radius; i <= radius; i++) sum += at(i);
        for (let i = 0; i < size; i++) {
          to[start + i * step] = sum / (radius * 2 + 1);
          sum += at(i + radius + 1) - at(i - radius);
        }
      }
    }
  };
  for (let n = 0; n < 3; n++) { pass(px, tmp, 4, size * 4); pass(tmp, px, size * 4, 4); }
}
function blurOnce(img) {
  const size = 128;
  const c = document.createElement('canvas');
  c.width = c.height = size;
  const g = c.getContext('2d');
  const side = Math.min(img.naturalWidth, img.naturalHeight) || size;
  g.drawImage(img, (img.naturalWidth - side) / 2, (img.naturalHeight - side) / 2, side, side, 0, 0, size, size);
  try {
    const data = g.getImageData(0, 0, size, size);
    boxBlur(data.data, size, 5);
    g.putImageData(data, 0, 0);
  } catch (_) { // a picture without CORS cannot be read back: a very small copy is soft enough
    c.width = c.height = 20;
    g.drawImage(img, 0, 0, 20, 20);
  }
  return c;
}
function newImage(src, cors = true) {
  const img = document.createElement('img');
  img.alt = '';
  img.draggable = false;
  img.referrerPolicy = 'no-referrer';
  if (cors && /^https:/.test(src)) img.crossOrigin = 'anonymous';
  img.src = src;
  return img;
}
function loadCover(src) {
  let p = covers.get(src);
  if (p) return p;
  p = new Promise((done, fail) => {
    const read = (cors) => {
      const img = newImage(src, cors);
      img.onload = () => done({ blur: blurOnce(img), cors });
      img.onerror = () => {
        if (cors && /^https:/.test(src)) { read(false); return; }
        covers.delete(src); fail(new Error('cover'));
      };
    };
    read(true);
  });
  covers.set(src, p);
  if (covers.size > 24) covers.delete(covers.keys().next().value);
  return p;
}
function copyCanvas(from) {
  const c = document.createElement('canvas');
  c.width = from.width; c.height = from.height;
  c.getContext('2d').drawImage(from, 0, 0);
  return c;
}
// an <img> that keeps its address: set only when it changes, hidden without one
function setImg(img, src) {
  if (img.dataset.src === src) return;
  img.dataset.src = src;
  img.hidden = !src;
  if (src) img.src = src; else img.removeAttribute('src');
}

// ---------------------------------------------------------------- pieces
let logoMissing = false, logoSeq = 0;
function monogram() {
  const id = 'sr-vi' + (++logoSeq);
  const box = h('span', 'sr-logo');
  box.innerHTML = `<svg viewBox="0 0 60 44" aria-hidden="true"><defs><linearGradient id="${id}" gradientUnits="userSpaceOnUse" x1="10" y1="0" x2="50" y2="46"><stop offset="0" stop-color="#ff4fa3"/><stop offset=".5" stop-color="#ff9a4a"/><stop offset="1" stop-color="#7b4dff"/></linearGradient></defs>`
    + `<path fill="url(#${id})" d="M5 2h13l5.500 26L35 2h12L29 42H16z"/><path fill="url(#${id})" d="M50 2h9l-8.500 40h-12z"/></svg>`;
  return box;
}
// The logo without the transparent border its file may have, so it fills its place whatever the file's margins are;
// null when there is none to cut or the picture cannot be read.
function trimmed(img) {
  try {
    const k = Math.min(1, 400 / img.naturalWidth), w = Math.round(img.naturalWidth * k), hh = Math.round(img.naturalHeight * k);
    const c = document.createElement('canvas'); c.width = w; c.height = hh;
    const g = c.getContext('2d'); g.drawImage(img, 0, 0, w, hh);
    const d = g.getImageData(0, 0, w, hh).data;
    let x0 = w, x1 = -1, y0 = hh, y1 = -1;
    for (let y = 0; y < hh; y++) for (let x = 0; x < w; x++) if (d[(y * w + x) * 4 + 3] > 40) {
      if (x < x0) x0 = x; if (x > x1) x1 = x; if (y < y0) y0 = y; if (y > y1) y1 = y;
    }
    if (x1 < 0 || (x1 - x0 + 1 === w && y1 - y0 + 1 === hh)) return null;
    c.width = x1 - x0 + 1; c.height = y1 - y0 + 1;
    c.getContext('2d').drawImage(img, x0 / k, y0 / k, c.width / k, c.height / k, 0, 0, c.width, c.height);
    return c.toDataURL();
  } catch (_) { return null; }
}
// the user's own logo file when there is one (kept out of git), else a plain "VI"
function logo() {
  if (logoMissing) return monogram();
  const img = h('img', 'sr-logo');
  img.alt = '';
  img.onerror = () => { logoMissing = true; img.replaceWith(monogram()); };
  img.onload = () => { img.onload = null; const src = trimmed(img); if (src) img.src = src; };
  img.src = 'radio/logo.png';
  return img;
}

function button(cls, label, ...kids) {
  const b = h('button', cls, ...kids);
  b.type = 'button';
  if (label) b.setAttribute('aria-label', label);
  return b;
}
function iconSpan(name, cls = 'sr-ico') {
  const s = h('span', cls);
  s.innerHTML = ICONS[name];
  s.dataset.icon = name;
  return s;
}
const setIcon = (span, name) => { if (span.dataset.icon !== name) { span.innerHTML = ICONS[name]; span.dataset.icon = name; } };

// Spotify gives apps no wave data, so a song's shape is made up from its id: a quiet start and end, parts of different
// loudness like verses and choruses, a beat and a dip or two. n values from 0 to 1; real data can take its place here.
function waveform(id, n) {
  let seed = 2166136261;
  for (let i = 0; i < id.length; i++) seed = Math.imul(seed ^ id.charCodeAt(i), 16777619);
  const random = () => {
    seed = (seed + 0x6d2b79f5) | 0;
    let t = Math.imul(seed ^ (seed >>> 15), 1 | seed);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
  // the parts in order, each [length, loudness]
  const parts = [[0.6, 0.3], [1.4, 0.55], [1.2, 0.86], [1.4, 0.58], [1.2, 0.9], [0.8, 0.36], [1.4, 0.94], [0.5, 0.34]]
    .map(([length, level]) => [length * (0.75 + 0.5 * random()), level * (0.9 + 0.2 * random())]);
  const whole = parts.reduce((sum, p) => sum + p[0], 0);
  const beats = 48 + Math.floor(random() * 32);
  const dips = [0.2 + 0.25 * random(), 0.55 + 0.3 * random()];
  const fine = Array.from({ length: 640 }, random);
  const at = (t) => {
    let from = 0, level = parts[0][1];
    for (const [length, l] of parts) { level = l; if (t * whole < from + length) break; from += length; }
    const fade = Math.min(1, 0.35 + t * 14, 0.2 + (1 - t) * 11);
    const beat = 0.78 + 0.22 * Math.abs(Math.sin(Math.PI * t * beats));
    const dip = dips.some((d) => Math.abs(t - d) < 0.012) ? 0.4 : 1;
    return level * fade * beat * dip * (0.68 + 0.5 * fine[Math.min(639, Math.floor(t * 640))]);
  };
  return Array.from({ length: n }, (_, i) => Math.max(0.05, Math.min(1, (at((i + 0.3) / n) + at((i + 0.7) / n)) / 2)));
}

// The song's wave, still, with the part played in pink: drawn once for a song and size, then only its clip moves.
function waveBlock() {
  const elapsed = h('span', 'sr-wave-time sr-elapsed'), total = h('span', 'sr-wave-time sr-total');
  const base = h('canvas'), played = h('canvas', 'sr-wave-played');
  const area = h('div', 'sr-wave-area', base, played);
  const el = h('div', 'sr-wave', elapsed, area, total);
  el.setAttribute('aria-hidden', 'true');
  let id = '', drawn = '', r = 1, used = 0, share = 0, drawing = 0;
  const paint = () => {
    const clip = `inset(0 ${(area.clientWidth - used * share).toFixed(1)}px 0 0)`;
    if (played.style.clipPath !== clip) played.style.clipPath = clip;
  };
  function draw() {
    const width = area.clientWidth, height = area.clientHeight, dpr = window.devicePixelRatio || 1;
    if (!width || !height) return;
    const sig = [id, width, height, dpr, r].join('|');
    if (sig === drawn) { paint(); return; }
    drawn = sig;
    const bar = Math.max(2, Math.round(2 * r)), gap = Math.max(1, Math.round(r));
    const n = Math.floor((width + gap) / (bar + gap));
    const values = id ? waveform(id, n) : [];
    used = n * (bar + gap) - gap;
    const middle = Math.round(height * 0.72);
    for (const [canvas, up, down] of [[base, 'rgba(255,255,255,.4)', 'rgba(255,255,255,.22)'], [played, '#f0a3c8', 'rgba(240,163,200,.55)']]) {
      canvas.width = Math.round(width * dpr); canvas.height = Math.round(height * dpr);
      const g = canvas.getContext('2d');
      g.scale(dpr, dpr);
      values.forEach((v, i) => {
        const x = i * (bar + gap), tall = Math.max(2, Math.round(v * middle));
        g.fillStyle = up; g.fillRect(x, middle - tall, bar, tall);
        g.fillStyle = down; g.fillRect(x, middle + 1, bar, Math.max(1, Math.round(tall * 0.35)));
      });
    }
    el.dataset.bars = String(values.length);
    paint();
  }
  // drawn on the next frame: an observer must not change what it measures
  const sizes = new ResizeObserver(() => { if (!drawing) drawing = requestAnimationFrame(() => { drawing = 0; draw(); }); });
  sizes.observe(area);
  return {
    el,
    update(song, pos, dur, scale) {
      const next = song || '';
      const redraw = next !== id || scale !== r;
      id = next; r = scale;
      share = pos != null && dur > 0 ? Math.max(0, Math.min(1, pos / dur)) : 0;
      elapsed.textContent = pos != null && next ? clock(Math.floor(pos / 1000)) : '';
      total.textContent = next ? fmt(dur) : '';
      if (redraw) draw(); else paint();
    },
    destroy() { sizes.disconnect(); cancelAnimationFrame(drawing); },
  };
}

// The volume slider: the active device's Spotify volume; off when Spotify says it cannot be set.
function volumeSlider() {
  const vol = h('input', 'sr-vol');
  vol.type = 'range'; vol.min = '0'; vol.max = '100'; vol.value = '0';
  vol.setAttribute('aria-label', 'Volume');
  let dragging = false, release = 0, timer = 0, pending = null, sent = 0;
  const paint = () => vol.style.setProperty('--p', vol.value + '%');
  const send = () => {
    clearTimeout(timer); timer = 0;
    if (pending == null) return;
    const level = pending;
    pending = null; sent = Date.now();
    command('volume', { id: String(level) }).catch((e) => { hub.volume = null; failed(e); publish(); });
  };
  vol.addEventListener('input', () => {
    dragging = true; clearTimeout(release); paint();
    pending = Number(vol.value);
    hub.volume = { value: pending, until: Date.now() + 5000 };
    // held back to a few a second; the last value is always sent
    if (!timer) timer = setTimeout(send, Math.max(0, 250 - (Date.now() - sent)));
    release = setTimeout(() => { dragging = false; }, 1500);
  });
  vol.addEventListener('change', send);
  const el = h('div', 'sr-volbox', iconSpan('speaker'), vol);
  return {
    el,
    update(connected) {
      let level = hub.st?.volume;
      const known = Number.isFinite(level), held = hub.volume;
      if (known && held) { if (Date.now() < held.until && held.value !== level) level = held.value; else hub.volume = null; }
      vol.disabled = !known || !connected;
      el.classList.toggle('sr-vol-none', !known);
      if (!dragging) { vol.value = String(known ? level : 0); paint(); }
    },
  };
}

// The now-playing block: cover, ON AIR, the song, previous / play / next, volume, the wave and the device.
function nowBlock(onDevices) {
  const cover = h('img', 'sr-now-cover'); cover.alt = ''; cover.hidden = true; cover.referrerPolicy = 'no-referrer';
  const onair = h('div', 'sr-onair', 'On air');
  const name = h('div', 'sr-now-name'), song = h('div', 'sr-now-song');
  const playIcon = iconSpan('play');
  const play = button('sr-play', 'Play or pause', h('span', 'sr-play-face', playIcon));
  play.onclick = () => togglePlay();
  const skipButton = (step, icon, label) => {
    const b = button('sr-skip', label, h('span', 'sr-skip-face', iconSpan(icon)));
    b.onclick = () => skip(step);
    return b;
  };
  const prev = skipButton(-1, 'prev', 'Previous song'), next = skipButton(1, 'next', 'Next song');
  const volume = volumeSlider();
  const wave = waveBlock();
  const deviceGlyph = h('span', 'sr-ico'), deviceName = h('span', 'sr-devname');
  const device = button('sr-devbtn', 'Choose a device', h('span', 'sr-devface', deviceGlyph, deviceName, h('span', 'sr-caret')));
  device.setAttribute('aria-haspopup', 'dialog');
  device.setAttribute('aria-expanded', 'false');
  device.onclick = () => onDevices(device);
  const el = h('div', 'sr-now', cover, h('div', 'sr-now-text', onair, name, song, h('div', 'sr-controls', prev, play, next, volume.el, wave.el, device)));
  let type = null;
  return {
    el,
    device,
    update(m, scale) {
      setImg(cover, m.cover);
      put(name, m.name || '');
      put(song, m.song || '');
      onair.textContent = m.current ? 'On air' : 'Off air';
      setIcon(playIcon, m.playing ? 'pause' : 'play');
      play.disabled = !m.connected;
      prev.disabled = !m.connected || m.disallows.includes('skipping_prev');
      next.disabled = !m.connected || m.disallows.includes('skipping_next');
      volume.update(m.connected);
      wave.update(m.id, m.pos, m.dur, scale);
      device.disabled = !m.connected;
      put(deviceName, m.device?.name || 'Devices');
      device.setAttribute('aria-label', m.device?.name ? `Playing on ${m.device.name}. Choose a device` : 'Choose a device');
      const kind = m.device?.type || 'other';
      if (kind !== type) { type = kind; deviceGlyph.innerHTML = deviceIcon(kind); }
    },
  };
}

// ---------------------------------------------------------------- the carousel
const STEP = 105, STEP_FAR = 96; // reference units: centre to neighbour, neighbour to the next
function carousel(onCentre) {
  const track = h('div', 'sr-track');
  const frame = h('div', 'sr-frame');
  const el = h('div', 'sr-carousel', track, frame);
  el.setAttribute('role', 'group');
  el.setAttribute('aria-label', 'Playlists');
  let list = [], items = [], sig = '', pos = 0, vel = 0, target = 0, raf = 0, last = 0, centre = -1, unit = 1, drag = null, dragged = false, wheelAt = 0;
  const still = () => scrollBehavior() === 'auto';
  const clamp = (i) => Math.max(0, Math.min(list.length - 1, i));
  function paint() {
    for (let i = 0; i < items.length; i++) {
      const { b, img, src } = items[i];
      const d = i - pos, a = Math.abs(d);
      const off = a > 3.2;
      b.hidden = off;
      if (off) continue;
      if (a < 3.2) setImg(img, src);
      const x = Math.sign(d) * (a <= 1 ? a * STEP : STEP + (a - 1) * STEP_FAR);
      const scale = a < 1 ? 1 - a * (1 - 82 / 92) : 82 / 92;
      const alpha = a <= 1 ? 1 - 0.15 * a : a <= 2 ? 0.85 - 0.4 * (a - 1) : Math.max(0, 0.45 - 0.45 * (a - 2));
      b.style.transform = `translate3d(${(x * unit).toFixed(2)}px, 0, 0) scale(${scale.toFixed(4)})`;
      b.style.opacity = alpha.toFixed(3);
      b.tabIndex = a <= 2.5 ? 0 : -1;
    }
    const c = clamp(Math.round(pos));
    if (c !== centre) { centre = c; onCentre(); }
  }
  function stop() { cancelAnimationFrame(raf); raf = 0; }
  function frameStep(now) {
    const dt = Math.min(0.032, (now - last) / 1000 || 0.016);
    last = now;
    vel += (170 * (target - pos) - 22 * vel) * dt;
    pos += vel * dt;
    if (Math.abs(target - pos) < 0.002 && Math.abs(vel) < 0.02) { pos = target; vel = 0; paint(); raf = 0; return; }
    paint();
    raf = requestAnimationFrame(frameStep);
  }
  function go(i, instant = false) {
    target = clamp(i);
    if (instant || still() || document.hidden) { stop(); pos = target; vel = 0; paint(); return; }
    if (!raf) { last = performance.now(); raf = requestAnimationFrame(frameStep); }
  }
  el.addEventListener('pointerdown', (e) => {
    if (e.button !== 0 || !list.length) return;
    stop();
    dragged = false;
    drag = { id: e.pointerId, x: e.clientX, from: pos, samples: [[performance.now(), e.clientX]] };
  });
  el.addEventListener('pointermove', (e) => {
    if (!drag || e.pointerId !== drag.id) return;
    const dx = e.clientX - drag.x;
    if (!dragged) {
      if (Math.abs(dx) < 7) return;
      dragged = true;
      try { el.setPointerCapture(e.pointerId); } catch (_) {}
    }
    let p = drag.from - dx / (STEP * unit);
    if (p < 0) p /= 3; else if (p > list.length - 1) p = list.length - 1 + (p - list.length + 1) / 3;
    pos = p;
    drag.samples.push([performance.now(), e.clientX]);
    if (drag.samples.length > 6) drag.samples.shift();
    paint();
  });
  const release = (e) => {
    if (!drag || e.pointerId !== drag.id) return;
    const s = drag.samples, now = performance.now();
    drag = null;
    if (!dragged) { go(target); return; }
    setTimeout(() => { dragged = false; }, 0); // only the click that ends this drag is ignored
    const first = s.find((x) => now - x[0] < 120);
    const v = first && now > first[0] ? -(e.clientX - first[1]) / (now - first[0]) * 1000 / (STEP * unit) : 0;
    vel = Math.max(-12, Math.min(12, v));
    go(Math.round(pos + vel * 0.18));
  };
  el.addEventListener('pointerup', release);
  el.addEventListener('pointercancel', release);
  // a mouse wheel or a trackpad over the covers moves them, not the page
  el.addEventListener('wheel', (e) => {
    e.stopPropagation();
    const d = Math.abs(e.deltaX) > Math.abs(e.deltaY) ? e.deltaX : e.deltaY;
    if (Math.abs(d) < 4 || Date.now() - wheelAt < 220) return;
    wheelAt = Date.now();
    go(target + (d > 0 ? 1 : -1));
  }, { passive: true });
  return {
    el,
    go,
    step: (n) => go(target + n),
    centred: () => list[clamp(Math.round(pos))] || null,
    position: () => ({ pos, n: list.length }),
    setUnit(u) { if (u !== unit) { unit = u; paint(); } },
    set(next) {
      const s = next.map((p) => p.id + '|' + stationCover(p)).join();
      if (s === sig) { list = next; return false; }
      const keep = this.centred()?.id;
      sig = s; list = next; centre = -1;
      items = next.map((p, i) => {
        const img = h('img'); img.alt = ''; img.draggable = false; img.referrerPolicy = 'no-referrer'; img.hidden = true;
        const b = button('sr-cover', p.name, img);
        b.onclick = () => { if (dragged) { dragged = false; return; } go(i); };
        return { b, img, src: stationCover(p) };
      });
      track.replaceChildren(...items.map((x) => x.b));
      pos = target = clamp(Math.max(0, next.findIndex((p) => p.id === keep)));
      vel = 0;
      paint();
      return true;
    },
    destroy: stop,
  };
}

// ---------------------------------------------------------------- the date and time (top right of the full page)
const DAYS = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];
const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
function dateTime() {
  const date = h('span', 'sr-date'), time = h('span', 'sr-time');
  return {
    el: h('div', 'sr-when', date, time),
    update() {
      const d = new Date();
      const day = `${DAYS[d.getDay()]} ${d.getDate()} ${MONTHS[d.getMonth()]}`, clock = fmtClock(d.getHours(), d.getMinutes());
      if (date.textContent !== day) date.textContent = day;
      if (time.textContent !== clock) time.textContent = clock;
    },
  };
}

// ---------------------------------------------------------------- the Vehicle screen: computer and Claude usage
const NET_FLOOR = 1.25e6; // bytes a second (10 Mbit/s): the network bar's full width is never less than this
const CHECKED_OLD_MS = 600_000; // a quota reading older than this says when it was made
const dash = '—';
const percent = (v) => (Number.isFinite(v) ? Math.round(v) + '%' : dash);
const heat = (pct, severity) => (pct >= 95 || severity === 'critical' ? 'sr-hot' : pct >= 80 || severity === 'warning' ? 'sr-warm' : '');

// One stat as on GTA's vehicle screen: label and value, a bar of five segments, a dim detail line.
function statBar() {
  const label = h('span', 'sr-stat-label'), value = h('span', 'sr-stat-value'), detail = h('div', 'sr-stat-detail');
  const fills = Array.from({ length: 5 }, () => h('i'));
  const bar = h('div', 'sr-stat-bar', ...fills.map((fill) => h('span', null, fill)));
  bar.setAttribute('aria-hidden', 'true'); // the value says it
  const el = h('div', 'sr-stat', h('div', 'sr-stat-row', label, value), bar, detail);
  return {
    el,
    update(row) {
      put(label, row.label);
      put(value, row.value);
      put(detail, row.detail || '');
      el.classList.toggle('sr-warm', row.level === 'sr-warm');
      el.classList.toggle('sr-hot', row.level === 'sr-hot');
      const pct = Number.isFinite(row.pct) ? Math.max(0, Math.min(100, row.pct)) : 0;
      fills.forEach((fill, i) => { fill.style.transform = `scaleX(${Math.max(0, Math.min(1, pct / 20 - i)).toFixed(3)})`; });
    },
  };
}

// English whatever the iPad's language is.
function duration(ms) {
  const m = Math.max(0, Math.floor(ms / 60_000));
  if (m < 60) return `${m}m`;
  const hr = Math.floor(m / 60);
  return hr < 24 ? `${hr}h ${m % 60}m` : `${Math.floor(hr / 24)}d`;
}
function netRate(bytesPerSecond) {
  const rate = bytesPerSecond;
  const [value, prefix] = rate >= 1e9 ? [(rate / 1e9).toFixed(1), 'G'] : rate >= 1e6 ? [(rate / 1e6).toFixed(rate >= 1e8 ? 0 : 1), 'M']
    : rate >= 1e3 ? [(rate / 1e3).toFixed(0), 'K'] : [String(Math.round(rate)), ''];
  return `${value} ${prefix}B/s`;
}
const sensors = (temp, watts) => [temp != null ? degText(temp) : null, watts != null ? `${Math.round(watts)} W` : null].filter(Boolean);
// temperature and power when known; a GPU without sensors (Apple's) says its memory, else its name
function gpuDetail(g) {
  if (!g) return 'No GPU data';
  const parts = sensors(g.temp, g.power);
  if (g.power == null && g.powerPct != null) parts.push(`${Math.round(g.powerPct)}% power`);
  if (parts.length) return parts.join(' · ');
  const mem = gpuMem(g);
  return mem ? `${r1(mem.used)} / ${Math.round(mem.total)} GB memory` : shortGpu(g.name);
}

function macRows() {
  const s = D.state, pc = s?.pc;
  const gpu = gpuOf(s), ram = s ? ramPct(s) : null;
  const down = pc?.netDownBps, up = pc?.netUpBps, ping = s?.ping?.ms;
  return [
    { label: 'CPU', value: percent(pc?.cpu), pct: pc?.cpu, detail: sensors(pc?.cpuTemp, pc?.cpuPower).join(' · '), level: heat(pc?.cpu) },
    { label: 'GPU', value: percent(gpu?.util), pct: gpu?.util, detail: gpuDetail(gpu), level: heat(gpu?.util) },
    { label: 'RAM', value: Number.isFinite(pc?.ramUsedGb) ? `${r1(pc.ramUsedGb)} GB` : dash, pct: ram,
      detail: pc?.ramTotalGb > 0 ? `Of ${Math.round(pc.ramTotalGb)} GB` : '', level: heat(ram) },
    { label: 'Network', value: down != null ? netRate(down) : dash, pct: down != null ? (down / Math.max(netMax(), NET_FLOOR)) * 100 : null,
      detail: [up != null ? `Up ${netRate(up)}` : '', ping != null ? `${Math.round(ping)} ms` : ''].filter(Boolean).join(' · ') },
  ];
}

function resetText(l) {
  if (!l.resetsAt) return l.resetDescription || '';
  const left = l.resetsAt - Date.now();
  return left >= 60_000 ? `Resets in ${duration(left)}` : 'Resets now';
}

// Every usage window of every Claude account, with a dim line for an account that has an error, no data or an old reading.
function claudeRows() {
  const cards = quotaProviders().filter((p) => quotaWanted(['claude'], p.id));
  if (!cards.length) return [{ key: 'none', note: D.quotas ? 'Sign in to Claude Code on the Mac' : 'Checking Claude usage' }];
  return cards.flatMap((p) => {
    const account = cards.length > 1 ? String(p.id).split('@')[1] || 'Main' : '';
    const note = (kind, text) => ({ key: `${p.id}|${kind}`, note: account ? `${account}: ${text}` : text });
    const rows = (Array.isArray(p.limits) ? p.limits : []).map((l, i) => {
      const pct = Number.isFinite(l.percent) ? l.percent : null;
      return { key: `${p.id}|${i}`, label: l.label, value: percent(pct), pct, level: heat(pct, l.severity),
        detail: [resetText(l), account].filter(Boolean).join(' · ') };
    });
    if (p.error) rows.push(note('error', p.error));
    else if (!rows.length) rows.push(note('empty', 'No data'));
    const age = p.updatedAt ? Date.now() - p.updatedAt : 0;
    if (rows.length && age > CHECKED_OLD_MS) rows.push(note('age', `Checked ${duration(age)} ago`));
    return rows;
  });
}

// in place of the stats when the Mac does not answer
const MAC_LINE = { none: 'Pair the Mac', offline: 'Mac not reachable', refused: 'Pair the Mac again' };

function vehicleView(onPair) {
  // a column of stats under its heading; its elements are built anew only when the set of rows changes, so bars can move
  const column = (cls) => {
    const title = h('h3', 'sr-col-title'), body = h('div');
    let sig = null, items = [];
    return {
      el: h('div', 'sr-col ' + cls, title, body),
      update(name, rows) {
        put(title, name);
        const next = rows.map((r) => r.key || r.label).join('\n');
        if (next !== sig) {
          sig = next;
          items = rows.map((r) => (r.note ? { el: h('div', 'sr-col-note') } : statBar()));
          body.replaceChildren(...items.map((x) => x.el));
        }
        rows.forEach((r, i) => { if (r.note) put(items[i].el, r.note); else items[i].update(r); });
      },
    };
  };
  const mac = column('sr-mac'), claude = column('sr-claude');
  const cols = h('div', 'sr-cols', mac.el, claude.el);
  const text = h('div', 'sr-maclinetext');
  const pairText = h('span', null);
  const pair = button('sr-action-wide sr-pair', '', h('span', 'sr-action-face', pairText));
  pair.onclick = () => onPair(pair);
  const line = h('div', 'sr-macline', text, pair);
  line.setAttribute('role', 'status');
  return {
    el: h('div', 'sr-vehicle', cols, line),
    update() {
      const state = D.mac.state, down = Object.hasOwn(MAC_LINE, state || '');
      cols.hidden = down;
      line.hidden = !down;
      if (down) {
        text.hidden = state !== 'offline';
        pair.hidden = state === 'offline';
        put(state === 'offline' ? text : pairText, MAC_LINE[state]);
        return;
      }
      mac.update(D.state?.host || D.mac.name || 'This Mac', macRows());
      claude.update('Claude', claudeRows());
    },
  };
}

// ---------------------------------------------------------------- the screen
/** Builds the screen in `box`. pair() opens the Mac's QR scanner. */
export function createRadio(box, { pair }) {
  box.classList.add('sr', 'sr-full');
  box.lang = 'en';
  let view = 'picker', mode = 'radio', decided = false, wantCentre = null, connecting = false;
  let bgSrc = '', unit = 1, onScreen = true, listSig = '', scrolledTo = '', touchedAt = 0;

  // ---- background
  const bg = h('div', 'sr-bg');
  const shade = h('div', 'sr-shade sr-shade-picker'), shade2 = h('div', 'sr-shade sr-shade-tuned');

  // ---- header
  const brand = () => h('div', 'sr-brand', logo(), h('div', 'sr-title', 'Radio'));
  const head = h('div', 'sr-head', brand(), h('div', 'sr-tag', 'The sound of Leonida'));
  const place = h('div', 'sr-place', 'Vice City, Leonida');
  const mark = h('div', 'sr-mark', 'GTA VI radio');
  const when = dateTime();
  when.update();

  // ---- picker
  const modeButton = (name, label) => {
    const b = button('sr-mode', '', h('span', null, label));
    b.dataset.mode = name;
    b.onclick = () => { if (mode === name) return; mode = name; render(); };
    return [name, b];
  };
  const modeButtons = [modeButton('vehicle', 'Vehicle'), modeButton('radio', 'Radio'), modeButton('demand', 'On demand')];
  const car = carousel(() => { paintCentre(); if (view === 'picker') paintBackground(playingNow()); });
  const thumb = h('i');
  const slider = h('div', 'sr-slider', thumb);
  const key1 = button('sr-key', 'Previous playlist', h('span', null, 'L1'));
  const key2 = button('sr-key', 'Next playlist', h('span', null, 'R1'));
  key1.onclick = () => car.step(-1);
  key2.onclick = () => car.step(1);
  const nav = h('div', 'sr-nav', key1, slider, key2);
  const pName = h('div', 'sr-name'), pDesc = h('div', 'sr-desc'), pMeta = h('div', 'sr-meta');
  const info = h('div', 'sr-info', pName, pDesc, pMeta);
  const tuneButton = button('sr-action sr-tune', 'Tune in', h('span', 'sr-action-face', h('span', null, 'Tune in'), iconSpan('cross', 'sr-cross')));
  tuneButton.onclick = () => {
    const station = car.centred();
    if (!station) return;
    const tuned = tune(station.id); // first: it says at once which station is now expected
    setView('tuned');
    publish();
    tuned.then((ok) => { if (!ok) setView('picker'); });
  };
  const expired = h('div', 'sr-expired', 'Your Spotify sign-in has expired');
  const connectButton = button('sr-action-wide sr-connectbtn', 'Connect Spotify', h('span', 'sr-action-face', h('span', null, 'Connect Spotify')));
  connectButton.onclick = async () => {
    connecting = true;
    render();
    try {
      const result = await api('/session/connect', 'POST', 0);
      if (result.ok) signedIn();
      else if (!result.cancelled) toast(result.error || NO_ANSWER);
    } catch (e) { failed(e); }
    finally { connecting = false; render(); }
  };
  const connect = h('div', 'sr-connect', expired, connectButton);
  const radio = h('div', 'sr-radio', car.el, nav, info, connect, tuneButton);
  const vehicle = vehicleView(pair);
  const npCover = h('img', 'sr-np-cover'); npCover.alt = ''; npCover.hidden = true; npCover.referrerPolicy = 'no-referrer';
  const npName = h('span', 'sr-np-name');
  const nowPlaying = button('sr-np', 'Now playing', h('span', 'sr-action-face sr-np-face', npCover, h('span', 'sr-np-label', 'Now playing'), npName));
  nowPlaying.hidden = true;
  // opens what is playing: nothing is sent to Spotify, so the music goes on
  nowPlaying.onclick = () => {
    const id = playingId();
    mode = id === 'liked' ? 'demand' : 'radio';
    wantCentre = id;
    setView('tuned');
  };
  const picker = h('div', 'sr-picker', h('div', 'sr-modes', modeButtons.map((m) => m[1])), radio, vehicle.el, nowPlaying);

  // ---- tuned in
  const devices = deviceList({
    choose,
    onAuth: (code) => { signedOut(code); render(); },
    onClose: () => {
      const pending = hub.pending;
      hub.pending = null;
      if (pending?.fromTune) setView('picker');
    },
  });
  const now = nowBlock((b) => {
    if (devices.isOpen()) { devices.close(true); return; }
    hub.pending = null;
    devices.open(b);
  });
  const stationsLabel = () => h('span', 'sr-action-face', h('span', null, 'Radio stations'));
  const back = button('sr-action sr-stations', 'Radio stations', stationsLabel());
  back.onclick = () => openPicker();
  const panelStack = h('div', 'sr-panel-bg');
  const note = h('div', 'sr-note');
  const list = h('div', 'sr-list');
  const panel = h('div', 'sr-panel', panelStack, h('div', 'sr-panel-tint'), h('div', 'sr-panel-body', note, list));
  for (const type of ['pointerdown', 'wheel', 'touchstart']) list.addEventListener(type, () => { touchedAt = Date.now(); }, { passive: true });
  list.addEventListener('scroll', () => {
    const id = list.dataset.station, e = hub.tracks.get(id);
    if (e && e.more && !e.busy && list.scrollTop + list.clientHeight > list.scrollHeight - 200) readTracks(id, e.page + 1);
  }, { passive: true });
  const player = h('div', 'sr-player', panel, now.el, back);
  player.addEventListener('transitionend', (e) => { if (e.target === player) devices.place(); });

  const notice = h('div', 'sr-notice');
  const line = h('div', 'sr-line'); // no internet, or a limit that lasts
  line.setAttribute('role', 'status');

  box.append(bg, shade, shade2, head, when.el, place, picker, player, mark, notice, line, devices.el);

  function setView(next) {
    view = next;
    box.classList.toggle('sr-tuned', view === 'tuned');
    if (view !== 'tuned') { hub.pending = null; devices.close(false); }
    render();
  }
  function openPicker() {
    const id = playingId() || tunedId();
    mode = id === 'liked' ? 'demand' : 'radio';
    wantCentre = id;
    decided = true;
    setView('picker');
  }
  function signedIn() {
    hub.st = null; hub.stErr = ''; hub.lib = null; hub.libErr = ''; hub.libAt = 0; hub.tracks.clear();
    decided = false;
    readState(true);
    readLib();
  }

  // ---- background: a new slide fades in over the old one
  function paintBackground(real) {
    const cur = real?.item;
    const curSrc = coverSrc(cur?.imageLarge || cur?.image) || (cur && !cur.id ? hub.lastCover : '');
    let src;
    if (view === 'picker') src = (real?.playing && curSrc) || stationCover(car.centred()) || curSrc;
    else src = curSrc || stationCover(findStation(playingId() || tunedId()));
    if (!src || src === bgSrc) return;
    bgSrc = src;
    loadCover(src).then(({ blur, cors }) => {
      if (src !== bgSrc) return;
      const sharp = newImage(src, cors);
      sharp.className = 'sr-sharp';
      addSlide(bg, h('div', 'sr-move', copyCanvas(blur), sharp));
      addSlide(panelStack, h('div', 'sr-move', copyCanvas(blur)));
      addSlide(devices.stack, h('div', 'sr-move', copyCanvas(blur)));
    }).catch(() => { if (src === bgSrc) bgSrc = ''; });
  }
  function addSlide(stack, inner) {
    const slide = h('div', 'sr-slide', inner);
    stack.append(slide);
    void slide.offsetWidth; // start the fade from nothing
    slide.classList.add('on');
    const older = [...stack.children].slice(0, -1);
    setTimeout(() => older.forEach((o) => o.remove()), 900);
  }

  function paintCentre() {
    const s = car.centred();
    put(pName, s?.name || '');
    put(pDesc, s?.description || '');
    pDesc.hidden = !s?.description;
    const parts = [];
    if (s?.artist) parts.push(`By ${s.artist}`);
    if (s?.count != null) parts.push(`${s.count} ${s.count === 1 ? 'song' : 'songs'}`);
    put(pMeta, parts.join(' · '));
    pMeta.hidden = !parts.length;
    car.el.dataset.centre = s?.id || '';
  }
  function paintSlider() {
    const { pos, n } = car.position();
    const width = Math.max(0.08, 1 / Math.max(1, n));
    thumb.style.width = (width * 100).toFixed(2) + '%';
    const at = n > 1 ? Math.max(0, Math.min(1, pos / (n - 1))) : 0;
    thumb.style.left = (at * (1 - width) * 100).toFixed(2) + '%';
  }
  // the carousel moves on its own frames: the slider follows it by watching the covers' transforms change
  new MutationObserver(paintSlider).observe(car.el, { subtree: true, attributes: true, attributeFilter: ['style'] });

  function paintList(stationId, cur) {
    const st = hub.st;
    const entry = stationId === 'queue' ? null : hub.tracks.get(stationId);
    const useQueue = stationId === 'queue' || (!!entry?.note && !entry.items.length);
    const items = useQueue ? [cur, ...(st?.queue || []).filter((x) => !cur || !same(x, cur))].filter((x) => x?.id) : entry?.items || [];
    const text = entry?.note || (!items.length && entry?.at ? 'No songs here' : '');
    put(note, text);
    note.hidden = !text;
    list.dataset.station = stationId || '';
    const sig = [stationId, useQueue, ...items.map((i) => i.id + (i.image || ''))].join();
    if (sig !== listSig) {
      const sameStation = list.dataset.built === String(stationId);
      const top = list.scrollTop;
      listSig = sig;
      list.dataset.built = String(stationId);
      list.replaceChildren(...items.map((item) => {
        const img = h('img', 'sr-row-cover'); img.alt = ''; img.loading = 'lazy'; img.referrerPolicy = 'no-referrer';
        const src = coverSrc(item.image);
        if (src) img.src = src;
        const state = h('span', 'sr-row-state', iconSpan('play'), h('span', 'sr-eq', h('i'), h('i'), h('i')));
        const row = button('sr-row', (item.name || '') + (item.artist ? ' · ' + item.artist : ''), img,
          h('span', 'sr-row-text', put(h('span', 'sr-row-name'), item.name || ''), put(h('span', 'sr-row-artist'), item.artist || '')),
          h('span', 'sr-row-dur', fmt(item.duration)), state);
        row.dataset.id = item.id;
        row.onclick = () => {
          const on = playingNow()?.item;
          if (on && (on.id ? on.id === item.id : same(on, item))) { togglePlay(); return; }
          hub.playHold = null;
          claim(item); // shown at once
          const action = useQueue ? 'play-queued' : 'play-track';
          const args = useQueue || stationId === 'liked' ? { id: item.id } : { id: item.id, playlist: stationId };
          const station = useQueue ? null : stationId;
          if (station) expectStation(station);
          command(action, args).catch((e) => {
            hub.expect = null; hub.claim = null;
            if (e.code !== 'no-device' || !wantDevice({ action, args, station, item })) failed(e);
            publish();
          }).finally(refreshSoon);
          publish();
        };
        row.pbSong = item;
        return row;
      }));
      list.scrollTop = sameStation ? top : 0;
      if (!sameStation) scrolledTo = '';
    }
    // by id, else by name: the Mac's player and the list may mean the same song by two ids
    const rows = [...list.children];
    const row = (cur && (rows.find((r) => r.dataset.id === cur.id) || rows.find((r) => same(r.pbSong, cur)))) || null;
    for (const r of rows) {
      r.classList.toggle('current', r === row);
      if (r === row) r.setAttribute('aria-current', 'true'); else r.removeAttribute('aria-current');
    }
    if (row && scrolledTo !== row.dataset.id && list.clientHeight && Date.now() - touchedAt > 10000) {
      const first = !scrolledTo;
      scrolledTo = row.dataset.id;
      list.scrollTo({ top: row.offsetTop - (list.clientHeight - row.offsetHeight) / 2, behavior: first ? 'auto' : scrollBehavior() });
    }
  }

  // Spotify has no device to play on: the list opens with `pending` waiting. False when there is nothing to open it on.
  function wantDevice(pending) {
    if (view !== 'tuned') return false;
    hub.pending = pending;
    devices.open(now.device);
    return true;
  }

  function render() {
    const st = hub.st, real = playingNow(), cur = real?.item || null;
    const connected = !st || st.connected !== false;
    const problem = !connected ? '' : !st && hub.stErr ? hub.stErr : !hub.lib && hub.libErr ? hub.libErr : '';
    const pid = playingId();
    if (!decided && st && (hub.lib || hub.libErr || !connected)) {
      decided = true;
      // the Vehicle screen, once chosen, stays open
      if (mode !== 'vehicle') {
        view = real?.playing && pid ? 'tuned' : 'picker';
        mode = pid === 'liked' ? 'demand' : 'radio';
      }
      wantCentre = pid || tunedId();
    }
    if (!connected) { view = 'picker'; hub.pending = null; devices.close(false); }
    box.classList.toggle('sr-tuned', view === 'tuned');
    box.classList.toggle('sr-playing', !!real?.playing);
    box.classList.toggle('sr-still', scrollBehavior() === 'auto');
    box.classList.toggle('sr-problem', !!problem || !connected);
    const onVehicle = mode === 'vehicle';
    box.classList.toggle('sr-vehicle-on', onVehicle);
    put(notice, problem);
    notice.hidden = !problem || onVehicle;
    connect.hidden = connected;
    expired.hidden = st?.code !== 'expired';
    connectButton.disabled = connecting;

    const limited = hub.limitedSince && Date.now() - hub.limitedSince > 30_000 && Date.now() < hub.limit.until;
    const trouble = hub.offline ? 'No internet connection' : limited ? 'Spotify is limiting requests' : '';
    if (line.textContent !== trouble) put(line, trouble);
    line.hidden = !trouble;
    document.body.classList.toggle('offline', hub.offline);

    const stationId = pid || tunedId() || hub.lib?.[0]?.id || null;
    const station = stationId && stationId !== 'queue' ? findStation(stationId) : null;
    // the song's cover; a song not yet matched keeps the cover before; else the playlist's
    const songCover = coverSrc(cur?.imageLarge || cur?.image);
    if (songCover) hub.lastCover = songCover;
    const model = {
      cover: songCover || (cur && !cur.id ? hub.lastCover : '') || stationCover(station),
      name: cur ? cur.name : station?.name || 'Nothing playing',
      song: cur ? [cur.artist, station?.name].filter(Boolean).join(' · ') : station ? 'Nothing playing' : '',
      current: !!cur, playing: !!real?.playing, connected,
      id: cur ? cur.id || keyOf(cur) : '', pos: position(real), dur: real?.dur || 0, disallows: st?.disallows || [],
      device: st?.device || null,
    };

    const loaded = !!cur && connected;
    nowPlaying.hidden = !loaded;
    box.classList.toggle('sr-has-now', loaded);
    if (loaded) {
      setImg(npCover, model.cover);
      put(npName, cur.name || '');
      nowPlaying.setAttribute('aria-label', `Now playing: ${cur.name || ''}`);
    }

    // behind the Vehicle screen the carousel stays as it is (filled once, for the background)
    if (!onVehicle || !car.centred()) {
      const shown = connected ? stations(mode) : [];
      if (shown.length) {
        car.set(shown);
        if (wantCentre) {
          const i = shown.findIndex((p) => p.id === wantCentre);
          if (i >= 0) car.go(i, true);
          wantCentre = null;
        }
      } else car.set([]);
    }
    if (onVehicle && view === 'picker') vehicle.update();
    for (const [name, b] of modeButtons) { b.classList.toggle('on', name === mode); b.setAttribute('aria-pressed', String(name === mode)); }
    tuneButton.disabled = !car.centred() || !!problem || !connected;
    paintCentre();
    paintSlider();
    now.update(model, unit * .5194);
    if (view === 'tuned' && stationId) {
      if (stationId !== 'queue') readTracks(stationId);
      paintList(stationId, cur);
    }
    paintBackground(real);
    const after = upNext(cur); // its cover is ready before it is needed
    const soon = coverSrc(after?.imageLarge || after?.image);
    if (soon) loadCover(soon).catch(() => {});
  }

  // ---- size
  function measure() {
    const width = box.offsetWidth, height = box.offsetHeight;
    if (!width || !height) return;
    const portrait = height > width * 1.05;
    box.classList.toggle('sr-portrait', portrait);
    // one reference unit (the design is drawn on a 748 x 465 frame)
    unit = portrait ? width / 600 : Math.min(width / 748, height / 430);
    box.style.setProperty('--u', unit.toFixed(4) + 'px');
    box.style.setProperty('--w', width + 'px');
    box.style.setProperty('--h', height + 'px');
    car.setUnit(unit);
    // the list's own copy of the blurred background lies exactly over the background
    panelStack.style.left = -panel.offsetLeft + 'px';
    panelStack.style.top = -panel.offsetTop + 'px';
    render();
    devices.place();
  }
  // measured on the next frame: an observer must not change what it measures
  let sizing = 0;
  new ResizeObserver(() => { if (!sizing) sizing = requestAnimationFrame(() => { sizing = 0; measure(); }); }).observe(box);
  const paintStill = () => box.classList.toggle('sr-off', !onScreen || document.hidden);
  new IntersectionObserver((entries) => {
    onScreen = entries[entries.length - 1].intersectionRatio > 0.02;
    paintStill();
  }, { threshold: [0, 0.05] }).observe(box);
  document.addEventListener('visibilitychange', paintStill);

  // left and right arrows move the covers while the picker is on screen
  window.addEventListener('keydown', (e) => {
    if (e.key === 'Escape' && devices.isOpen()) { devices.close(true); return; }
    if (view !== 'picker' || mode === 'vehicle' || e.altKey || e.ctrlKey || e.metaKey || (e.key !== 'ArrowLeft' && e.key !== 'ArrowRight')) return;
    e.preventDefault();
    car.step(e.key === 'ArrowLeft' ? -1 : 1);
  }, true);

  hub.views = { render, wantDevice };

  return {
    render,
    /** Once a second while the app is in front. */
    tick() { when.update(); readLib(); render(); },
    readState,
    reading: () => hub.stBusy,
    askedAt: () => hub.stAt,
    /** What spotifyEvery() decides on. */
    spotify: () => ({ playing: isPlaying(), macReports: !!hub.media?.playing, limit: hub.limit, now: Date.now() }),
    /** The Mac's Spotify plays, or changed within the last minute. */
    macRecent: () => !!hub.media && (hub.media.playing || performance.now() - hub.media.changedAt < 60_000),
    /** What the Mac plays (GET /media), or null when it says nothing or cannot be asked. */
    media(m) {
      const changed = absorbMedia(m);
      // music from anything else (a browser, say) also asks Spotify what is on
      const mediaKey = m && m.app !== 'Spotify' ? [m.title, m.artist, m.playing].join('|') : '';
      if (mediaKey !== hub.mediaKey) {
        const first = hub.mediaKey === null;
        hub.mediaKey = mediaKey;
        if (!first) { readState(true); later(() => readState(true), 1500); }
      }
      if (changed) publish();
    },
    onVehicle: () => mode === 'vehicle' && view === 'picker',
    /** GET /session's word on the Spotify sign-in. */
    session(spotify) {
      if (spotify === 'none' || spotify === 'expired') signedOut(spotify);
      else if (spotify === 'ok' && hub.st?.connected === false) signedIn();
      else return;
      render();
    },
    /** Back in front: everything is read once. */
    wake() {
      hub.libAt = 0;
      for (const entry of hub.tracks.values()) entry.at = 0;
      readState(true);
      readLib();
      if (devices.isOpen()) devices.read();
      render();
    },
  };
}
