# AGENTS.md

Rules for coding agents (and people) working on FreeTheNotch.

## 1. Project Overview & Stack

- **Purpose:** FreeTheNotch is a native macOS utility providing a Dynamic Island for the MacBook notch, a menu bar / Side Notch system dashboard, and lock screen widgets.
- **Stack:** Swift 5, SwiftUI hosted in AppKit (`NSWindow` / `NSPanel`), macOS 14+ (arm64 only, hardened runtime, non-sandboxed), `lottie-ios` (Swift Package Manager), Swift Testing (`FreeTheNotchTests`, non-hosted), local persistence via `UserDefaults` (`ftn.*` keys) and `Application Support`. No backend or database.
- **Docs Map:**
  - [README.md](README.md) — Overview, tech stack, quick start, credits, and license
  - [docs/TECHNICAL_DESIGN.md](docs/TECHNICAL_DESIGN.md) — Architecture, window mechanics, subsystems, and private APIs
  - [docs/FEATURES.md](docs/FEATURES.md) — User-facing feature guide, permissions, and known limits
  - [docs/GALLERY.md](docs/GALLERY.md) — Feature screenshots
  - [docs/SETTINGS.md](docs/SETTINGS.md) — Settings pane screenshots

## 2. Essential Commands

- **Build (Debug compile check):**
  ```sh
  xcodebuild -project FreeTheNotch.xcodeproj -scheme FreeTheNotch -configuration Debug build CODE_SIGNING_ALLOWED=NO
  ```
  *(Unsigned builds are compile checks only; they do not match a signed copy run from Xcode.)*
- **Build (Release):**
  ```sh
  xcodebuild -project FreeTheNotch.xcodeproj -scheme FreeTheNotch -configuration Release build CODE_SIGNING_ALLOWED=NO
  ```
- **Test (Single):**
  ```sh
  xcodebuild -project FreeTheNotch.xcodeproj -scheme FreeTheNotch -configuration Debug test -only-testing:FreeTheNotchTests/<TestStructName> CODE_SIGNING_ALLOWED=NO
  ```
- **Test (Full):**
  ```sh
  xcodebuild -project FreeTheNotch.xcodeproj -scheme FreeTheNotch -configuration Debug test CODE_SIGNING_ALLOWED=NO
  ```
- **Lint / Format:**
  ```sh
  swift format lint -r Sources Tests
  swift format -i <file>
  ```
  *(Follows `.swift-format`: 4 spaces, 120 columns. Lint must print nothing.)*
- **Xcode Project Check (after editing `project.pbxproj`):**
  ```sh
  plutil -lint FreeTheNotch.xcodeproj/project.pbxproj
  ```

## 3. Hard Constraints & Guardrails

### Never
- Never commit without asking first.
- Never create a nested `FreeTheNotch/` source folder; keep application code under `Sources/` and tests under `Tests/`.
- Never add compiler warnings (treat new warnings as errors) or rely on `#if DEBUG` for release behavior.
- Never use force unwraps, `try!`, or `as!`, except on literals that cannot fail (`URL(string: "https://…")!` as a `static let`).
- Never ignore errors with `try?` when the user is told something succeeded.
- Never use `print` or `NSLog`; use `Logger` (`Sources/Core/Log.swift`).
- Never run subprocesses (`system_profiler`, `pmset`, `nettop`) or blocking I/O on the main thread.
- Never measure a container and feed the size back into its children (`onGeometryChange` caused hangs).
- Never apply `drawingGroup()` over large or screen-sized views; pause `TimelineView` animations when their window is not in front.
- Never let tests touch real `~/Library`, `UserDefaults.standard`, the network, or the user's wallpaper.
- Never take assets (Lottie files, sounds, images) from Atoll or another repo (Atoll's assets are not GPL), and never bundle copyrighted characters (even if listed as free on LottieFiles).
- Never write build numbers in docs (the About page shows the running build).

### Always
- **Reference source first:** For notch, HUD, lock screen, media, Bluetooth, and calendar behavior, read [Atoll](https://github.com/Ebullioscopic/Atoll) first; for the menu bar panel, read [Vorssaint](https://github.com/vorssaint/vorssaint-utils) first (`git clone --depth 1` into scratchpad; `gh` is not installed). Keep an attribution header in each ported file naming the project and source file, and state which reference file a fix mirrors (or state that none exists).
- **Licensing (GPL-3.0-or-later):** New borrowed code must be GPL-compatible (GPL, MIT, BSD, Apache-2.0). For non-GPL code or licensed free assets (e.g., vector-only LottieFiles with Lottie Simple License), add license text/credit to `THIRD_PARTY_NOTICES.md`, `README.md` Credits, and the About page's Acknowledgements.
- **Lottie files:** Vector only (files with image assets do not load from a bare `.json`).
- **Project file (`FreeTheNotch.xcodeproj/project.pbxproj`):** Does not use synchronized folders. Every new source/resource file requires 4 entries (`PBXFileReference`, `PBXBuildFile`, its group's `children` with matching `path = Folder;`, and the Sources/Resources phase). Use unused 24-hex-digit IDs `F1E2D3C4B5A6978877665Xxx` (verify via `grep`), quote `$(...)` values, and add testable files to `FreeTheNotchTests` Sources phase with a second `PBXBuildFile`.
- **Locale testing:** Test with a decimal-comma locale (e.g., Vietnamese), not only English.

### Do Not Regress
- No click-to-pin on the notch.
- Home is always visible and first in the notch (cannot be hidden or reordered).
- Do not round the notch's top corners; the notch window never resizes (only the SwiftUI shape morphs).
- No battery percentage or charging row in the idle notch.
- Lock screen: no second clock, no full-screen overlay, no delayed hide after unlock (only `LockWallpaperTransition` click-through cover during WallpaperAgent restart; lift it when macOS re-exports the wallpaper, not on a timer; click artwork to exit).
- Artwork wallpaper: keep the `Application Support` backup, restore at launch and on quit, and never overwrite an existing backup.
- Do not snap the seek bar to every bridge sample.
- No screen recording, system-audio capture, or microphone use.
- Skins stay fixed combos (None, Jungle, Cozy Cat, Christmas, Sakura, Custom); no mix-and-match.
- Side Notch system panel closes on a click in the Settings window.
- Keep the inline lock screen preview in Settings → Lock Screen; do not re-add the removed separate preview window/tool.
- Keyboards without battery reporting (e.g., Keychron) have no level; do not fake one.

### Diagnostics Gotchas
- **Logs:** `/usr/bin/log show --last 1h --predicate 'subsystem == "com.freethenotch.app"'` (use full `/usr/bin/log` path; `log` is a zsh builtin). Keep the `[FreeTheNotch]` prefix and mark values `privacy: .public` only when non-personal.
- **Hangs & Crashes:** Debug hangs write `~/Library/Logs/FreeTheNotch/hang-*.txt` after a 3 s main-thread stall (`sample <pid> 3` if hung); crashes at `~/Library/Logs/DiagnosticReports/FreeTheNotch-*.ips`.
- **Permissions & Windows:** Check `tccd` / `locationd` logs for missing entitlements in `FreeTheNotch.entitlements` (`tccutil reset <Service> com.freethenotch.app` to reset). Check window layers with `CGWindowListCopyWindowInfo`.

## 4. Code Style & Patterns

- **Swift conventions:** Follow [Swift API Design Guidelines](https://www.swift.org/documentation/api-design-guidelines/). No abbreviations at call sites; booleans read as assertions (`isPlaying`, `hasPrincipalTerm`); methods say what they do (`restoreBackup()`, not `handle()`).
- **Files & Types:** One main type per file, named after it; split files before ~500 lines. Keep pure logic (models, parsers, formatters, layout math) in Foundation-only files separate from views/controllers.
- **Access & State:** `private` by default, `private(set)` for read-only external state, `final` on non-subclassed classes. No global mutable state; use enums for closed sets and `static let` for constants (e.g., `NotchStyle`).
- **Concurrency:** Mark main-thread-only classes `@MainActor`; prefer `async`/`await` and `Task.sleep` over `DispatchQueue.asyncAfter` chains or `Timer`s; hop to `@MainActor` from background callbacks before touching published state.
- **SwiftUI & AppKit:** Use `@ViewBuilder` instead of `AnyView` (except root views for AppKit hosting/popovers); use `foregroundStyle` over `foregroundColor`; no deprecated APIs; no work or formatter allocation in `body` or `init`. Set `isReleasedWhenClosed = false` on reusable `NSWindow`s. Use `.panelSecondary` / `.panelTertiary` in the menu bar panel.
- **Locale-aware text:** Use `FormatStyle` / `.formatted(...)` or `String(format:locale:)` for decimals, dates, and units.
- **Shared helpers:** Reuse `Subprocess` (read pipe before waiting, add timeout), `SystemSettings.open(_:)`, `DurationFormat`, `PanelFormat`, `PlaybackClock`, and `Logger`.
- **Comments:** English only; explain *why* or non-obvious constraints, no history/dates/author references in code; `///` doc comments on types and non-obvious members.
- **Settings & Notch wiring:** Add `@Published` + `PersistedSetting` (`ftn.*`, never rename keys or change stored types) in `Sources/Core/SettingsStore.swift`, and UI rows in `Sources/Core/SettingsView+<Section>.swift` (plus test buttons in HUD → HUD Tests for non-on-demand features). Keep `NotchPage.bodyHeight(for:…)` as the single height source with Combine sinks in `NotchWindowController`. Notch popovers must set `NotchPopoverTracker.shared.isOpen` and use `FittingScrollView`.
- **Tests (`Tests/`):** Non-hosted Swift Testing bundle (`import Testing`, `@Test`, `#expect`/`#require`, parameterized `@Test(arguments:)`, behavior-named functions, independently worked-out assertions). Add tests for new logic and regression tests for bug fixes; update existing tests when behavior changes.

## 5. Definition of Done

1. Format every edited Swift file (`swift format -i <file>`) and verify `swift format lint -r Sources Tests` prints nothing.
2. Verify all three `xcodebuild` checks pass with zero new compiler warnings:
   - `xcodebuild -project FreeTheNotch.xcodeproj -scheme FreeTheNotch -configuration Debug test CODE_SIGNING_ALLOWED=NO`
   - `xcodebuild -project FreeTheNotch.xcodeproj -scheme FreeTheNotch -configuration Release build CODE_SIGNING_ALLOWED=NO`
   - `plutil -lint FreeTheNotch.xcodeproj/project.pbxproj` (if `.pbxproj` was edited)
3. Update `README.md` (and its **Version** line) and `docs/TECHNICAL_DESIGN.md` (and its **Last updated** date and version) whenever behavior or architecture changes.
4. For visual/UI changes (windows, animations, hover/click, lock screen): stop the running app, press **⌘R** in Xcode (if `project.pbxproj` changed and Xcode reports a missing file: quit Xcode, reopen, Clean Build Folder `⇧⌘K`, then `⌘R`), and state plainly what was built/verified vs. what must be checked on screen. Once visually approved, stop the app from Xcode and quit Xcode.
5. If the Nicholas Hub MCP is available, sync the repository architecture via `arch_document` after new commits (skip if unavailable).
