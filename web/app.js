// Boots the radio and decides when to ask: Spotify's state (radio/schedule.js), the Mac's player, and the Mac's and
// Claude's numbers while Vehicle is on screen. Nothing is asked while the app is in the background.
import { D, api, quotaProviders, setState, toast } from './host.js';
import { spotifyEvery } from './radio/schedule.js';
import { createRadio } from './radio/widget.js';

const MEDIA_FAST = 400, MEDIA_SLOW = 2000, AWAY = 10_000, STATE_EVERY = 1000, QUOTAS_EVERY = 60_000,
  QUOTAS_WAITING = 5000;
// the app tries the Mac's addresses one after another, up to 3 s each
const MAC_WAIT = 10_000;

const radio = createRadio(document.getElementById('radio'), { pair });

// ---------------------------------------------------------------- the Mac
// mac-none and mac-refused: not asked again until it is paired or the app comes back
const unpaired = () => D.mac.state === 'none' || D.mac.state === 'refused';
function macAnswered() {
  if (D.mac.state === 'ok') return;
  D.mac.state = 'ok';
  quotasAt = 0;
  radio.render();
}
function macFailed(e) {
  D.mac.state = e.code === 'mac-none' ? 'none' : e.code === 'mac-refused' ? 'refused' : 'offline';
  D.state = null; D.quotas = null;
  radio.media(null); // what the Mac last said no longer counts
  radio.render();
}

let mediaTimer = 0, mediaBusy = false, mediaAt = -Infinity, mediaReady = false;
function planMedia() {
  clearTimeout(mediaTimer);
  if (!mediaReady || mediaBusy || document.hidden || unpaired()) return;
  const every = D.mac.state === 'offline' ? AWAY : radio.macRecent() ? MEDIA_FAST : MEDIA_SLOW;
  mediaTimer = setTimeout(readMedia, Math.max(0, every - (performance.now() - mediaAt)));
}
async function readMedia() {
  clearTimeout(mediaTimer);
  if (mediaBusy || document.hidden || unpaired()) return; // never two at once
  mediaBusy = true;
  mediaAt = performance.now();
  try {
    const answer = await api('/media', 'GET', MAC_WAIT);
    macAnswered();
    radio.media(answer.media);
  } catch (e) { macFailed(e); }
  mediaBusy = false;
  planMedia();
}

// the state frame and the quotas: Vehicle only
let stateBusy = false, stateAt = 0, quotasBusy = false, quotasAt = 0, onVehicle = false;
function vehicle() {
  if (document.hidden || !radio.onVehicle()) { onVehicle = false; return; }
  if (!onVehicle) { onVehicle = true; stateAt = 0; quotasAt = 0; } // on opening: at once
  if (unpaired()) return;
  const now = Date.now();
  if (!stateBusy && now - stateAt >= (D.mac.state === 'offline' ? AWAY : STATE_EVERY)) {
    stateBusy = true; stateAt = now;
    api('/state', 'GET', MAC_WAIT)
      .then((state) => { setState(state); macAnswered(); radio.render(); }, macFailed)
      .finally(() => { stateBusy = false; });
  }
  // the Mac's first answer comes before it has asked Anthropic itself: asked again soon, until there are numbers
  const waiting = D.mac.state === 'ok' && !quotaProviders().some((p) => p.limits?.length);
  if (!quotasBusy && now - quotasAt >= (waiting ? QUOTAS_WAITING : QUOTAS_EVERY)) {
    quotasBusy = true; quotasAt = now;
    api('/quotas', 'GET', 10_000)
      .then((quotas) => { D.quotas = quotas; radio.render(); }, macFailed)
      .finally(() => { quotasBusy = false; });
  }
}

async function pair(button) {
  button.disabled = true;
  try {
    const result = await api('/session/pair', 'POST', 0);
    if (result.ok) {
      D.mac.state = null;
      mediaAt = -Infinity; onVehicle = false;
      radio.render();
      readMedia();
      vehicle();
    } else if (!result.cancelled) toast(result.error || 'Pairing failed');
  } catch (e) { toast(e.message); }
  finally { button.disabled = false; }
}

// ---------------------------------------------------------------- the session and Spotify
async function session() {
  try {
    const answer = await api('/session', 'GET', 5000);
    D.mac.name = answer.mac?.name || null;
    if (D.mac.state === null) D.mac.state = answer.mac?.state || null;
    radio.session(answer.spotify);
    radio.render();
  } catch (_) {} // the reads below say what is wrong
}

function spotify() {
  if (document.hidden || radio.reading()) return;
  const every = spotifyEvery(radio.spotify());
  if (every != null && Date.now() - radio.askedAt() >= every) radio.readState();
}

setInterval(() => { spotify(); vehicle(); }, 250);
setInterval(() => { if (!document.hidden) radio.tick(); }, 1000);

document.addEventListener('visibilitychange', () => {
  if (document.hidden) { clearTimeout(mediaTimer); return; }
  if (unpaired()) D.mac.state = null; // worth one more try
  mediaAt = -Infinity; onVehicle = false;
  radio.wake();
  session();
  readMedia();
  vehicle();
});

// an app, not a web page: no long-press menu, no pinch
for (const type of ['contextmenu', 'gesturestart', 'dblclick']) document.addEventListener(type, (e) => e.preventDefault());

radio.tick();
spotify();
// the radio does not wait for the Mac: only the Mac's own reads wait to hear whether it is paired
session().finally(() => { mediaReady = true; planMedia(); });
