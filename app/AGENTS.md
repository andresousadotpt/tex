# app/AGENTS.md

SwiftPM package `TexApp`, the AppKit client that becomes `Tex.app`. This file adds to
the root `AGENTS.md` and doesn't repeat it.

## Terms
- **Pane**: one shell, one daemon pane (`pane_id`), one card on screen. Splits divide a
  tab into panes.
- **Tab**: one sidebar row, either a lone pane or every pane of a split layout
  (`PaneGroups.Row`). ⌘T opens a new tab; ⌃⇥/⌃⇧⇥ step through tabs, never
  through the panes of a split. Dragging a row in the sidebar, or ⌃⇧⇞/⌃⇧⇟, reorders tabs;
  dropping one in another session moves it there. The daemon owns the order and each
  pane's session (`move_panes`); a split tab's layout is carried over in `TabMove.swift`.
  Use these words in UI text and comments. Code names and
  shortcut ids (`new-pane`, `next-pane-all`) keep "pane" so saved overrides still work.

## Layout
| Path | What |
|---|---|
| `Package.swift` | Product and target `TexApp` (Swift 5 language mode, macOS 15). It is deliberately **not** named `Tex`/`tex`. |
| `Sources/TexApp/Protocol.swift`, `Connection.swift` | Swift side of `PROTOCOL.md`: models, framing, socket path, daemon launch. |
| `Sources/TexApp/SpawnGuard.swift` | Spawn safety: never spawn our own executable (realpath + inode), once per launch, `TEX_SPAWNED_BY`. |
| `Sources/TexApp/main.swift` | Entry point, plus the dev-only `TEX_UI_DEMO` hook. |
| `Sources/TexApp/*View*.swift`, `MainWindowController.swift`, … | UI. It follows `design/*.png`. |
| `Sources/TexApp/Shortcuts.swift` | Shortcut table (menu commands + terminal text editing), user overrides in UserDefaults `shortcuts.v1`. Defaults follow Rex 1.0.1's keymap. Menu items get their keys from it; add new commands there, not as hard-coded key equivalents. Tab combos (⌃⇥) go through a key monitor because menus can't match them. |
| `Sources/TexApp/SettingsView.swift` | Settings window: texd, General, Appearance (theme, style, text contrast, selection corners, padding, unfocused-pane dimming, active-pane highlight, focus follows mouse, autobalance splits), Terminal (font with weight/spacing/line height/ligatures, Rex-style Cursor section, keyboard), Shortcuts (key recorder), Integrations (agent session hooks, see `AgentResume.swift`), Notifications. |
| `Sources/TexApp/GeneralPrefs.swift` | Settings › General model: "Show app icon" (`general.appIcon`: Dock and menu bar / Dock only / Menu bar only; the old `showMenuBar == false` migrates to Dock only; Menu bar only hides the Dock icon only while no Tex window is open, and there is never neither), "Show a window when Tex opens" (`general.showWindowAtLaunch`), and "Open Tex at login" (`SMAppService.mainApp`, only from a real `.app`, never in tests). Tests: `GeneralPrefsTests`. |
| `Sources/TexApp/AgentResume.swift` | Settings › Integrations (laid out like Rex's): "Integrate with available agents", **on by default** (`integrations.agents`). At launch, `AgentIntegrations.syncAtLaunch()` installs the hook of every supported agent found on this Mac (Claude Code, Codex, opencode: their config dir exists) by running the helper `tex integrations install <agent>` (resolved and checked by `SpawnGuard`, a one-shot command, never a daemon). Turning it off uninstalls. Only a real `.app` edits agent settings, never dev runs, `TEX_UI_DEMO`, tests or `TEX_NO_INTEGRATIONS`, because they share the user's HOME. The daemon does the resuming (PROTOCOL.md "Saving and restoring"). Tests: `AgentIntegrationsTests.swift`. |
| `Sources/TexApp/TerminalAppearance.swift` | Terminal appearance settings model (`TerminalAppearanceSettings`, store `TerminalAppearance`): cursor style/blink/thickness/rounded/smooth movement/force style/shader, typography, minimum contrast, padding, dimming, selection corners. UserDefaults keys follow Rex's names (`terminalCursorStyle`, `isTerminalCursorStyleForced`, `terminal.cursor.shader`, …); the old `cursorBlink == false` migrates to blink Off. Pure geometry, glide, shader-effect and contrast logic lives here; `TerminalView` only draws it, with a display link that runs only while an animation is active. libghostty reports "no DECSCUSR" as `block`, so only `bar`/`underline` count as a program request. Tests: `TerminalAppearanceTests`. |
| `Sources/TexApp/Notifications.swift` | Settings › Notifications (Rex's "Program Activity"): prefs in UserDefaults `notifications.*`; `ActivityDetector` turns `sessions` snapshots into Done/Needs attention/Error/Bell events (bell count, exit, title back to the shell, agent title states); `ActivityPolicy` decides post/sound/badge (only while Tex is in the background); `ActivityNotifier` posts via UserNotifications, sets the Dock badge, and focuses the pane on click. UNUserNotificationCenter is used only from a real `.app` bundle, never in tests or with `TEX_UI_DEMO`; authorization is requested when the user turns the toggle on. Notifications carry the pane label and session name only. Tests: `NotificationTests`. |
| `Sources/TexApp/TerminalPrefs.swift` | Terminal behaviour settings: option key (`terminalOptionKeyBehavior`: composesText/actsAsAlt/leftActsAsAlt/rightActsAsAlt, side from the device bits 0x20/0x40; old `optionKey` migrates), copy on selection, default folder and shell for new sessions/panes (sent as `cwd`/`command`, empty = daemon defaults). Tests: `TerminalPrefsTests`. |
| `Sources/TexApp/PaneBehavior.swift` | Pane behaviour settings (`PaneBehaviorSettings`, store `PaneBehavior`, Rex keys `focusFollowsMouse`, `autobalanceSplits`, `highlightActivePane`, `activePaneHighlightOpacity`) and `LayoutNode.balance()`. Autobalance runs in `SplitContainerView.reload()` when a pane opens or closes; splits with a dragged divider (`LayoutNode.dragged`) keep their ratio. Tests: `PaneBehaviorTests`. |
| `Sources/TexApp/Appearance.swift`, `Theme.swift` | Themes (Rex default, Tex) and interface style (Classic/Glass/Blend), UserDefaults `appearance.theme`/`appearance.style`/`appearance.scheme`. Colour scheme Auto/Light/Dark, as in Rex: `Appearance.active` is the chosen theme or its light variant (Rex → Rex Light, unlisted; Tex has none), and sets the AppKit appearance (never hard-code `.darkAqua`). Themes may define their own terminal selection colours (Rex inverts, like Rex). Blend = Rex's "Blend Theme" tint: translucent window/sidebar, solid panes. Read colours through `Theme`/`Color.tex*`, never hard-coded hex; AppKit views that cache colours adopt `ThemeRefreshing`. The terminal colours go to the daemon with `set_theme`. |
| `Tests/TexAppTests/` | XCTest: `SpawnGuardTests`, `FixtureTests` (decode `protocol/fixtures/`, request shapes), `ShortcutTests`, `FindTests`, `UndoCloseTests`, `LayoutTests`, `TerminalToolsTests`, `NavigationTests`, and more. Run `swift test --package-path app` for the current count. |
| `Sources/TexApp/UndoClose.swift` | ⇧⌘T reopen closed pane/session (`close_pane`/`close_session`/`undo_close`; layout position restore). |
| `Sources/TexApp/FloatingPanes.swift`, `FloatingLayout.swift`, `FloatingPaneView.swift` | ⌥⌘↵ floating panes, minimize capsules, ⌥⇧⌘arrows move pane. |
| `Sources/TexApp/TerminalTools.swift`, `CopyMode.swift`, `QuickLook.swift`, `PathInsert.swift` | ⇧⌘C copy mode (vi keys), ⌘Y Quick Look of paths on screen, ⌃⌘I insert path. |
| `Sources/TexApp/ScreenLinks.swift` | ⌘-click links, as in Rex: holding ⌘ over a pane underlines OSC 8 hyperlinks (`l` on screen runs) and URLs/existing paths found by `LinkScanner` (a URL a TUI broke onto indented rows itself, as Codex does, is joined back: `hardWrapContinuation`; a relative path missing from the pane's folder is looked up in the repo's other git worktrees, `GitWorktrees.swift`, because agents print paths relative to theirs); hovering one shows the pointing hand (cursor rects) and, after about 1.2 s, a white `LinkHoverCard` with the target; ⌘-click opens it on release. `LinkOpener` follows Settings › Terminal › Links (`terminal.links.openApps`: Ask/Always/Never) for links that launch apps (non-web schemes, apps, executables, scripts); web, mail and file links open directly. Tests: `ScreenLinksTests`, `GitWorktreesTests`. |
| `Sources/TexApp/Navigation.swift`, `NavigationModels.swift`, `ActivitySidebar.swift` | ⌘-hold session badges, ⌥⌘[ ] focus history, ⌘. activity sidebar, ⌘P go to pane, ⌥⌘F sidebar filter, ⌥⌘U unread. |
| `Sources/TexApp/FindBar.swift`, `FindAllView.swift` | ⌘F find pill on a pane and the ⇧⌘F Find in All Sessions panel. The daemon does the searching (`find`, `find_all` in `PROTOCOL.md`). |
| `Sources/TexApp/Updater.swift` | Sparkle 2 in-app updates (see "Updates (Sparkle)"). |
| `Sources/TexApp/FullDiskAccess.swift`, `PermissionsOnboarding.swift` | Full Disk Access: status probe (opens, never reads, a TCC-protected file), first-run/revoked onboarding window (UserDefaults `onboarding.fda.v1`, `onboarding.fda.lastStatus`; never with `TEX_UI_DEMO`, in debug builds only with `TEX_FDA_ONBOARDING=1`), and the guided System Settings flow with the floating drag-Tex panel. Tests: `FullDiskAccessTests`. |
| `scripts/bundle.sh` | Builds `build/Tex.app`: the app goes in `Contents/MacOS/Tex`, the CLI in `Contents/Helpers/tex`, Sparkle in `Contents/Frameworks/`. |
| `scripts/codesign.sh` | Signs the bundle inside-out (Sparkle pieces, `Helpers/tex`, app), no `--deep`. `--runtime` adds hardened runtime + timestamp, and `packaging/tex.entitlements` on our own binaries (Developer ID only). |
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
- Settings › General › Updates toggles Sparkle's automatic checks (`automaticallyChecksForUpdates`,
  persisted by Sparkle as UserDefaults `SUEnableAutomaticChecks`) and has "Check Now", which
  becomes an accent "Update Now" (opens Sparkle's window) once a check or a scheduled check
  (`pendingUpdate`) finds a version. Both are disabled when Sparkle isn't running (dev builds). Tests: `UpdaterTests`.
- Scheduled checks use Sparkle's gentle reminders: while a main window is visible, a found update
  becomes `Updater.pendingUpdate` and an `UpdatePill` at the bottom of the pane area ("Update…"
  opens Sparkle's window; × hides it until next launch). With no window, Sparkle alerts as before.
  User-initiated checks always use Sparkle's window.
- Signing: `CODESIGN_IDENTITY` (default `-`, ad-hoc) is passed to `scripts/codesign.sh`. Releases
  use the Developer ID identity with hardened runtime and are notarized (`docs/RELEASING.md`);
  up to 0.13.6 they used the self-signed "Tex Release Signing". Sparkle accepts an update if either the EdDSA key
  or the signing identity still matches the installed app, so never change both in one release.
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
