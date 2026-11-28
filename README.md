# FreeTheNotch

A Dynamic Island for the MacBook notch, a system dashboard in the menu bar, and widgets on the lock screen.

- **Version:** 1.3.0
- **Interactive demo:** [freethenotch.nqnhut92.top](https://freethenotch.nqnhut92.top)
- **Support:** [Ko-fi](https://ko-fi.com/nqnhut92) · [Vietnam QR](https://freethenotch.nqnhut92.top/#support-vn)

## Tech Stack

- **Language & UI:** Swift 5, SwiftUI hosted in AppKit (`NSWindow` / `NSPanel`)
- **Runtime & Storage:** macOS 14+ (Apple Silicon, hardened runtime, non-sandboxed); local-only persistence via `UserDefaults` and `Application Support` (no backend or database)
- **Dependencies & Testing:** `lottie-ios` (Swift Package Manager), Apple system frameworks, Swift Testing (`FreeTheNotchTests`)

## Features

- **Notch:** media controls (a spinning record for Apple Music), calendar and reminders, clipboard history, timers, calculator and offline QR codes.
- **Live activities:** Now Playing, timers, Caps Lock, volume, keyboard backlight, battery, Bluetooth, iPhone / iPad sync and AI session status.
- **AI Usage:** Codex, Claude and Antigravity quota, reset times, local token totals, estimated API cost and 80% quota warnings.
- **System dashboard:** CPU/GPU, memory, network, disks, battery and Keep Awake.
- **Side Notch:** optional screen-edge controls for Wi-Fi, sound, Bluetooth and the system dashboard.
- **Lock screen:** media, timers, battery and weather widgets, calendar events, reminders and optional artwork wallpaper.
- **Utilities and appearance:** smooth mouse scrolling, Cleaning Mode, skins and custom Lottie pets.

![Desktop overview with the Jungle notch skin and Side Notch controls](docs/images/desktop-overview.jpg)

![Open notch with music controls, sample calendar event and reminder, and battery levels](docs/images/notch-home.png)

## Prerequisites & Quick Start

**Install prebuilt app:**

1. Download `FreeTheNotch-<version>.zip` from the [latest release](https://github.com/nqnhut92/FreeTheNotch/releases/latest), unzip it, and move `FreeTheNotch.app` into **Applications**.
2. First launch is blocked because the app is not notarized: click **Done**, then open **System Settings → Privacy & Security → Open Anyway**.
3. Grant permissions only for the features you enable (see [Permissions](docs/FEATURES.md#permissions)); for Claude quota, run `claude auth login` once in Terminal.

To update, quit FreeTheNotch (right-click the menu bar icon → Quit) and replace the app in Applications.

**Build and run from source:**

- **Prerequisites:** macOS 14 or later on Apple Silicon (developed and tested on macOS 27), Xcode.

```sh
git clone https://github.com/nqnhut92/FreeTheNotch.git
cd FreeTheNotch
xcodebuild -project FreeTheNotch.xcodeproj -scheme FreeTheNotch -configuration Debug build CODE_SIGNING_ALLOWED=NO
```

To run locally with signing and permissions, open `FreeTheNotch.xcodeproj` in Xcode, set your Team under **Signing & Capabilities**, and press **⌘R** (or archive via **Product → Archive → Distribute App → Custom → Copy App**).

## Project Structure

- `Sources/` — Application code (`Core`, `Modules`, `Notch`, `MenuBar`, `LockScreen`, `FreeTheNotchApp.swift`)
- `Tests/` — Non-hosted Swift Testing suite (`FreeTheNotchTests`)
- `docs/` — Feature guides, screenshots, and technical design documentation
- `scripts/` — Release packaging script (`release.sh`)
- `FreeTheNotch.xcodeproj` — Xcode project (does not use synchronized folders)

## Documentation

- [Feature & Privacy Guide](docs/FEATURES.md) — Detailed feature walkthrough, permissions, and known limits
- [Technical Design](docs/TECHNICAL_DESIGN.md) — Process, window, and subsystem architecture
- [Feature Gallery](docs/GALLERY.md) — Screenshots of the notch, system monitoring, connectivity, and lock screen
- [Settings Gallery](docs/SETTINGS.md) — Screenshots of every Settings pane

## Credits

FreeTheNotch builds on these open-source projects, under their licenses:

- [Atoll](https://github.com/Ebullioscopic/Atoll) (GPL-3.0-or-later): notch, HUDs, lock screen, media, calendar and Bluetooth.
- [Vorssaint](https://github.com/vorssaint/vorssaint-utils) (GPL-3.0-or-later): menu bar panel, SMC reader, calculator parser, and smooth mouse scrolling.
- [DuoBar](https://github.com/Mikeli7666/DuoBar) (MIT): DuoGlyph layout, Wi-Fi monitoring and glyph hosting.
- [CodeNotch](https://github.com/vinzdg/codenotch) (MIT): Side Notch shape, sizes and panel placement; AI usage pricing and streamed token accounting.
- [CodexBar](https://github.com/steipete/CodexBar) (MIT): Antigravity 2.0 nested quota summary parsing and local language-server probing.
- [LaunchAtLogin-Modern](https://github.com/sindresorhus/LaunchAtLogin-Modern) (MIT): Launch at login switch.
- Lunar calendar astronomy from Jean Meeus, *Astronomical Algorithms* (2nd ed., 1998); the implementation is FreeTheNotch's own.
- Inspirational quotes provided by [ZenQuotes API](https://zenquotes.io/).
- [Lottie](https://github.com/airbnb/lottie-ios) (Apache-2.0): animation playback.
- Pet animations from [LottieFiles](https://lottiefiles.com) (Lottie Simple License): Orange Cat Peeping by Kanika, Moody Dog and Reindeer by Bashir, Tiger Happy by Ludovic.

---

## Support

- **International:** [Support on Ko-fi](https://ko-fi.com/nqnhut92)
- **Vietnam (MoMo / VietQR):**

<details>
<summary>Show MoMo / VietQR code (0% fee · scan with any Vietnamese banking app)</summary>

<img src=".github/support-qr.png" alt="MoMo and VietQR code" width="240">

</details>

## License

FreeTheNotch is free software under the [GNU General Public License v3.0 or later](LICENSE). License notices for the projects it builds on are in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

2026 Nicholas Nguyen
