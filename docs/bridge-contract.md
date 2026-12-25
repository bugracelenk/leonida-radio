# Bridge contract

What the screen (`web/`) asks and what native code (`RadioKit/`, `App/`) answers. Both sides are built against this file.

## Transport

`api(path, method = 'GET', timeout)` in `web/host.js` sends `{ key, method, path }`. In the app it goes to
`window.webkit.messageHandlers.radio.postMessage(...)`, where `key` is `window.__radioKey`, put there by native code at
document start. In a browser it goes to `window.RadioDemo.request(method, path)`. Both resolve to
`{ status: number, body: string }` with JSON in `body`.

A status outside 200-299 makes `api` throw an `Error` whose message is `body.error`, with `status`, `code` and `limit`
copied from the body. A request that takes longer than `timeout` throws with code `timeout`.

`path` starts with `/` and may carry a query. Only the paths below exist; anything else is answered 403.

## Session

- `GET /session` -> `{ spotify: "none" | "expired" | "ok", mac: { state: "none" | "ok" | "offline" | "refused", name: string | null } }`
- `POST /session/connect` -> `{ ok, cancelled?, error? }`, answered when the sign-in sheet has closed. No timeout.
- `POST /session/pair` -> `{ ok, cancelled?, error? }`, answered when the QR scanner has closed. No timeout.
- `POST /session/open-spotify` -> `{ ok }`

## Spotify

Track: `{ id, name, artist, image, imageLarge, duration }`, where `id` is a Spotify URI and `duration` is ms or null.
Playlist: `{ id, name, artist, image, imageLarge, description, count }`, where `artist` is the owner.

- `GET /controls/spotify/state[?fresh=1]` ->
  `{ connected: true, current: Track | null, playing: bool | null, queue: Track[], shuffle, repeat, disallows: string[],
  context: string | null, volume: 0-100 | null, progress: ms | null, ageMs, device: { id, name, type } | null,
  limit?: { kind: "rate" | "quota", until: epoch ms } }`
  - `context` is a playlist or album URI, or `spotify:collection` for Liked Songs.
  - `volume` is null when there is no device or its volume cannot be set.
  - No active player is a normal answer: `current: null, device: null, queue: []`.
  - While Spotify limits requests, the last answer is given again with `limit` set and `ageMs` counted on.
- `GET /controls/spotify/library?view=playlists|liked|playlist&page=N[&id=URI]` ->
  `{ connected: true, items, more: bool, note?: string }`. `note` says why a playlist's songs are not listed.
- `GET /controls/spotify/devices` -> `{ connected: true, items: [{ id, name, type, active: bool, restricted: bool }] }`.
  `type` is Spotify's word in lower case: `computer`, `tablet`, `smartphone`, `speaker`, `tv`, ...
- `POST /controls/spotify/action/<action>` -> `{ ok: true }` or `{ ok: false, error, code? }`, status 200 in both cases.
  - `play`, `pause`, `next`, `prev`
  - `volume?id=0-100`
  - `play-playlist?id=URI[&device=ID]`
  - `play-track?id=URI[&playlist=URI][&device=ID]`; without `playlist` it is a Liked Songs song, played with those after it
  - `play-queued?id=URI[&device=ID]`
  - `device?id=ID&play=true|false`; `play=true` starts the music there, `false` keeps it as it is
  - `code` is `"no-device"` when Spotify has no active device to play on.

For every Spotify path except the actions:

- Never signed in: 200 `{ connected: false, code: "none" }`. Sign-in expired or revoked: 200 `{ connected: false, code: "expired" }`.
- No network: status 503 `{ error: "offline", code: "offline" }`. The screen keeps its last picture.
- Limited with nothing to repeat: status 429 `{ error, limit }`.
- Any other failure at Spotify: status 502 `{ error }`. A request that makes no sense (bad page, bad id): status 400 `{ error }`.

Actions report the same as `{ ok: false, error, code: "none" | "expired" | "offline" | "limited" }`.

## Mac

Passed on unchanged from Leonida Helper on the Mac (or, until it is removed, the PhoneBox agent):

- `GET /media` -> `{ media: { app, title, artist, album, durMs, posMs, ageMs, playing, ... } | null }`
- `GET /state` -> the Mac's state frame (`host`, `pc`, `ping`, ...)
- `GET /quotas` -> `{ providers: [...], overview }`

Errors: status 404 code `mac-none` (never paired), 503 `mac-offline`, 403 `mac-refused` (pair again), also when the Mac shows
another certificate than the paired one). Other answers of the Mac are passed on with their status.

## Who decides when to ask

- The screen decides when to ask for state (`schedule.js`), the device list, `/media`, `/state` and `/quotas`.
- Native code decides when Spotify's queue is read: on a song change, after an action or device change, or after 30 s.
  Otherwise it repeats the last queue. It also holds every request back while Spotify's limit lasts, except actions during
  a quota refusal, which still try.
