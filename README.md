<p align="center"><img src="web/radio/logo-default.svg" width="180" alt=""></p>

<h1 align="center">Leonida Radio</h1>

<p align="center">Your Spotify playlists as car radio stations, on an iPad.</p>

![The station picker](docs/images/stations.png)

I had an iPad gathering dust, so I turned it into a car radio. Leonida Radio is a fun little side project: every
Spotify playlist becomes a station, and tuning in plays it on whichever of your devices you like. The whole look is
inspired by GTA VI.

An Android version is coming soon.

Big thanks to [PhoneBox](https://github.com/ersinkoc/phonebox): the idea for this project came from there, and so did
some of the code.

## What it does

- **Stations:** flip through your playlists and Liked Songs, then tune in.
- **Now playing:** the current song, what comes next, and play, skip and volume.
- **Devices:** move the music between your iPad, phone and computers.
- **Vehicle:** live CPU, GPU, memory and network numbers of your Mac, plus your Claude usage. This needs the small Mac app
  in this repo, Leonida Helper, which also makes songs you skip on the Mac show up on the iPad at once.

It is a remote control: the music itself plays in Spotify.

![The song list](docs/images/now-playing.png)

## What you need

- An iPad with iPadOS 17 or later
- A Mac with a recent Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)
- Spotify Premium, and an app of your own in the [Spotify developer dashboard](https://developer.spotify.com/dashboard)
- For Leonida Helper: a Mac with Apple silicon and macOS 15 or later

## Install

1. In the Spotify dashboard, create an app with the Web API and add the redirect address `leonidaradio://callback`.
2. Make your settings file:

   ```sh
   cp Config/Local.example.xcconfig Config/Local.xcconfig
   ```

   Fill in the Spotify client ID and your Xcode team ID. This file stays out of git.
3. In `project.yml`, and in `Helper/project.yml` if you want the Mac app, change `PRODUCT_BUNDLE_IDENTIFIER` to one of
   your own.
4. Generate the project and open it:

   ```sh
   xcodegen generate
   open LeonidaRadio.xcodeproj
   ```

5. Choose your iPad and press Run. In the app, tap **Connect Spotify**.

### Leonida Helper on the Mac (optional)

1. Build it and copy it to Applications:

   ```sh
   cd Helper
   xcodegen generate
   xcodebuild -project LeonidaHelper.xcodeproj -scheme LeonidaHelper -configuration Release -derivedDataPath build build
   ditto "build/Build/Products/Release/Leonida Helper.app" "/Applications/Leonida Helper.app"
   open "/Applications/Leonida Helper.app"
   ```

2. Allow it to control Spotify when macOS asks. It only reads which song is playing.
3. Click the radio icon in the menu bar and choose **Pair iPad**.
4. On the iPad, open **Vehicle**, tap **Pair the Mac** and scan the code.
5. Turn on **Open at Login** in the same menu.

The iPad talks to the helper over your own network or Tailscale, encrypted, and only after pairing. For the Claude usage,
the helper reads the sign-in Claude Code keeps on the Mac and sends it only to Anthropic.

## Use your own logo

The GTA VI logo isn't included, for copyright reasons. The sun you see above is this project's own. To use another one:

1. Save it as `web/radio/logo.png`. A PNG with a transparent background, about 1000 pixels wide, works best. It now shows
   in the app's header.
2. To put it on the app icon too, run:

   ```sh
   swift Tools/make-icon.swift
   ```

3. Add this line to `Config/Local.xcconfig`:

   ```
   APP_ICON = AppIconCustom
   ```

4. Run `xcodegen generate`, then press Run in Xcode.

Git ignores both your logo and the icon made from it, so they stay on your computer. To go back, delete `logo.png` and the
`APP_ICON` line, then do step 4 again.

## How it is built

| Folder | What is in it | Tests |
| --- | --- | --- |
| `web/` | The screen: plain JavaScript and CSS, no framework | `web-tests/`: `npm ci`, `npx playwright install webkit`, `npx playwright test` |
| `App/` | The iPad app around it | |
| `RadioKit/` | Spotify sign-in and requests, the link to the Mac | `swift test` |
| `Helper/` | Leonida Helper, the Mac menu bar app | `swift test` in `Helper/HelperKit` |

[`docs/bridge-contract.md`](docs/bridge-contract.md) describes how the screen and the app talk to each other.

## Licence

[MIT](LICENSE). Parts of `web/`, `RadioKit/` and `Helper/` come from PhoneBox, also MIT
([its licence](RadioKit/LICENSE-PhoneBox)). The Barlow Condensed font is under the
[SIL Open Font License](web/licenses/OFL-BarlowCondensed.txt).

This is a fan project. It is not affiliated with or endorsed by Rockstar Games, Take-Two Interactive, Spotify or
Anthropic. Their names and trademarks belong to them.
