# Leonida Radio

A private iPad app: Spotify playlists as GTA VI radio stations. It controls Spotify on any of your devices and shows the
Mac's and Claude's usage under Vehicle. It does not play sound itself.

## Install

1. Copy `Config/Local.example.xcconfig` to `Config/Local.xcconfig` and fill in the Spotify client id and Xcode team.
2. In the Spotify developer app, add the redirect address `leonidaradio://callback`.
3. Put the logo at `web/radio/logo.png` (optional) and run `swift Tools/make-icon.swift` for the app icon.
4. Run `xcodegen generate`, open `LeonidaRadio.xcodeproj`, choose the iPad and press Run.

## The Mac: Leonida Helper

Only Vehicle and the fastest song changes need it. It is a menu bar app that answers the paired iPad on port 8770.

1. In `Helper/`, run `xcodegen generate`, then
   `xcodebuild -project LeonidaHelper.xcodeproj -scheme LeonidaHelper -configuration Release -derivedDataPath build build`.
2. Copy `build/Build/Products/Release/Leonida Helper.app` to `/Applications` and open it. Allow it to control Spotify.
3. Choose Pair iPad in its menu. On the iPad, open Vehicle, tap PAIR THE MAC and scan the code.
4. Turn on Open at Login in the menu.

## Parts

- `web/`: the screen. `web-tests/`: its tests (`npm ci`, `npx playwright install webkit`, `npx playwright test`).
- `RadioKit/`: Spotify sign-in and client, the link to the Mac (`swift test`).
- `App/`: the iPad app around them.
- `Helper/`: the Mac app; its logic is in `Helper/HelperKit` (`swift test`).
- `docs/bridge-contract.md`: what the screen asks and what the app answers.

Parts of `web/`, `RadioKit/` and `Helper/` come from PhoneBox (MIT; licences in `web/licenses` and the `LICENSE-PhoneBox` files). The
logo is a trademark of its owner and stays out of git.
