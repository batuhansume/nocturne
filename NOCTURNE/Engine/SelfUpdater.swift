import Foundation
import AppKit
import Observation

struct SelfUpdateRelease: Equatable, Sendable {
    let version: String
    let releaseNotes: String
    let htmlURL: URL
    let assetDownloadURL: URL?
    let assetName: String?
    let publishedAt: Date?
}

enum SelfUpdateState: Equatable, Sendable {
    case idle
    case checking
    case upToDate
    case available(SelfUpdateRelease)
    case downloading(Double)
    case installing
    case notConfigured
    case failed(String)
}

@MainActor
@Observable
final class SelfUpdater {
    static let shared = SelfUpdater()

    var state: SelfUpdateState = .idle
    var autoCheckSelfUpdates: Bool {
        didSet { UserDefaults.standard.set(autoCheckSelfUpdates, forKey: "nocturne.autoCheckSelfUpdates") }
    }

    var currentVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0.0"
    }

    /// Configured in Info.plist via `NOCTURNEGitHubRepo` (e.g. "username/NOCTURNE").
    var githubRepo: String {
        (Bundle.main.infoDictionary?["NOCTURNEGitHubRepo"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private init() {
        self.autoCheckSelfUpdates = UserDefaults.standard.object(forKey: "nocturne.autoCheckSelfUpdates") as? Bool ?? true
    }

    func checkIfEnabledOnLaunch() async {
        guard autoCheckSelfUpdates else { return }
        await checkForUpdates(silentIfUpToDate: true)
    }

    func checkForUpdates(silentIfUpToDate: Bool = false) async {
        let repo = githubRepo
        guard !repo.isEmpty, !repo.contains("YOUR_USERNAME") else {
            if !silentIfUpToDate {
                state = .notConfigured
            }
            return
        }

        state = .checking

        guard let apiURL = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else {
            state = .failed("Invalid repository configuration.")
            return
        }

        var request = URLRequest(url: apiURL)
        request.timeoutInterval = 12
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("NOCTURNE/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                state = .failed("Could not reach GitHub.")
                return
            }

            if http.statusCode == 404 {
                state = silentIfUpToDate ? .idle : .upToDate
                return
            }

            guard (200...299).contains(http.statusCode),
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tagName = json["tag_name"] as? String
            else {
                state = .failed("GitHub API returned HTTP \(http.statusCode).")
                return
            }

            let latestVersion = VersionComparator.normalize(tagName)
            let notes = (json["body"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let htmlURL = (json["html_url"] as? String).flatMap(URL.init(string:))
                ?? URL(string: "https://github.com/\(repo)/releases")!

            var publishedDate: Date?
            if let pubStr = json["published_at"] as? String {
                publishedDate = ISO8601DateFormatter().date(from: pubStr)
            }

            // Pick .zip first (fastest silent extract), fallback to .dmg
            var chosenURL: URL?
            var chosenName: String?
            if let assets = json["assets"] as? [[String: Any]] {
                let zipAsset = assets.first { a in
                    let n = (a["name"] as? String ?? "").lowercased()
                    return n.hasSuffix(".zip") && n.contains("nocturne")
                } ?? assets.first { ($0["name"] as? String ?? "").lowercased().hasSuffix(".zip") }

                let dmgAsset = assets.first { a in
                    let n = (a["name"] as? String ?? "").lowercased()
                    return n.hasSuffix(".dmg") && n.contains("nocturne")
                } ?? assets.first { ($0["name"] as? String ?? "").lowercased().hasSuffix(".dmg") }

                if let asset = zipAsset ?? dmgAsset,
                   let urlStr = asset["browser_download_url"] as? String,
                   let url = URL(string: urlStr),
                   url.scheme?.lowercased() == "https" {
                    chosenURL = url
                    chosenName = asset["name"] as? String
                }
            }

            if VersionComparator.isNewer(
                candidateVersion: latestVersion,
                candidateBuild: nil,
                thanInstalledVersion: currentVersion,
                installedBuild: nil
            ) {
                state = .available(SelfUpdateRelease(
                    version: latestVersion,
                    releaseNotes: notes,
                    htmlURL: htmlURL,
                    assetDownloadURL: chosenURL,
                    assetName: chosenName,
                    publishedAt: publishedDate
                ))
            } else {
                state = silentIfUpToDate ? .idle : .upToDate
            }
        } catch {
            if !silentIfUpToDate {
                state = .failed(error.localizedDescription)
            } else {
                state = .idle
            }
        }
    }

    func installSelfUpdate(_ release: SelfUpdateRelease) async {
        switch state {
        case .downloading, .installing:
            return
        default:
            break
        }

        guard let downloadURL = release.assetDownloadURL else {
            NSWorkspace.shared.open(release.htmlURL)
            return
        }

        let currentAppURL = Bundle.main.bundleURL
        guard currentAppURL.pathExtension.lowercased() == "app" else {
            NSWorkspace.shared.open(release.htmlURL)
            return
        }

        // Refuse self-replace when running directly from a read-only DMG volume
        let parentDir = currentAppURL.deletingLastPathComponent()
        if !FileManager.default.isWritableFile(atPath: parentDir.path) {
            state = .failed("Move NOCTURNE to /Applications before installing self-updates.")
            return
        }

        state = .downloading(0)

        let fm = FileManager.default
        let stagingRoot = fm.temporaryDirectory.appendingPathComponent("nocturne-selfupdate-\(UUID().uuidString)", isDirectory: true)

        do {
            try fm.createDirectory(at: stagingRoot, withIntermediateDirectories: true)

            // 1. Download release archive with live progress
            let archiveURL = try await Self.downloadArchiveWithProgress(
                from: downloadURL,
                into: stagingRoot,
                preferredName: release.assetName
            ) { [weak self] progress in
                await MainActor.run {
                    self?.state = .downloading(progress)
                }
            }

            state = .installing

            // 2. Unpack, verify, and stage cleanly off the main thread
            let finalStagedApp = try await Task.detached(priority: .userInitiated) {
                try Self.unpackVerifyAndStageSelfBundle(archiveURL: archiveURL, stagingRoot: stagingRoot, currentAppURL: currentAppURL)
            }.value

            // 3. Launch detached swap-and-relaunch script, then quit NOCTURNE cleanly
            let pid = ProcessInfo.processInfo.processIdentifier
            let scriptPath = stagingRoot.appendingPathComponent("relaunch.sh")
            let src = Self.shellEscaped(finalStagedApp.path)
            let dst = Self.shellEscaped(currentAppURL.path)
            let backup = Self.shellEscaped(currentAppURL.path + ".nocturne_prev")
            let tmpRoot = Self.shellEscaped(stagingRoot.path)

            let script = """
            #!/bin/sh
            for i in $(seq 1 40); do
              if ! /bin/kill -0 \(pid) 2>/dev/null; then break; fi
              /bin/sleep 0.2
            done
            /bin/rm -rf \(backup)
            if /bin/mv \(dst) \(backup); then
              if /usr/bin/ditto \(src) \(dst); then
                /usr/bin/xattr -dr com.apple.quarantine \(dst) 2>/dev/null || true
                /bin/rm -rf \(backup)
                /usr/bin/open \(dst)
              else
                /bin/rm -rf \(dst)
                /bin/mv \(backup) \(dst)
              fi
            fi
            /bin/rm -rf \(tmpRoot)
            """
            try script.write(to: scriptPath, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptPath.path)

            let launcher = Process()
            launcher.executableURL = URL(fileURLWithPath: "/bin/sh")
            launcher.arguments = [scriptPath.path]
            try launcher.run()

            NSApp.terminate(nil)
        } catch {
            try? fm.removeItem(at: stagingRoot)
            state = .failed(error.localizedDescription)
        }
    }

    private nonisolated static func downloadArchiveWithProgress(
        from url: URL,
        into directory: URL,
        preferredName: String?,
        onProgress: @escaping @Sendable (Double) async -> Void
    ) async throws -> URL {
        final class Delegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
            let onProgress: @Sendable (Double) async -> Void
            let directory: URL
            let preferredName: String?
            let sourceURL: URL
            let lock = NSLock()
            var continuation: CheckedContinuation<URL, Error>?
            var lastTime = Date.distantPast

            init(directory: URL, preferredName: String?, sourceURL: URL, onProgress: @escaping @Sendable (Double) async -> Void) {
                self.directory = directory
                self.preferredName = preferredName
                self.sourceURL = sourceURL
                self.onProgress = onProgress
            }

            func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
                let now = Date()
                guard now.timeIntervalSince(lastTime) >= 0.1 else { return }
                lastTime = now
                if totalBytesExpectedToWrite > 0 {
                    let p = min(1.0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
                    Task { await onProgress(p) }
                }
            }

            func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
                lock.lock()
                let cont = continuation
                continuation = nil
                lock.unlock()
                guard let cont else { return }

                if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    cont.resume(throwing: UpdaterError.downloadFailed("GitHub returned HTTP \(http.statusCode)."))
                    return
                }
                let name = preferredName ?? downloadTask.response?.suggestedFilename ?? sourceURL.lastPathComponent
                let dest = directory.appendingPathComponent(name.isEmpty ? "NOCTURNE.zip" : name)
                do {
                    try? FileManager.default.removeItem(at: dest)
                    try FileManager.default.moveItem(at: location, to: dest)
                    cont.resume(returning: dest)
                } catch {
                    cont.resume(throwing: error)
                }
            }

            func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
                guard let error else { return }
                lock.lock()
                let cont = continuation
                continuation = nil
                lock.unlock()
                cont?.resume(throwing: error)
            }
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.networkServiceType = .responsiveData
        let del = Delegate(directory: directory, preferredName: preferredName, sourceURL: url, onProgress: onProgress)
        let session = URLSession(configuration: cfg, delegate: del, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        return try await withCheckedThrowingContinuation { cont in
            del.lock.lock()
            del.continuation = cont
            del.lock.unlock()
            session.downloadTask(with: url).resume()
        }
    }

    private nonisolated static func unpackVerifyAndStageSelfBundle(
        archiveURL: URL,
        stagingRoot: URL,
        currentAppURL: URL
    ) throws -> URL {
        let fm = FileManager.default
        let extractDir = stagingRoot.appendingPathComponent("extracted", isDirectory: true)
        try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)

        var mountedDir: URL?
        defer {
            if let m = mountedDir {
                let d = Process()
                d.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
                d.arguments = ["detach", m.path, "-force", "-quiet"]
                try? d.run()
                d.waitUntilExit()
            }
        }

        let ext = archiveURL.pathExtension.lowercased()
        let searchDir: URL

        if ext == "zip" {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            p.arguments = ["-xk", archiveURL.path, extractDir.path]
            try p.run()
            p.waitUntilExit()
            guard p.terminationStatus == 0 else {
                throw UpdaterError.extractFailed("Failed to unpack NOCTURNE zip.")
            }
            searchDir = extractDir
        } else if ext == "dmg" {
            let m = stagingRoot.appendingPathComponent("mount", isDirectory: true)
            try fm.createDirectory(at: m, withIntermediateDirectories: true)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            p.arguments = ["attach", "-nobrowse", "-readonly", "-noverify", "-mountpoint", m.path, archiveURL.path]
            var env = ProcessInfo.processInfo.environment
            env["PAGER"] = "/bin/cat"
            p.environment = env
            try p.run()
            p.waitUntilExit()
            guard p.terminationStatus == 0 else {
                throw UpdaterError.extractFailed("Failed to mount NOCTURNE disk image.")
            }
            mountedDir = m
            searchDir = m
        } else {
            throw UpdaterError.unsupportedArchive(ext)
        }

        // Locate NOCTURNE.app
        guard let enumerator = fm.enumerator(at: searchDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            throw UpdaterError.appBundleNotFound
        }
        var foundApp: URL?
        for case let url as URL in enumerator {
            if url.pathExtension.lowercased() == "app" {
                foundApp = url
                enumerator.skipDescendants()
                break
            }
        }
        guard let candidate = foundApp,
              let inspectedNew = AppScanner.inspectAppBundle(at: candidate)
        else {
            throw UpdaterError.appBundleNotFound
        }

        let expectedID = Bundle.main.bundleIdentifier ?? "com.nocturne.updater"
        guard inspectedNew.bundleIdentifier == expectedID else {
            throw UpdaterError.bundleIdentifierMismatch(expected: expectedID, found: inspectedNew.bundleIdentifier)
        }

        // Verify code signature
        let cs = Process()
        cs.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        cs.arguments = ["--verify", "--deep", "--strict", candidate.path]
        try cs.run()
        cs.waitUntilExit()
        guard cs.terminationStatus == 0 else {
            throw UpdaterError.signatureInvalid("Downloaded NOCTURNE bundle failed signature check.")
        }

        // Verify Developer Team ID matches if current install is Developer ID signed
        let currentSig = AppScanner.inspectCodeSignature(at: currentAppURL)
        if let expectedTeam = currentSig.teamID, !expectedTeam.isEmpty {
            let newTeam = inspectedNew.developerTeamID ?? "unsigned"
            guard newTeam == expectedTeam else {
                throw UpdaterError.teamIDMismatch(expected: expectedTeam, found: newTeam)
            }
        }

        // Always copy cleanly to stagingRoot/NOCTURNE.app off-main-thread before DMG detaches
        let staged = stagingRoot.appendingPathComponent("NOCTURNE.app")
        if candidate.path != staged.path {
            try? fm.removeItem(at: staged)
            let cp = Process()
            cp.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            cp.arguments = [candidate.path, staged.path]
            try cp.run()
            cp.waitUntilExit()
            guard cp.terminationStatus == 0 else {
                throw UpdaterError.installFailed("Could not stage new NOCTURNE bundle.")
            }
        }
        return staged
    }

    private static func shellEscaped(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
