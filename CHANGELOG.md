# Changelog

All notable changes to FlowSwitch. Versions follow [Semantic Versioning](https://semver.org).
Each release on GitHub uses the matching section below as its notes.

## [Unreleased]

## [0.2.2] - 2026-12-01

### Changed
- New off icon: a large, centred mouse that's easy to see. Turning switching on adds the
  dotted trail and cursor.
- Windows: the tray icon is in FlowSwitch's colours (teal to violet) when on, and solid
  white or black when off (it used to be dimmed grey).

### Fixed
- Check for updates… could say "up to date" for about a minute after a new release,
  because GitHub served a cached answer. It now always asks for the current one.
- The update prompt shows the release notes as tidy plain text (headings, bullets)
  instead of raw Markdown symbols.

## [0.2.1] - 2026-12-01

### Added
- Both apps now also find the mouse through a Logitech USB receiver (Bolt / Unifying),
  on whichever computer it's plugged into. The status line says "(USB receiver)".
  On a receiver with several devices, only a mouse is used (keyboards are skipped).

### Fixed
- Mac: the right-click menu was slow to highlight items on hover (the edge watcher now
  pauses while the menu is open).
- Windows: when the mouse arrives from the other computer, the cursor no longer shoots
  across the screen. The movement made during the ~1 s Bluetooth reconnect arrives all
  at once; the cursor is now held on the edge it came in through for a quarter second.
- Windows: edge switching could stop working after the PC had been up for about 25 days.

## [0.2.0] - 2026-12-01

### Added
- **Check for updates…** in the menu (Mac) and tray menu (Windows). When clicked, it
  asks GitHub for the latest release, shows its notes, and on confirmation downloads it,
  verifies its SHA-256 against `SHA256SUMS.txt`, replaces the app and restarts it.
  The network is used only when you click it.
  - Mac: also requires the new app to be signed with the same certificate as the
    installed one.
  - Windows: the previous version is kept as `FlowSwitch.exe.old` until the new one
    starts, and restored if writing the new one fails.
- The menus show the installed version.
- Mac download is now a disk image (`.dmg`): open it and drag FlowSwitch to Applications.

### Changed
- The repository is public, so updates and downloads work without signing in to GitHub.

## [0.1.0] - 2026-12-01

First release: an on/off toggle for cross-computer mouse switching with a Logitech Lift,
replacing Logi Options+ Flow.

### Mac (menu bar app)
- Pushing the cursor past the chosen screen edge sends the mouse to another Easy-Switch
  channel (default: bottom edge → channel 1).
- Left-click the menu bar icon to turn switching on or off; right-click for options:
  target channel, screen edge, edge resistance (off / light / firm), launch at login.
- Starts with switching **off** at every launch; launches at login.
- Mouse-with-trail icon in the menu bar (trail shown when on), matching app icon.
- Event-driven, ~10 MB memory, 0% CPU when idle. No network.

### Windows (tray app)
- Same behaviour as the Mac app (default: top edge → channel 3), single ~160 KB `.exe`.
- Reads mouse movement through Raw Input (cannot block or change input); ignores the
  touchpad, so only the Logitech mouse can trigger a switch.
- No admin rights, no installer, no network; settings stored under `HKCU\Software\FlowSwitch`.
- Reconnects to the mouse automatically after it arrives from the other computer
  (retries, and any movement from the mouse triggers a reconnect).
- Tray icons follow the light/dark taskbar theme.
