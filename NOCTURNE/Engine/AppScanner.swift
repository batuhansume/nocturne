import Foundation
import Security

struct AppScanner {
    /// Scans `/Applications` and `~/Applications` for installed user macOS applications.
    static func scanInstalledApps() -> [ManagedApp] {
        let fm = FileManager.default
        var roots: [URL] = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
        ]

        // Include Setapp directory if present
        let setappURL = URL(fileURLWithPath: "/Applications/Setapp", isDirectory: true)
        if fm.fileExists(atPath: setappURL.path) {
            roots.append(setappURL)
        }

        var discoveredURLs: [URL] = []
        for root in roots {
            guard let entries = try? fm.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for url in entries {
                if url.pathExtension.lowercased() == "app" {
                    discoveredURLs.append(url)
                }
            }
        }

        var appsByID: [String: ManagedApp] = [:]
        for url in discoveredURLs {
            guard let app = inspectAppBundle(at: url) else { continue }
            // Skip NOCTURNE itself
            if app.bundleIdentifier == "com.nocturne.updater" || app.bundleIdentifier == Bundle.main.bundleIdentifier {
                continue
            }
            // Prefer /Applications copy if duplicate exists
            if let existing = appsByID[app.id] {
                if existing.path.path.hasPrefix("/Applications/") { continue }
            }
            appsByID[app.id] = app
        }

        return appsByID.values.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    static func inspectAppBundle(at url: URL) -> ManagedApp? {
        let plistURL = url.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else {
            return nil
        }

        let executableName = plist["CFBundleExecutable"] as? String
        let iconFile = plist["CFBundleIconFile"] as? String
        let rawBundleID = (plist["CFBundleIdentifier"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // Skip launcher shortcut wrappers (e.g. Steam ~/Applications shortcuts with run.sh & no CFBundleIdentifier)
        if rawBundleID == nil || rawBundleID?.isEmpty == true {
            if executableName == "run.sh" || iconFile == "shortcut.icns" {
                return nil
            }
        }

        let bundleID = rawBundleID ?? url.path

        let finderName = FileManager.default.displayName(atPath: url.path)
        let strippedFinderName = finderName.lowercased().hasSuffix(".app")
            ? String(finderName.dropLast(4))
            : finderName

        let displayName = !strippedFinderName.isEmpty
            ? strippedFinderName
            : ((plist["CFBundleDisplayName"] as? String)
                ?? (plist["CFBundleName"] as? String)
                ?? url.deletingPathExtension().lastPathComponent)

        let bidiAndWhitespace = CharacterSet.whitespacesAndNewlines
            .union(.controlCharacters)
            .union(CharacterSet(charactersIn: "\u{200E}\u{200F}\u{202A}\u{202B}\u{202C}\u{202D}\u{202E}"))
        let cleanName = displayName.trimmingCharacters(in: bidiAndWhitespace)
        let shortVersion = (plist["CFBundleShortVersionString"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let buildVersion = (plist["CFBundleVersion"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let installedVersion: String
        if let short = shortVersion, !short.isEmpty {
            installedVersion = short
        } else if let build = buildVersion, !build.isEmpty {
            installedVersion = build
        } else {
            installedVersion = "0.0"
        }

        // Sparkle feed URL detection
        var sparkleURL: URL?
        if let feedStr = plist["SUFeedURL"] as? String,
           let trimmed = feedStr.trimmingCharacters(in: .whitespacesAndNewlines) as String?,
           !trimmed.isEmpty,
           let parsed = URL(string: trimmed),
           parsed.scheme == "https" || parsed.scheme == "http" {
            sparkleURL = parsed
        }

        // Mac App Store receipt or Apple Mac OS Application Signing detection
        let receiptPath = url.appendingPathComponent("Contents/_MASReceipt/receipt").path
        let signInfo = inspectCodeSignature(at: url)
        let isMASSigned = signInfo.developerName == "Apple Mac OS Application Signing"
        let hasMASReceipt = FileManager.default.fileExists(atPath: receiptPath) || isMASSigned

        // Architecture detection directly from Mach-O header (fast, zero subprocesses)
        let arch = detectArchitecture(bundleURL: url, executableName: executableName)

        let primaryChannel: UpdateChannel
        if hasMASReceipt {
            primaryChannel = .appStore
        } else if sparkleURL != nil {
            primaryChannel = .sparkle
        } else {
            primaryChannel = .external
        }

        return ManagedApp(
            id: bundleID,
            name: cleanName.isEmpty ? url.deletingPathExtension().lastPathComponent : cleanName,
            bundleIdentifier: bundleID,
            path: url,
            installedVersion: installedVersion,
            installedBuild: buildVersion,
            architecture: arch,
            developerTeamID: signInfo.teamID,
            developerName: signInfo.developerName,
            sparkleFeedURL: sparkleURL,
            hasAppStoreReceipt: hasMASReceipt,
            primaryChannel: primaryChannel,
            updateInfo: nil,
            phase: .idle,
            isIgnored: false
        )
    }

    // MARK: - Mach-O Architecture Inspection

    private static func detectArchitecture(bundleURL: URL, executableName: String?) -> String {
        guard let execName = executableName else { return "macOS" }
        let execURL = bundleURL.appendingPathComponent("Contents/MacOS").appendingPathComponent(execName)
        guard let handle = try? FileHandle(forReadingFrom: execURL) else { return "macOS" }
        defer { try? handle.close() }

        guard let header = try? handle.read(upToCount: 8), header.count >= 8 else { return "macOS" }
        let magic = header.withUnsafeBytes { $0.load(as: UInt32.self) }

        // Fat / Universal binary (big-endian or little-endian)
        if magic == 0xBEBAFECA || magic == 0xCAFEBABE || magic == 0xBFBAFECA || magic == 0xCAFEBABF {
            return "Universal"
        }

        // 64-bit Mach-O little-endian (0xFEEDFACF)
        if magic == 0xFEEDFACF {
            let cpuType = header.withUnsafeBytes { ptr in
                ptr.load(fromByteOffset: 4, as: UInt32.self)
            }
            if cpuType == 0x0100000C {
                return "Apple Silicon"
            } else if cpuType == 0x01000007 {
                return "Intel"
            }
        }
        return "macOS"
    }

    // MARK: - Code Signature Team ID & Authority

    struct SignatureInfo: Sendable {
        let teamID: String?
        let developerName: String?
    }

    static func inspectCodeSignature(at bundleURL: URL) -> SignatureInfo {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(bundleURL as CFURL, [], &staticCode) == errSecSuccess,
              let code = staticCode
        else {
            return SignatureInfo(teamID: nil, developerName: nil)
        }

        var infoCF: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(code, flags, &infoCF) == errSecSuccess,
              let info = infoCF as? [String: Any]
        else {
            return SignatureInfo(teamID: nil, developerName: nil)
        }

        let teamID = info[kSecCodeInfoTeamIdentifier as String] as? String
        var devName: String?

        if let certs = info[kSecCodeInfoCertificates as String] as? [SecCertificate],
           let leaf = certs.first {
            var commonName: CFString?
            if SecCertificateCopyCommonName(leaf, &commonName) == errSecSuccess,
               let rawName = commonName as String? {
                devName = cleanDeveloperName(rawName)
            }
        }

        return SignatureInfo(teamID: teamID, developerName: devName)
    }

    private static func cleanDeveloperName(_ raw: String) -> String {
        var cleaned = raw
        let prefixes = [
            "Developer ID Application: ",
            "Apple Distribution: ",
            "Apple Development: ",
            "Mac Developer: ",
            "3rd Party Mac Developer Application: "
        ]
        for prefix in prefixes where cleaned.hasPrefix(prefix) {
            cleaned.removeFirst(prefix.count)
        }
        // Strip trailing team ID parentheses like " (ABCDE12345)"
        if let openParen = cleaned.range(of: " (", options: .backwards),
           cleaned.hasSuffix(")") {
            cleaned = String(cleaned[..<openParen.lowerBound])
        }
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
