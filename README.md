# FlowSwitch

A tiny menu bar (Mac) and tray (Windows) app that switches a Logitech mouse between
computers when you push the cursor past a screen edge, with a one-click on/off toggle.
It's an independent alternative to the Flow feature in Logitech's Options+ app, which
can't be turned on and off quickly. **FlowSwitch is not made by, affiliated with, or
endorsed by Logitech** (see [Trademarks and disclaimer](#trademarks-and-disclaimer)).

It talks to the mouse with Logitech's HID++ protocol. Apart from read-only questions
("what device are you?", "which channel are you on?"), the only thing it ever sends is
"switch to channel N". No accounts, no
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

1. Download the `.exe` from Releases.
2. Press **Win + R**, type `%LOCALAPPDATA%` and press Enter. Make a folder called
   `FlowSwitch` and move the file into it.
3. Double-click it. The first time, Windows may say "Windows protected your PC" because the
   app isn't signed by a known publisher: click **More info → Run anyway**.
4. Look for the mouse icon in the tray (it may be under the **^** arrow). It turns on
   Launch at login by itself, and later versions install from **Check for updates…**.

Optional: to check the download is genuine, run `Get-FileHash` on it in PowerShell and
compare the result with `SHA256SUMS.txt`.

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

## Trademarks and disclaimer

FlowSwitch is an independent, unofficial project. It is not made by, affiliated with,
sponsored by or endorsed by Logitech. Logitech, Logi, Options+, Flow, Lift, Bolt and
Unifying are trademarks of Logitech and are used here only to describe which devices and
features FlowSwitch works with. FlowSwitch contains no Logitech code, firmware or artwork.

FlowSwitch is provided as is, without warranty of any kind, and you use it at your own
risk. See [LICENSE](LICENSE).

## License

[MIT](LICENSE): you can use, change and share the code freely, as long as the licence
notice stays with it.
