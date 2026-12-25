# Leonida Radio

A private iPad app: Spotify playlists as GTA VI radio stations. It controls Spotify on any of your devices and shows the
Mac's and Claude's usage under Vehicle. It does not play sound itself.

## Install

1. Copy `Config/Local.example.xcconfig` to `Config/Local.xcconfig` and fill in the Spotify client id and Xcode team.
2. In the Spotify developer app, add the redirect address `leonidaradio://callback`.
3. Put the logo at `web/radio/logo.png` (optional) and run `swift Tools/make-icon.swift` for the app icon.
4. Run `xcodegen generate`, open `LeonidaRadio.xcodeproj`, choose the iPad and press Run.

## Pair the Mac

Only Vehicle and the fastest song changes need this. On the Mac, open PhoneBox's settings (<http://127.0.0.1:8765>),
General, Wi-Fi & Tailscale, Pair a phone over Wi-Fi. In the app, open Vehicle, tap PAIR THE MAC and scan the code.

## Parts

- `web/`: the screen. `web-tests/`: its tests (`npm ci`, `npx playwright install webkit`, `npx playwright test`).
- `RadioKit/`: Spotify sign-in and client, the link to the Mac (`swift test`).
- `App/`: the iPad app around them.
- `docs/bridge-contract.md`: what the screen asks and what the app answers.

Parts of `web/` and `RadioKit/` come from PhoneBox (MIT; licences in `web/licenses` and `RadioKit/LICENSE-PhoneBox`). The
logo is a trademark of its owner and stays out of git.
