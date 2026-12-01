# Changelog

All notable changes to FlowSwitch. Versions follow [Semantic Versioning](https://semver.org).
Each release on GitHub uses the matching section below as its notes.

## [Unreleased]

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
