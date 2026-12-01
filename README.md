# FlowSwitch

A tiny menu bar (Mac) and tray (Windows) app that switches a Logitech mouse between
computers when you push the cursor past a screen edge, with a one-click on/off toggle.
It replaces Logi Options+ Flow, which can't be toggled quickly.

It talks to the mouse with Logitech's HID++ protocol and sends only two kinds of
messages: "which channel are you on?" and "switch to channel N". No accounts, no
telemetry, and no network use except when you click **Check for updates…**.

## Download

Get the latest build from **Releases**:

| File | For |
|---|---|
| `FlowSwitch-<version>-mac.dmg` | Mac (Apple silicon, macOS 13+) |
| `FlowSwitch-<version>-windows-x64.exe` | Windows 10/11 (also runs on ARM) |
| `SHA256SUMS.txt` | Hashes to check downloads against |

What changed in each version: [CHANGELOG.md](CHANGELOG.md).

### Updating

Use **Check for updates…** in the app's menu (right-click the menu bar / tray icon).
It shows what's new, then downloads the update, checks its SHA-256 against
`SHA256SUMS.txt` (and on the Mac, that it's signed with the same certificate), replaces
the app and restarts it. Settings are kept.

### First install on Windows

1. Download the `.exe` and check it in PowerShell:
   `Get-FileHash .\FlowSwitch-*-windows-x64.exe` — compare with `SHA256SUMS.txt`.
2. If it matches: `Unblock-File .\FlowSwitch-*-windows-x64.exe` (so SmartScreen doesn't warn).
3. Move it to `%LOCALAPPDATA%\FlowSwitch\FlowSwitch.exe` and run it. It turns on
   Launch at login the first time.

### First install on the Mac

Open the `.dmg` and drag FlowSwitch to Applications. It is signed with a local
certificate, not notarized by Apple, so the first launch needs System Settings →
Privacy & Security → Open Anyway. Then allow Input Monitoring when asked.
(On the build Mac, `mac/build.sh install` installs the same build directly.)

## Building

- Mac app: `mac/build.sh` (or `mac/build.sh install`). Needs Xcode command line tools.
- Windows app (cross-compiled on the Mac): `windows/build.sh`. Needs `brew install mingw-w64`.

## Releasing

1. Add a `## [x.y.z] - YYYY-MM-DD` section to `CHANGELOG.md` (move items out of Unreleased).
2. Commit everything, then run `./release.sh x.y.z`.

The script checks the repo's pinned GitHub account, stamps the version into both apps,
builds them, commits and tags `vx.y.z`, pushes, and publishes a GitHub release with the
changelog section as notes plus the Mac DMG, Windows exe and `SHA256SUMS.txt`.

## Layout

```
mac/       Swift menu bar app (Sources/, build.sh, icon/)
windows/   C tray app (src/, build.sh, icons/)
spike/     The original HID++ probe used to prove the approach
```
