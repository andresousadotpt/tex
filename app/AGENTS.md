# app/AGENTS.md

SwiftPM package `TexApp`, the AppKit client that becomes `Tex.app`. This file adds to
the root `AGENTS.md` and doesn't repeat it.

## Layout
| Path | What |
|---|---|
| `Package.swift` | Product and target `TexApp` (Swift 5 language mode, macOS 15). It is deliberately **not** named `Tex`/`tex`. |
| `Sources/TexApp/Protocol.swift`, `Connection.swift` | Swift side of `PROTOCOL.md`: models, framing, socket path, daemon launch. |
| `Sources/TexApp/SpawnGuard.swift` | Spawn safety: never spawn our own executable (realpath + inode), once per launch, `TEX_SPAWNED_BY`. |
| `Sources/TexApp/main.swift` | Entry point, plus the dev-only `TEX_UI_DEMO` hook. |
| `Sources/TexApp/*View*.swift`, `MainWindowController.swift`, … | UI. It follows `design/*.png`. |
| `Sources/TexApp/Shortcuts.swift` | Shortcut table (menu commands + terminal text editing), user overrides in UserDefaults `shortcuts.v1`. Menu items get their keys from it; add new commands there, not as hard-coded key equivalents. |
| `Sources/TexApp/SettingsView.swift` | Settings window: texd, General, Terminal, Shortcuts (key recorder). |
| `Tests/TexAppTests/` | 24 XCTest tests: `SpawnGuardTests` (13), `FixtureTests` (5, decode `protocol/fixtures/`), `ShortcutTests` (6). |
| `Sources/TexApp/Updater.swift` | Sparkle 2 in-app updates (see "Updates (Sparkle)"). |
| `scripts/bundle.sh` | Builds `build/Tex.app`: the app goes in `Contents/MacOS/Tex`, the CLI in `Contents/Helpers/tex`, Sparkle in `Contents/Frameworks/`. |
| `scripts/codesign.sh` | Signs the bundle inside-out (Sparkle pieces, `Helpers/tex`, app), no `--deep`. `--runtime` adds hardened runtime + timestamp (Developer ID only). |
| `scripts/safe-run.sh` | **The only allowed way to launch the app.** |
| `scripts/mock_texd.py` | Fake daemon for UI work (used by `safe-run.sh -m`). |
| `scripts/make_icon.sh` | Regenerates `Resources/AppIcon.icns` from `assets/logo/tex-icon.svg`. |

## Commands (run from the repo root)
| Task | Command |
|---|---|
| Build | `swift build --package-path app` |
| Tests | `swift test --package-path app` |
| Bundle | `make app-bundle` (or `app/scripts/bundle.sh` once `build/tex` exists; `make app` also stops the live texd, humans only). Version comes from `VERSION`, default `0.1.0-dev`. |
| Launch (dev) | `app/scripts/safe-run.sh [-t secs] [-m] [-s "sec:name,…"] [-g]` |
| Icon | `app/scripts/make_icon.sh` (only when the logo changes) |

- SwiftPM must run outside the agent sandbox. Its manifest sandbox can't nest, and xcrun
  writes to `/var/folders`. For the bundle script inside another sandbox (CI, for example),
  set `TEX_SWIFTPM_NO_SANDBOX=1`, which passes `--disable-sandbox`. With plain `swift build`
  or `swift test`, pass `--disable-sandbox` yourself.
- `safe-run.sh` flags:
  - `-t` is the run time (default 20 s, max 60).
  - `-m` uses the mock daemon instead of `build/tex`.
  - `-s` saves window screenshots to `build/screens/`.
  - `-g` is the guard check: it starts the app with `TEX_SPAWNED_BY` set and expects exit 64.
  - `-a` picks the app binary.
  - It isolates `TEX_SOCKET`/`TEX_LOG`, refuses to start if an app or daemon from this repo is
    already running, kills the process group if more than 3 processes appear, and checks that
    nothing is left afterwards.
- `TEX_UI_DEMO` (for example `"split;type:ls\n;palette:web"`, or `settings:shortcuts` to open a Settings page) scripts UI actions for screenshots
  and smoke tests. It is a dev hook only: never rely on it in product code or ship
  behaviour behind it.

## Updates (Sparkle)
- Sparkle 2 (SwiftPM, pinned in `Package.resolved`). `bundle.sh` copies `Sparkle.framework` from
  the SwiftPM bin dir into `Contents/Frameworks/` and writes the `SU*` Info.plist keys (feed URL,
  EdDSA public key, daily automatic checks). Bundle id: `pt.andresousa.tex`.
- `Updater.swift` starts `SPUStandardUpdaterController` only in a release build running from a
  `.app` with `SUFeedURL`, and never when `TEX_UI_DEMO` or `TEX_NO_UPDATES` is set
  (`safe-run.sh` sets `TEX_NO_UPDATES=1`). Never test updates against the real feed.
- Signing: `CODESIGN_IDENTITY` (default `-`, ad-hoc) is passed to `scripts/codesign.sh`. Releases
  use the self-signed "Tex Release Signing" identity without hardened runtime. Sparkle accepts an
  update only if its signature matches the installed app's, so never change that identity.
- An update replaces Tex.app only; the running texd (and every shell) stays. When texd's version
  differs from `TexVersion`, the menu bar extra says so and offers "Restart texd…".

## Rules
- Never launch the app except through `safe-run.sh`. That excludes `open`, `swift run` and
  running `.build/debug/TexApp` directly. Run it once, never in a loop. Launch only when a
  check really needs the GUI.
- Any change to how the app finds or spawns the daemon (`SpawnGuard.swift`, `Connection.swift`
  launcher code) needs new or updated `SpawnGuardTests` covering it. The guard check
  (`safe-run.sh -g`) must still pass.
- Every change to the protocol models keeps `FixtureTests` green against `protocol/fixtures/`.
  Follow "Changing the protocol" in the root `AGENTS.md`, and never change the Swift side alone.
- Never name a build product, binary or helper `tex`/`Tex`, or anything else that differs from
  another binary only in case.
- The daemon binary comes only from `$TEX_BIN` or `Tex.app/Contents/Helpers/tex`. Never from
  `PATH`, which can be TeX, and never from next to the app executable.
