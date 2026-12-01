# FlowSwitch

A tiny menu bar (Mac) and tray (Windows) app that switches a Logitech mouse between
computers when you push the cursor past a screen edge, with a one-click on/off toggle.
It replaces Logi Options+ Flow, which can't be toggled quickly.

It talks to the mouse with Logitech's HID++ protocol and sends only two kinds of
messages: "which channel are you on?" and "switch to channel N". No network, no
accounts, no telemetry.

## Download

Get the latest build from **Releases**:

| File | For |
|---|---|
| `FlowSwitch-<version>-mac.zip` | Mac (Apple silicon, macOS 13+) |
| `FlowSwitch-<version>-windows-x64.exe` | Windows 10/11 (also runs on ARM) |
| `SHA256SUMS.txt` | Hashes to check downloads against |

What changed in each version: [CHANGELOG.md](CHANGELOG.md).

### Installing / updating on Windows

1. Download the `.exe` and check it in PowerShell:
   `Get-FileHash .\FlowSwitch-*-windows-x64.exe` — compare with `SHA256SUMS.txt`.
2. If it matches, remove the "downloaded from the internet" mark so SmartScreen doesn't
   warn: `Unblock-File .\FlowSwitch-*-windows-x64.exe`
3. Quit the running FlowSwitch (tray icon → right-click → Quit), then replace
   `%LOCALAPPDATA%\FlowSwitch\FlowSwitch.exe` with the new file (keep that name) and start it.

### Installing / updating on the Mac

The Mac is the build machine: `mac/build.sh install` installs the same build that is
published. The release zip is for reinstalling elsewhere; it is signed with a local
certificate, not notarized, so macOS asks once via System Settings → Privacy & Security →
Open Anyway. Input Monitoring permission is required (System Settings → Privacy &
Security → Input Monitoring).

## Building

- Mac app: `mac/build.sh` (or `mac/build.sh install`). Needs Xcode command line tools.
- Windows app (cross-compiled on the Mac): `windows/build.sh`. Needs `brew install mingw-w64`.

## Releasing

1. Add a `## [x.y.z] - YYYY-MM-DD` section to `CHANGELOG.md` (move items out of Unreleased).
2. Commit everything, then run `./release.sh x.y.z`.

The script checks the repo's pinned GitHub account, stamps the version into both apps,
builds them, commits and tags `vx.y.z`, pushes, and publishes a GitHub release with the
changelog section as notes plus the Mac zip, Windows exe and `SHA256SUMS.txt`.

## Layout

```
mac/       Swift menu bar app (Sources/, build.sh, icon/)
windows/   C tray app (src/, build.sh, icons/)
spike/     The original HID++ probe used to prove the approach
```
