import AppKit
import CryptoKit
import Security

/// "Check for updates…": contacts GitHub only when the user asks.
/// An update is installed only if
///   1. the DMG's SHA-256 matches SHA256SUMS.txt from the same release, and
///   2. the app inside is signed with the same certificate as the running copy
///      (its designated requirement), so nobody else's build can replace it.
enum Updater {
    static let repo = "suhasrao24/FlowSwitch"

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }

    struct Release {
        let version: String
        let notes: String
        let page: URL
        let dmgName: String
        let dmgURL: URL
        let sumsURL: URL
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    // MARK: - GitHub

    static func fetchLatest() async throws -> Release {
        // The query string makes GitHub's cache return the current answer, not one up to a minute old.
        let api = URL(string: "https://api.github.com/repos/\(repo)/releases/latest?t=\(Int(Date().timeIntervalSince1970))")!
        var req = URLRequest(url: api, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("FlowSwitch-updater", forHTTPHeaderField: "User-Agent")
        req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        let (data, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw Failure("GitHub answered with status \(status).") }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String,
              let page = (json["html_url"] as? String).flatMap(URL.init(string:)),
              let assets = json["assets"] as? [[String: Any]] else {
            throw Failure("The release information from GitHub was not in the expected format.")
        }
        func asset(_ match: (String) -> Bool) -> (String, URL)? {
            for a in assets {
                if let name = a["name"] as? String, match(name),
                   let s = a["browser_download_url"] as? String, let url = URL(string: s) { return (name, url) }
            }
            return nil
        }
        guard let dmg = asset({ $0.hasSuffix("-mac.dmg") }), let sums = asset({ $0 == "SHA256SUMS.txt" }) else {
            throw Failure("The latest release (\(tag)) has no Mac download.")
        }
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        return Release(version: version, notes: json["body"] as? String ?? "", page: page,
                       dmgName: dmg.0, dmgURL: dmg.1, sumsURL: sums.1)
    }

    static func isNewer(_ a: String, than b: String) -> Bool {
        let pa = a.split(separator: ".").map { Int($0) ?? 0 }, pb = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0, y = i < pb.count ? pb[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    // MARK: - Download, verify, stage

    /// Downloads and verifies the release; returns the verified app copied to a temporary folder.
    static func prepare(_ r: Release) async throws -> URL {
        let (dmgData, _) = try await URLSession.shared.data(from: r.dmgURL)
        let (sumsData, _) = try await URLSession.shared.data(from: r.sumsURL)

        let sums = String(decoding: sumsData, as: UTF8.self)
        guard let line = sums.split(separator: "\n").first(where: { $0.hasSuffix(" " + r.dmgName) }),
              let expected = line.split(separator: " ").first.map({ $0.lowercased() }) else {
            throw Failure("SHA256SUMS.txt does not list \(r.dmgName).")
        }
        let actual = SHA256.hash(data: dmgData).map { String(format: "%02x", $0) }.joined()
        guard actual == expected else { throw Failure("The download is corrupted or was altered (hash mismatch). Nothing was changed.") }

        let work = FileManager.default.temporaryDirectory.appendingPathComponent("FlowSwitch-update-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let dmgFile = work.appendingPathComponent(r.dmgName)
        try dmgData.write(to: dmgFile)
        let mount = work.appendingPathComponent("mnt")
        try run("/usr/bin/hdiutil", ["attach", dmgFile.path, "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path])
        defer { _ = try? run("/usr/bin/hdiutil", ["detach", mount.path, "-force"]) }

        let staged = work.appendingPathComponent("FlowSwitch.app")
        try FileManager.default.copyItem(at: mount.appendingPathComponent("FlowSwitch.app"), to: staged)
        try verifySameSigner(staged)
        return staged
    }

    /// The new app must satisfy the running app's designated requirement (same identifier + certificate).
    static func verifySameSigner(_ app: URL) throws {
        var me: SecCode?
        var myStatic: SecStaticCode?
        var requirement: SecRequirement?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me,
              SecCodeCopyStaticCode(me, [], &myStatic) == errSecSuccess, let myStatic,
              SecCodeCopyDesignatedRequirement(myStatic, [], &requirement) == errSecSuccess, let requirement else {
            throw Failure("Couldn't read this app's own signature.")
        }
        var other: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &other) == errSecSuccess, let other else {
            throw Failure("Couldn't read the downloaded app's signature.")
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        guard SecStaticCodeCheckValidity(other, flags, requirement) == errSecSuccess else {
            throw Failure("The downloaded app is not signed with this Mac's FlowSwitch certificate. Nothing was changed.")
        }
    }

    // MARK: - Install

    static func install(_ staged: URL) throws {
        _ = try FileManager.default.replaceItemAt(Bundle.main.bundleURL, withItemAt: staged)
    }

    /// Starts the (new) app from its normal location once this process has quit.
    static func relaunch() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", Bundle.main.bundlePath]
        try? p.run()
        NSApp.terminate(nil)
    }

    @discardableResult
    private static func run(_ tool: String, _ args: [String]) throws -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw Failure("\(URL(fileURLWithPath: tool).lastPathComponent) failed (\(p.terminationStatus)).") }
        return p.terminationStatus
    }

    /// Turns the release notes' Markdown into plain text for an alert:
    /// "### Added" -> "Added:", "- item" -> "• item", wrapped lines joined, ** and ` removed.
    static func plainNotes(_ markdown: String) -> String {
        var out: [String] = []
        for raw in markdown.replacingOccurrences(of: "\r", with: "").components(separatedBy: "\n") {
            let indent = raw.prefix { $0 == " " }.count
            var t = raw.trimmingCharacters(in: .whitespaces)
            if t.isEmpty {
                if let last = out.last, !last.isEmpty { out.append("") }
                continue
            }
            t = t.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
            if t.hasPrefix("#") {
                if let last = out.last, !last.isEmpty { out.append("") }
                out.append(t.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces) + ":")
            } else if t.hasPrefix("- ") || t.hasPrefix("* ") {
                out.append((indent >= 2 ? "    " : "") + "• " + t.dropFirst(2))
            } else if indent >= 2, let last = out.last, !last.isEmpty {
                out[out.count - 1] = last + " " + t            // continuation of a wrapped line
            } else {
                out.append(t)
            }
        }
        return out.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
