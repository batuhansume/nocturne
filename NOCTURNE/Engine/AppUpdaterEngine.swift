import Foundation
import AppKit
import CryptoKit
import Darwin

enum UpdaterError: LocalizedError {
    case missingDownloadURL
    case downloadFailed(String)
    case checksumMismatch
    case unsupportedArchive(String)
    case extractFailed(String)
    case appBundleNotFound
    case bundleIdentifierMismatch(expected: String, found: String)
    case signatureInvalid(String)
    case teamIDMismatch(expected: String, found: String)
    case appStillRunning(String)
    case installFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingDownloadURL:
            return "No direct download URL available."
        case .downloadFailed(let msg):
            return "Download failed: \(msg)"
        case .checksumMismatch:
            return "SHA-256 verification failed. Update aborted for your safety."
        case .unsupportedArchive(let ext):
            return "Unsupported package format (.\(ext))."
        case .extractFailed(let msg):
            return "Could not unpack archive: \(msg)"
        case .appBundleNotFound:
            return "No .app bundle was found inside the downloaded package."
        case .bundleIdentifierMismatch(let expected, let found):
            return "Bundle ID mismatch (\(found) ≠ \(expected)). Update blocked."
        case .signatureInvalid(let msg):
            return "Code signature verification failed: \(msg)"
        case .teamIDMismatch(let expected, let found):
            return "Developer Team ID mismatch (\(found) ≠ \(expected)). Update blocked."
        case .appStillRunning(let name):
            return "Please save your work and quit \(name), then try updating again."
        case .installFailed(let msg):
            return "Install failed: \(msg)"
        }
    }
}

struct AppUpdaterEngine {
    typealias PhaseHandler = @Sendable (AppUpdatePhase) async -> Void

    private enum ArchiveKind {
        case zip
        case dmg
        case tar
        case pkg
        case unknown(String)
    }

    static func performUpdate(
        for app: ManagedApp,
        info: UpdateInfo,
        relaunchIfRunning: Bool,
        moveReplacedToTrash: Bool,
        onPhase: @escaping PhaseHandler
    ) async throws -> String {
        guard let downloadURL = info.downloadURL,
              let scheme = downloadURL.scheme?.lowercased(),
              scheme == "https" || scheme == "http"
        else {
            throw UpdaterError.missingDownloadURL
        }

        try Task.checkCancellation()

        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("nocturne-update-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        // 1. Accelerated download (multi-segment parallel HTTP Range when supported) with live MB/s speed
        await onPhase(.downloading(progress: 0, bytesReceived: 0, totalBytes: info.fileSizeBytes ?? 0, bytesPerSecond: 0))
        let downloadedFile = try await downloadAccelerated(
            from: downloadURL,
            into: workDir,
            expectedBytes: info.fileSizeBytes ?? 0,
            onPhase: onPhase
        )

        try Task.checkCancellation()

        // 2. Verify SHA-256 if provided by Cask catalog
        await onPhase(.verifying)
        if let expectedSHA = info.sha256?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           expectedSHA.count == 64,
           expectedSHA != "no_check" {
            let actualSHA = try await Task.detached(priority: .userInitiated) {
                try sha256Hex(of: downloadedFile)
            }.value
            if actualSHA != expectedSHA {
                throw UpdaterError.checksumMismatch
            }
        }

        try Task.checkCancellation()

        let archiveKind = detectArchiveKind(for: downloadedFile, hintIsPkg: info.isInstallerPkg)

        // Handle .pkg installers cleanly via native macOS Installer
        if case .pkg = archiveKind {
            let pkgName = downloadedFile.pathExtension.lowercased() == "pkg"
                ? downloadedFile.lastPathComponent
                : "\(app.name)-\(info.latestVersion).pkg"
            let pkgCopy = fm.temporaryDirectory.appendingPathComponent(pkgName)
            try? fm.removeItem(at: pkgCopy)
            try fm.copyItem(at: downloadedFile, to: pkgCopy)
            _ = await MainActor.run {
                NSWorkspace.shared.open(pkgCopy)
            }
            return info.latestVersion
        }

        // 3. Unpack archive (.zip, .dmg, .tar.*)
        await onPhase(.extracting)
        let extractDir = workDir.appendingPathComponent("extracted", isDirectory: true)
        try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)

        var mountedVolumeURL: URL?
        defer {
            if let vol = mountedVolumeURL {
                _ = try? runProcessSync("/usr/bin/hdiutil", arguments: ["detach", vol.path, "-quiet"])
                if fm.fileExists(atPath: vol.path) {
                    _ = try? runProcessSync("/usr/bin/hdiutil", arguments: ["detach", vol.path, "-force", "-quiet"])
                }
            }
        }

        let searchRoot: URL
        switch archiveKind {
        case .zip:
            let res = try await runProcessAsync("/usr/bin/ditto", arguments: ["-xk", downloadedFile.path, extractDir.path])
            guard res.exitCode == 0 else {
                throw UpdaterError.extractFailed(res.stderr.isEmpty ? "ditto failed" : res.stderr)
            }
            searchRoot = extractDir
        case .dmg:
            let mountDir = workDir.appendingPathComponent("mount", isDirectory: true)
            try fm.createDirectory(at: mountDir, withIntermediateDirectories: true)
            let res = try await runProcessAsync(
                "/usr/bin/hdiutil",
                arguments: ["attach", "-nobrowse", "-readonly", "-noverify", "-mountpoint", mountDir.path, downloadedFile.path],
                stdin: "Y\n",
                extraEnvironment: ["PAGER": "/bin/cat"]
            )
            guard res.exitCode == 0 else {
                throw UpdaterError.extractFailed(res.stderr.isEmpty ? "Failed to mount disk image" : res.stderr)
            }
            mountedVolumeURL = mountDir
            searchRoot = mountDir
        case .tar:
            let res = try await runProcessAsync("/usr/bin/tar", arguments: ["-xf", downloadedFile.path, "-C", extractDir.path])
            guard res.exitCode == 0 else {
                throw UpdaterError.extractFailed(res.stderr.isEmpty ? "tar extraction failed" : res.stderr)
            }
            searchRoot = extractDir
        case .pkg:
            searchRoot = extractDir
        case .unknown(let ext):
            throw UpdaterError.unsupportedArchive(ext)
        }

        try Task.checkCancellation()

        // 4. Locate .app bundle inside extracted content
        guard let candidateApp = findAppBundle(in: searchRoot, matching: app) else {
            throw UpdaterError.appBundleNotFound
        }

        // 5. Verify bundle ID, code signature, and Developer Team ID
        await onPhase(.verifying)
        guard let inspectedNew = AppScanner.inspectAppBundle(at: candidateApp) else {
            throw UpdaterError.appBundleNotFound
        }

        if inspectedNew.bundleIdentifier != app.bundleIdentifier {
            throw UpdaterError.bundleIdentifierMismatch(expected: app.bundleIdentifier, found: inspectedNew.bundleIdentifier)
        }

        // Verify macOS code signature asynchronously
        let csRes = try await runProcessAsync("/usr/bin/codesign", arguments: ["--verify", "--deep", "--strict", candidateApp.path])
        if csRes.exitCode != 0 {
            // Some Electron/helper-heavy apps fail --deep on nested scripts; retry strict top-level check
            let fallbackRes = try await runProcessAsync("/usr/bin/codesign", arguments: ["--verify", "--strict", candidateApp.path])
            if fallbackRes.exitCode != 0 {
                throw UpdaterError.signatureInvalid(fallbackRes.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }

        // Match Developer Team ID when installed app is Apple Developer signed
        if let expectedTeam = app.developerTeamID, !expectedTeam.isEmpty {
            let foundTeam = inspectedNew.developerTeamID ?? "unsigned"
            if foundTeam != expectedTeam {
                throw UpdaterError.teamIDMismatch(expected: expectedTeam, found: foundTeam)
            }
        }

        try Task.checkCancellation()

        // 6. Gracefully quit running instance if open (abort cleanly if user cancels/blocks quit)
        await onPhase(.installing)
        let termination = await terminateRunningAppIfNeeded(bundleID: app.bundleIdentifier)
        if termination.stillRunning {
            throw UpdaterError.appStillRunning(app.name)
        }

        // 7. Atomic install with Trash & automatic rollback protection
        try await installAtomically(
            newAppURL: candidateApp,
            targetAppURL: app.path,
            moveReplacedToTrash: moveReplacedToTrash
        )

        // 8. Notify LaunchServices & relaunch if it was running
        await MainActor.run {
            NSWorkspace.shared.noteFileSystemChanged(app.path.path)
            if termination.wasRunning && relaunchIfRunning {
                let config = NSWorkspace.OpenConfiguration()
                config.activates = false
                NSWorkspace.shared.openApplication(at: app.path, configuration: config)
            }
        }

        return inspectedNew.installedVersion
    }

    // MARK: - Extension + Magic-Byte Archive Detection

    private static func detectArchiveKind(for fileURL: URL, hintIsPkg: Bool) -> ArchiveKind {
        if hintIsPkg { return .pkg }

        let ext = fileURL.pathExtension.lowercased()
        let lowerName = fileURL.lastPathComponent.lowercased()

        if ext == "pkg" || ext == "mpkg" { return .pkg }
        if ext == "zip" { return .zip }
        if ext == "dmg" { return .dmg }
        if lowerName.hasSuffix(".tar.gz") || lowerName.hasSuffix(".tgz")
            || lowerName.hasSuffix(".tar.xz") || lowerName.hasSuffix(".txz")
            || lowerName.hasSuffix(".tar.bz2") || lowerName.hasSuffix(".tbz2")
            || lowerName.hasSuffix(".tbz") || ext == "tar" {
            return .tar
        }

        // Fallback: inspect magic bytes (handles extensionless redirect downloads cleanly)
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else {
            return .unknown(ext.isEmpty ? "unknown" : ext)
        }
        defer { try? handle.close() }

        if let head = try? handle.read(upToCount: 8), head.count >= 4 {
            let bytes = [UInt8](head)
            // ZIP: PK\x03\x04
            if bytes[0] == 0x50 && bytes[1] == 0x4B && bytes[2] == 0x03 && bytes[3] == 0x04 {
                return .zip
            }
            // XAR (.pkg): "xar!"
            if bytes[0] == 0x78 && bytes[1] == 0x61 && bytes[2] == 0x72 && bytes[3] == 0x21 {
                return .pkg
            }
            // GZIP (.tar.gz)
            if bytes[0] == 0x1F && bytes[1] == 0x8B {
                return .tar
            }
            // XZ (.tar.xz)
            if head.count >= 6 && bytes[0] == 0xFD && bytes[1] == 0x37 && bytes[2] == 0x7A && bytes[3] == 0x58 && bytes[4] == 0x5A {
                return .tar
            }
            // BZIP2 (.tar.bz2): "BZh"
            if bytes[0] == 0x42 && bytes[1] == 0x5A && bytes[2] == 0x68 {
                return .tar
            }
        }

        // UDIF DMG trailer: "koly" at EOF - 512
        if let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
           let size = attrs[.size] as? UInt64, size >= 512 {
            try? handle.seek(toOffset: size - 512)
            if let trailer = try? handle.read(upToCount: 4),
               String(data: trailer, encoding: .ascii) == "koly" {
                return .dmg
            }
        }

        return .unknown(ext.isEmpty ? "unknown" : ext)
    }

    // MARK: - Accelerated Multi-Segment Parallel Downloader + Single-Stream Fallback

    private struct RangeProbeResult: Sendable {
        let finalURL: URL
        let suggestedFilename: String
        let contentLength: Int64
        let supportsRanges: Bool
    }

    private static func makeFastSessionConfiguration() -> URLSessionConfiguration {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpMaximumConnectionsPerHost = 12
        cfg.networkServiceType = .responsiveData
        cfg.waitsForConnectivity = true
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 900
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        return cfg
    }

    private static func probeDownload(url: URL) async -> RangeProbeResult? {
        // Probe with GET + Range: bytes=0-0 (1 single byte) rather than HEAD.
        // Pre-signed S3 / Azure Blob / GCS / GitHub Release URLs often reject HEAD with 403
        // or omit Accept-Ranges on HEAD, while 1-byte Range GET succeeds and proves 206 support.
        let session = URLSession(configuration: makeFastSessionConfiguration())
        defer { session.finishTasksAndInvalidate() }

        var rangeReq = URLRequest(url: url)
        rangeReq.httpMethod = "GET"
        rangeReq.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        rangeReq.timeoutInterval = 10

        if let (_, resp) = try? await session.data(for: rangeReq),
           let http = resp as? HTTPURLResponse {
            let finalURL = http.url ?? url
            let filename = resolveDownloadFilename(http: http, originalURL: url)

            if http.statusCode == 206,
               let contentRange = http.value(forHTTPHeaderField: "Content-Range"),
               let totalStr = contentRange.split(separator: "/").last,
               let total = Int64(totalStr), total > 0 {
                return RangeProbeResult(
                    finalURL: finalURL,
                    suggestedFilename: filename,
                    contentLength: total,
                    supportsRanges: true
                )
            }

            if (200...299).contains(http.statusCode) {
                let acceptRanges = (http.value(forHTTPHeaderField: "Accept-Ranges") ?? "").lowercased()
                let total = Int64(http.value(forHTTPHeaderField: "Content-Length") ?? "") ?? http.expectedContentLength
                if total > 0 {
                    return RangeProbeResult(
                        finalURL: finalURL,
                        suggestedFilename: filename,
                        contentLength: total,
                        supportsRanges: acceptRanges.contains("bytes")
                    )
                }
            }
        }
        return nil
    }

    private static func resolveDownloadFilename(http: HTTPURLResponse, originalURL: URL) -> String {
        let rawSuggested = http.suggestedFilename ?? ""
        let origName = originalURL.lastPathComponent
        if !rawSuggested.isEmpty && !rawSuggested.hasPrefix("Unknown") && rawSuggested.contains(".") {
            return rawSuggested
        }
        if !origName.isEmpty && origName.contains(".") {
            return origName
        }
        return rawSuggested.isEmpty ? "update.bin" : rawSuggested
    }

    private static func downloadAccelerated(
        from url: URL,
        into directory: URL,
        expectedBytes: Int64,
        onPhase: @escaping PhaseHandler
    ) async throws -> URL {
        // Use Dynamic Work-Stealing Chunk Pool (4 MB blocks across 8-12 independent TCP sessions)
        // for files >= 4 MB whenever the CDN honors 206 Partial Content.
        if let probe = await probeDownload(url: url),
           probe.supportsRanges,
           probe.contentLength >= 4 * 1024 * 1024 {
            let destination = directory.appendingPathComponent(probe.suggestedFilename)
            let workerCount = probe.contentLength >= 24 * 1024 * 1024 ? 12 : 8
            do {
                return try await downloadDynamicChunks(
                    from: probe.finalURL,
                    to: destination,
                    totalBytes: probe.contentLength,
                    workers: workerCount,
                    onPhase: onPhase
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Seamless fallback to single-stream download if CDN drops range sessions
                try? FileManager.default.removeItem(at: destination)
            }
        }

        return try await downloadSingleStream(
            from: url,
            into: directory,
            expectedBytes: expectedBytes,
            onPhase: onPhase
        )
    }

    private static func downloadDynamicChunks(
        from url: URL,
        to destination: URL,
        totalBytes: Int64,
        workers: Int,
        onPhase: @escaping PhaseHandler
    ) async throws -> URL {
        // Pre-allocate destination file cleanly for lock-free parallel pwrite()
        let fd = Darwin.open(destination.path, O_CREAT | O_RDWR | O_TRUNC, 0o644)
        guard fd >= 0 else {
            throw UpdaterError.downloadFailed("Could not create temporary download file.")
        }
        if Darwin.ftruncate(fd, off_t(totalBytes)) != 0 {
            Darwin.close(fd)
            throw UpdaterError.downloadFailed("Insufficient disk space for download.")
        }
        defer { Darwin.close(fd) }

        // Build 4 MB work-stealing blocks so fast connections never wait on a slow tail segment
        let blockSize: Int64 = 4 * 1024 * 1024
        var blocks: [(Int64, Int64)] = []
        var cursor: Int64 = 0
        while cursor < totalBytes {
            let end = min(totalBytes - 1, cursor + blockSize - 1)
            blocks.append((cursor, end))
            cursor = end + 1
        }

        let queue = ChunkWorkQueue(blocks: blocks)
        let tracker = MultiSegmentProgressTracker(totalBytes: totalBytes, onPhase: onPhase)
        let sessionPool = SessionPoolBox()
        let activeWorkers = min(workers, blocks.count)

        try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: Void.self) { group in
                for _ in 0..<activeWorkers {
                    group.addTask {
                        // Each worker owns its OWN independent ephemeral URLSession so macOS opens
                        // separate TCP sockets instead of multiplexing HTTP/2 onto one throttled socket.
                        let delegate = MultiSegmentSessionDelegate(fd: fd, tracker: tracker)
                        let session = URLSession(configuration: makeFastSessionConfiguration(), delegate: delegate, delegateQueue: nil)
                        sessionPool.add(session)
                        defer { session.finishTasksAndInvalidate() }

                        while let (start, end) = queue.next() {
                            try Task.checkCancellation()
                            let expectedLen = end - start + 1
                            var attempt = 0
                            var lastError: Error?

                            while attempt < 3 {
                                attempt += 1
                                let beforeWritten = delegate.bytesWrittenSnapshot()
                                do {
                                    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                                        var req = URLRequest(url: url)
                                        req.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
                                        req.timeoutInterval = 25
                                        let task = session.dataTask(with: req)
                                        delegate.register(taskID: task.taskIdentifier, startOffset: start, expectedLength: expectedLen, continuation: continuation)
                                        task.resume()
                                    }
                                    lastError = nil
                                    break
                                } catch is CancellationError {
                                    throw CancellationError()
                                } catch {
                                    lastError = error
                                    // Roll back partial bytes counted for the failed attempt
                                    let wasted = delegate.bytesWrittenSnapshot() - beforeWritten
                                    if wasted > 0 { tracker.subtractBytes(wasted) }
                                    if attempt < 3 {
                                        try? await Task.sleep(for: .milliseconds(250 * attempt))
                                    }
                                }
                            }
                            if let lastError {
                                throw lastError
                            }
                        }
                    }
                }
                try await group.waitForAll()
            }
        } onCancel: {
            sessionPool.cancelAll()
        }

        await onPhase(.downloading(progress: 1.0, bytesReceived: totalBytes, totalBytes: totalBytes, bytesPerSecond: tracker.currentSpeed))
        return destination
    }

    private static func downloadSingleStream(
        from url: URL,
        into directory: URL,
        expectedBytes: Int64,
        onPhase: @escaping PhaseHandler
    ) async throws -> URL {
        let delegate = ProgressDownloadDelegate(expectedFallback: expectedBytes, onPhase: onPhase)
        let session = URLSession(configuration: makeFastSessionConfiguration(), delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        let taskBox = DownloadTaskBox()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.setContinuation(continuation, targetDirectory: directory, sourceURL: url)
                let task = session.downloadTask(with: url)
                taskBox.set(task)
                task.resume()
            }
        } onCancel: {
            taskBox.cancel()
        }
    }

    // MARK: - Atomic Swap + Safe Rollback

    private static func installAtomically(
        newAppURL: URL,
        targetAppURL: URL,
        moveReplacedToTrash: Bool
    ) async throws {
        let fm = FileManager.default
        let parentDir = targetAppURL.deletingLastPathComponent()
        let stagingURL = parentDir.appendingPathComponent(".NOCTURNE_staging_\(UUID().uuidString).app")

        if fm.isWritableFile(atPath: parentDir.path) && (!fm.fileExists(atPath: targetAppURL.path) || fm.isDeletableFile(atPath: targetAppURL.path)) {
            defer { try? fm.removeItem(at: stagingURL) }

            let copyRes = try await runProcessAsync("/usr/bin/ditto", arguments: [newAppURL.path, stagingURL.path])
            guard copyRes.exitCode == 0 else {
                throw UpdaterError.installFailed(copyRes.stderr)
            }

            _ = try? await runProcessAsync("/usr/bin/xattr", arguments: ["-dr", "com.apple.quarantine", stagingURL.path])

            var trashedBackupURL: NSURL?
            var backupTempURL: URL?

            do {
                if fm.fileExists(atPath: targetAppURL.path) {
                    if moveReplacedToTrash {
                        try fm.trashItem(at: targetAppURL, resultingItemURL: &trashedBackupURL)
                    } else {
                        let tmpBackup = parentDir.appendingPathComponent(".NOCTURNE_backup_\(UUID().uuidString).app")
                        try fm.moveItem(at: targetAppURL, to: tmpBackup)
                        backupTempURL = tmpBackup
                    }
                }

                try fm.moveItem(at: stagingURL, to: targetAppURL)

                if let tmpBackup = backupTempURL {
                    try? fm.removeItem(at: tmpBackup)
                }
            } catch {
                if !fm.fileExists(atPath: targetAppURL.path) {
                    if let trashed = trashedBackupURL as URL? {
                        try? fm.moveItem(at: trashed, to: targetAppURL)
                    } else if let tmpBackup = backupTempURL {
                        try? fm.moveItem(at: tmpBackup, to: targetAppURL)
                    }
                }
                throw UpdaterError.installFailed(error.localizedDescription)
            }
        } else {
            try await installWithAdminAuthorization(newAppURL: newAppURL, targetAppURL: targetAppURL)
        }
    }

    private static func installWithAdminAuthorization(newAppURL: URL, targetAppURL: URL) async throws {
        let src = shellEscaped(newAppURL.path)
        let dst = shellEscaped(targetAppURL.path)
        let backup = shellEscaped(targetAppURL.path + ".nocturne_rollback")
        // Valid POSIX sh single-line command (no invalid `then;` or `else;` tokens)
        let shellCmd = "set -e; /bin/rm -rf \(backup); if [ -e \(dst) ]; then /bin/mv \(dst) \(backup); fi; if /usr/bin/ditto \(src) \(dst); then /usr/bin/xattr -dr com.apple.quarantine \(dst) 2>/dev/null || true; /bin/rm -rf \(backup); else /bin/rm -rf \(dst); if [ -e \(backup) ]; then /bin/mv \(backup) \(dst); fi; exit 1; fi"
        let escapedForAppleScript = shellCmd
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")

        let res = try await runProcessAsync(
            "/usr/bin/osascript",
            arguments: ["-e", "do shell script \"\(escapedForAppleScript)\" with administrator privileges"]
        )
        if res.exitCode != 0 {
            throw UpdaterError.installFailed("Administrator authorization was cancelled or failed.")
        }
    }

    // MARK: - Helpers

    private struct TerminationResult {
        let wasRunning: Bool
        let stillRunning: Bool
    }

    private static func terminateRunningAppIfNeeded(bundleID: String) async -> TerminationResult {
        let running = await MainActor.run {
            NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        }
        guard !running.isEmpty else {
            return TerminationResult(wasRunning: false, stillRunning: false)
        }

        await MainActor.run {
            for proc in running {
                proc.terminate()
            }
        }

        // Wait up to 8 seconds for graceful exit
        for _ in 0..<32 {
            try? await Task.sleep(for: .milliseconds(250))
            let stillActive = await MainActor.run {
                NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).contains { !$0.isTerminated }
            }
            if !stillActive {
                return TerminationResult(wasRunning: true, stillRunning: false)
            }
        }
        return TerminationResult(wasRunning: true, stillRunning: true)
    }

    private static func findAppBundle(in root: URL, matching app: ManagedApp) -> URL? {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }

        var candidates: [URL] = []
        for case let url as URL in enumerator {
            if url.pathExtension.lowercased() == "app" {
                candidates.append(url)
                enumerator.skipDescendants()
            }
        }

        if let byID = candidates.first(where: { AppScanner.inspectAppBundle(at: $0)?.bundleIdentifier == app.bundleIdentifier }) {
            return byID
        }
        let expectedFilename = app.path.lastPathComponent.lowercased()
        if let byName = candidates.first(where: { $0.lastPathComponent.lowercased() == expectedFilename }) {
            return byName
        }
        return candidates.first
    }

    private static func sha256Hex(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while autoreleasepool(invoking: {
            let chunk = handle.readData(ofLength: 1024 * 1024)
            if chunk.isEmpty { return false }
            hasher.update(data: chunk)
            return true
        }) {}
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private struct ProcessResult: Sendable {
        let exitCode: Int32
        let stdout: String
        let stderr: String
    }

    private static func runProcessAsync(
        _ path: String,
        arguments: [String],
        stdin inputString: String? = nil,
        extraEnvironment: [String: String]? = nil
    ) async throws -> ProcessResult {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let result = try runProcessSync(
                        path,
                        arguments: arguments,
                        stdin: inputString,
                        extraEnvironment: extraEnvironment
                    )
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func runProcessSync(
        _ path: String,
        arguments: [String],
        stdin inputString: String? = nil,
        extraEnvironment: [String: String]? = nil
    ) throws -> ProcessResult {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = arguments
        if let extraEnvironment {
            var env = ProcessInfo.processInfo.environment
            for (k, v) in extraEnvironment { env[k] = v }
            proc.environment = env
        }

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        if let inputString {
            let inPipe = Pipe()
            proc.standardInput = inPipe
            try proc.run()
            if let data = inputString.data(using: .utf8) {
                inPipe.fileHandleForWriting.write(data)
            }
            try? inPipe.fileHandleForWriting.close()
        } else {
            try proc.run()
        }

        // Read stdout & stderr concurrently to prevent pipe buffer deadlocks
        let group = DispatchGroup()
        let box = PipeOutputBox()

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            box.setStdout(outPipe.fileHandleForReading.readDataToEndOfFile())
            group.leave()
        }

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            box.setStderr(errPipe.fileHandleForReading.readDataToEndOfFile())
            group.leave()
        }

        proc.waitUntilExit()
        group.wait()

        return ProcessResult(
            exitCode: proc.terminationStatus,
            stdout: String(data: box.stdout, encoding: .utf8) ?? "",
            stderr: String(data: box.stderr, encoding: .utf8) ?? ""
        )
    }

    private static func shellEscaped(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

// MARK: - Concurrency Helpers

private final class PipeOutputBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _stdout = Data()
    private var _stderr = Data()

    var stdout: Data {
        lock.lock()
        defer { lock.unlock() }
        return _stdout
    }

    var stderr: Data {
        lock.lock()
        defer { lock.unlock() }
        return _stderr
    }

    func setStdout(_ d: Data) {
        lock.lock()
        _stdout = d
        lock.unlock()
    }

    func setStderr(_ d: Data) {
        lock.lock()
        _stderr = d
        lock.unlock()
    }
}

private final class SessionPoolBox: @unchecked Sendable {
    private let lock = NSLock()
    private var sessions: [URLSession] = []
    private var cancelled = false

    func add(_ session: URLSession) {
        lock.lock()
        let shouldCancel = cancelled
        if !shouldCancel {
            sessions.append(session)
        }
        lock.unlock()
        if shouldCancel {
            session.invalidateAndCancel()
        }
    }

    func cancelAll() {
        lock.lock()
        cancelled = true
        let list = sessions
        sessions.removeAll()
        lock.unlock()
        for s in list {
            s.invalidateAndCancel()
        }
    }
}

private final class DownloadTaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionDownloadTask?
    private var cancelled = false

    func set(_ t: URLSessionDownloadTask) {
        lock.lock()
        task = t
        let shouldCancel = cancelled
        lock.unlock()
        if shouldCancel { t.cancel() }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let t = task
        lock.unlock()
        t?.cancel()
    }
}

// MARK: - Dynamic Chunk Queue & Multi-Segment Range Download Delegate

private final class ChunkWorkQueue: @unchecked Sendable {
    private let lock = NSLock()
    private let blocks: [(Int64, Int64)]
    private var index = 0

    init(blocks: [(Int64, Int64)]) {
        self.blocks = blocks
    }

    func next() -> (Int64, Int64)? {
        lock.lock()
        defer { lock.unlock() }
        guard index < blocks.count else { return nil }
        let item = blocks[index]
        index += 1
        return item
    }
}

private final class MultiSegmentProgressTracker: @unchecked Sendable {
    private let totalBytes: Int64
    private let onPhase: AppUpdaterEngine.PhaseHandler
    private let lock = NSLock()
    private var receivedBytes: Int64 = 0
    private var lastReportTime = Date()
    private var samples: [(Date, Int64)] = []
    private var smoothedSpeed: Double = 0

    init(totalBytes: Int64, onPhase: @escaping AppUpdaterEngine.PhaseHandler) {
        self.totalBytes = totalBytes
        self.onPhase = onPhase
        self.samples = [(Date(), 0)]
    }

    var currentSpeed: Double {
        lock.lock()
        defer { lock.unlock() }
        return smoothedSpeed
    }

    func subtractBytes(_ count: Int64) {
        lock.lock()
        receivedBytes = max(0, receivedBytes - count)
        lock.unlock()
    }

    func addBytes(_ count: Int64) {
        lock.lock()
        receivedBytes += count
        let now = Date()
        let dt = now.timeIntervalSince(lastReportTime)
        guard dt >= 0.15 else {
            lock.unlock()
            return
        }
        lastReportTime = now

        // 1.5-second sliding window for smooth, accurate real-world throughput
        samples.append((now, receivedBytes))
        let cutoff = now.addingTimeInterval(-1.5)
        while samples.count > 2, samples[0].0 < cutoff {
            samples.removeFirst()
        }
        if let oldest = samples.first {
            let windowDT = now.timeIntervalSince(oldest.0)
            if windowDT >= 0.1 {
                let windowBytes = max(0, receivedBytes - oldest.1)
                smoothedSpeed = Double(windowBytes) / windowDT
            }
        }

        let received = min(totalBytes, receivedBytes)
        let total = totalBytes
        let speed = smoothedSpeed
        let progress = total > 0 ? min(1.0, Double(received) / Double(total)) : 0
        lock.unlock()

        Task {
            await onPhase(.downloading(progress: progress, bytesReceived: received, totalBytes: total, bytesPerSecond: speed))
        }
    }
}

private final class MultiSegmentSessionDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private struct TaskState {
        var writeOffset: Int64
        var bytesWritten: Int64
        let expectedLength: Int64
        var continuation: CheckedContinuation<Void, Error>?
    }

    private let fd: Int32
    private let tracker: MultiSegmentProgressTracker
    private let lock = NSLock()
    private var states: [Int: TaskState] = [:]
    private var cumulativeWritten: Int64 = 0

    init(fd: Int32, tracker: MultiSegmentProgressTracker) {
        self.fd = fd
        self.tracker = tracker
    }

    func bytesWrittenSnapshot() -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        return cumulativeWritten
    }

    func register(taskID: Int, startOffset: Int64, expectedLength: Int64, continuation: CheckedContinuation<Void, Error>) {
        lock.lock()
        states[taskID] = TaskState(
            writeOffset: startOffset,
            bytesWritten: 0,
            expectedLength: expectedLength,
            continuation: continuation
        )
        lock.unlock()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse, http.statusCode == 206 else {
            finishTask(dataTask.taskIdentifier, error: UpdaterError.downloadFailed("Server did not honor Range request"))
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let id = dataTask.taskIdentifier
        lock.lock()
        guard var st = states[id] else {
            lock.unlock()
            return
        }
        let offset = st.writeOffset
        st.writeOffset += Int64(data.count)
        st.bytesWritten += Int64(data.count)
        cumulativeWritten += Int64(data.count)
        states[id] = st
        lock.unlock()

        let written: Int = data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return 0 }
            var totalW = 0
            while totalW < rawBuf.count {
                let n = Darwin.pwrite(fd, base.advanced(by: totalW), rawBuf.count - totalW, off_t(offset + Int64(totalW)))
                if n <= 0 { return -1 }
                totalW += n
            }
            return totalW
        }

        if written < 0 {
            dataTask.cancel()
            finishTask(id, error: UpdaterError.downloadFailed("Disk write failed during download."))
            return
        }

        tracker.addBytes(Int64(written))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let id = task.taskIdentifier
        if let error {
            if (error as NSError).code == NSURLErrorCancelled {
                finishTask(id, error: CancellationError())
            } else {
                finishTask(id, error: UpdaterError.downloadFailed(error.localizedDescription))
            }
            return
        }

        lock.lock()
        let st = states[id]
        lock.unlock()
        if let st, st.bytesWritten != st.expectedLength {
            finishTask(id, error: UpdaterError.downloadFailed("Incomplete segment received."))
        } else {
            finishTask(id, error: nil)
        }
    }

    private func finishTask(_ id: Int, error: Error?) {
        lock.lock()
        let cont = states[id]?.continuation
        states.removeValue(forKey: id)
        lock.unlock()

        guard let cont else { return }
        if let error {
            cont.resume(throwing: error)
        } else {
            cont.resume(returning: ())
        }
    }
}

// MARK: - Single-Stream URLSession Download Delegate

private final class ProgressDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let expectedFallback: Int64
    private let onPhase: AppUpdaterEngine.PhaseHandler
    private var continuation: CheckedContinuation<URL, Error>?
    private var targetDirectory: URL?
    private var sourceURL: URL?
    private var lastUpdateTime: Date = Date()
    private var lastBytesWritten: Int64 = 0
    private var smoothedSpeed: Double = 0
    private let lock = NSLock()

    init(expectedFallback: Int64, onPhase: @escaping AppUpdaterEngine.PhaseHandler) {
        self.expectedFallback = expectedFallback
        self.onPhase = onPhase
    }

    func setContinuation(_ cont: CheckedContinuation<URL, Error>, targetDirectory: URL, sourceURL: URL) {
        lock.lock()
        self.continuation = cont
        self.targetDirectory = targetDirectory
        self.sourceURL = sourceURL
        self.lastUpdateTime = Date()
        self.lastBytesWritten = 0
        self.smoothedSpeed = 0
        lock.unlock()
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let now = Date()
        let dt = now.timeIntervalSince(lastUpdateTime)
        guard dt >= 0.10 else { return }

        let deltaBytes = totalBytesWritten - lastBytesWritten
        let instantSpeed = Double(deltaBytes) / max(0.05, dt)
        smoothedSpeed = smoothedSpeed == 0 ? instantSpeed : (smoothedSpeed * 0.65 + instantSpeed * 0.35)
        lastUpdateTime = now
        lastBytesWritten = totalBytesWritten

        let speed = smoothedSpeed
        let total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : expectedFallback
        let progress = total > 0 ? min(1.0, Double(totalBytesWritten) / Double(total)) : 0.0
        Task {
            await onPhase(.downloading(progress: progress, bytesReceived: totalBytesWritten, totalBytes: total, bytesPerSecond: speed))
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        lock.lock()
        let cont = continuation
        continuation = nil
        let dir = targetDirectory
        let srcURL = sourceURL
        lock.unlock()

        guard let cont, let dir else { return }

        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            cont.resume(throwing: UpdaterError.downloadFailed("HTTP \(http.statusCode)"))
            return
        }

        let suggestedName = downloadTask.response?.suggestedFilename
            ?? srcURL?.lastPathComponent
            ?? "update.bin"
        let cleanName = suggestedName.isEmpty ? "update.bin" : suggestedName
        let destination = dir.appendingPathComponent(cleanName)

        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
            cont.resume(returning: destination)
        } catch {
            cont.resume(throwing: UpdaterError.downloadFailed(error.localizedDescription))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        lock.lock()
        let cont = continuation
        continuation = nil
        lock.unlock()
        if (error as NSError).code == NSURLErrorCancelled {
            cont?.resume(throwing: CancellationError())
        } else {
            cont?.resume(throwing: UpdaterError.downloadFailed(error.localizedDescription))
        }
    }
}
