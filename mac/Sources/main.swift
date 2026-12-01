import AppKit

// Test modes (no UI):
//   --update-dry-run   download + verify the latest release, install nothing
//   --update-install   download + verify + replace this copy of the app (no relaunch)
let testInstall = CommandLine.arguments.contains("--update-install")
if testInstall || CommandLine.arguments.contains("--update-dry-run") {
    Task {
        do {
            let r = try await Updater.fetchLatest()
            print("latest: \(r.version) (running: \(Updater.currentVersion), newer: \(Updater.isNewer(r.version, than: Updater.currentVersion)))")
            let staged = try await Updater.prepare(r)
            print("verified hash and signer; staged at \(staged.path)")
            if testInstall {
                try Updater.install(staged)
                print("installed over \(Bundle.main.bundlePath)")
            }
            try? FileManager.default.removeItem(at: staged.deletingLastPathComponent())
            exit(0)
        } catch {
            print("FAILED: \(error.localizedDescription)")
            exit(1)
        }
    }
    RunLoop.main.run()
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)   // menu bar only, no Dock icon
app.run()
