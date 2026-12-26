import Foundation
import AppKit

// MARK: - Navigation Sidebar Sections

enum SidebarSection: Hashable, Identifiable {
    case updates
    case allApps
    case history
    case ignored
    case channel(UpdateChannel)

    var id: String {
        switch self {
        case .updates: return "updates"
        case .allApps: return "allApps"
        case .history: return "history"
        case .ignored: return "ignored"
        case .channel(let ch): return "channel_\(ch.rawValue)"
        }
    }

    var title: String {
        switch self {
        case .updates: return "Updates"
        case .allApps: return "Applications"
        case .history: return "History"
        case .ignored: return "Ignored"
        case .channel(let ch): return ch.displayName
        }
    }

    var systemImage: String {
        switch self {
        case .updates: return "arrow.down.circle"
        case .allApps: return "square.grid.2x2"
        case .history: return "clock"
        case .ignored: return "eye.slash"
        case .channel(let ch): return ch.systemImage
        }
    }
}

// MARK: - Update Channels

enum UpdateChannel: String, Codable, CaseIterable, Hashable, Sendable {
    case sparkle
    case homebrewCask
    case appStore
    case external

    var displayName: String {
        switch self {
        case .sparkle: return "Sparkle"
        case .homebrewCask: return "Cask API"
        case .appStore: return "App Store"
        case .external: return "External"
        }
    }

    var systemImage: String {
        switch self {
        case .sparkle: return "sparkles"
        case .homebrewCask: return "shippingbox"
        case .appStore: return "bag"
        case .external: return "arrow.up.forward.app"
        }
    }
}

// MARK: - Live Update Progress State

enum AppUpdatePhase: Equatable, Sendable {
    case idle
    case checking
    case queued
    case downloading(progress: Double, bytesReceived: Int64, totalBytes: Int64, bytesPerSecond: Double)
    case verifying
    case extracting
    case installing
    case completed
    case failed(String)

    var isActive: Bool {
        switch self {
        case .queued, .downloading, .verifying, .extracting, .installing:
            return true
        default:
            return false
        }
    }

    var isFailed: Bool {
        if case .failed = self { return true }
        return false
    }

    var statusText: String {
        switch self {
        case .idle: return ""
        case .checking: return "Checking…"
        case .queued: return "Queued…"
        case .downloading(let p, _, _, let bps):
            if bps >= 100_000 {
                let mbps = bps / 1_000_000.0
                return String(format: "Downloading %d%% · %.1f MB/s", Int(p * 100), mbps)
            }
            return "Downloading \(Int(p * 100))%"
        case .verifying: return "Verifying signature…"
        case .extracting: return "Unpacking…"
        case .installing: return "Installing…"
        case .completed: return "Updated"
        case .failed(let msg): return msg
        }
    }

    var compactStatusText: String {
        if case .downloading(let p, _, _, let bps) = self {
            if bps >= 100_000 {
                return String(format: "%d%% · %.1f MB/s", Int(p * 100), bps / 1_000_000.0)
            }
            return "Downloading \(Int(p * 100))%"
        }
        return statusText
    }

    var numericProgress: Double? {
        switch self {
        case .queued: return 0.05
        case .downloading(let p, _, _, _): return min(0.75, max(0.05, p * 0.75))
        case .verifying: return 0.82
        case .extracting: return 0.90
        case .installing: return 0.96
        case .completed: return 1.0
        default: return nil
        }
    }
}

// MARK: - Installed Application & Update Candidate

struct UpdateInfo: Equatable, Sendable {
    let latestVersion: String
    let latestBuild: String?
    let channel: UpdateChannel
    let downloadURL: URL?
    let sha256: String?
    let fileSizeBytes: Int64?
    let releaseNotesHTML: String?
    let releaseNotesPlain: String?
    let releaseDate: Date?
    let homepageURL: URL?
    let caskToken: String?
    let isInstallerPkg: Bool
    let isSelfManaged: Bool

    var formattedSize: String? {
        guard let bytes = fileSizeBytes, bytes > 0 else { return nil }
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    var cleanDisplayVersion: String {
        let cleaned = VersionComparator.normalize(latestVersion)
        return cleaned.isEmpty ? latestVersion : cleaned
    }
}

struct ManagedApp: Identifiable, Sendable {
    let id: String // Bundle identifier (or normalized path fallback)
    let name: String
    let bundleIdentifier: String
    let path: URL
    let installedVersion: String
    let installedBuild: String?
    let architecture: String
    let developerTeamID: String?
    let developerName: String?
    let sparkleFeedURL: URL?
    let hasAppStoreReceipt: Bool
    let primaryChannel: UpdateChannel

    var updateInfo: UpdateInfo?
    var phase: AppUpdatePhase = .idle
    var isIgnored: Bool = false

    var hasUpdate: Bool {
        guard let info = updateInfo, !isIgnored, !info.isSelfManaged else { return false }
        return VersionComparator.isNewer(
            candidateVersion: info.latestVersion,
            candidateBuild: info.latestBuild,
            thanInstalledVersion: installedVersion,
            installedBuild: installedBuild
        )
    }

    var effectiveChannel: UpdateChannel {
        updateInfo?.channel ?? primaryChannel
    }

    var canAutoInstall: Bool {
        guard let info = updateInfo else { return false }
        if info.isSelfManaged { return false }
        if info.channel == .appStore { return false }
        return info.downloadURL != nil
    }
}

// MARK: - Update History Record

struct UpdateHistoryItem: Identifiable, Codable, Sendable {
    let id: UUID
    let appName: String
    let bundleIdentifier: String
    let appPath: String
    let fromVersion: String
    let toVersion: String
    let channel: UpdateChannel
    let date: Date
    let succeeded: Bool
    let note: String?
}

// MARK: - Robust Version Comparator (SemVer, CalendarVer, Build Fallback)

enum VersionComparator {
    /// Returns true if candidate is strictly newer than installed.
    static func isNewer(
        candidateVersion: String,
        candidateBuild: String?,
        thanInstalledVersion installedVersion: String,
        installedBuild: String?
    ) -> Bool {
        let normCand = normalize(candidateVersion)
        let normInst = normalize(installedVersion)

        // Avoid false positives with "latest" placeholder strings from Cask API
        if normCand.lowercased() == "latest" || normCand.isEmpty || normInst.isEmpty {
            return false
        }

        let cmp = compareNumericTokens(normCand, normInst)
        if cmp != 0 {
            return cmp > 0
        }

        // If display versions match, only compare build numbers when both are clean pure integers
        // and genuinely represent build numbers (not duplicating the display version or commit hashes)
        if let cBuild = candidateBuild?.trimmingCharacters(in: .whitespacesAndNewlines),
           let iBuild = installedBuild?.trimmingCharacters(in: .whitespacesAndNewlines),
           !cBuild.isEmpty, !iBuild.isEmpty,
           cBuild != iBuild,
           cBuild != normCand, iBuild != normInst,
           let cInt = Int(cBuild), let iInt = Int(iBuild) {
            return cInt > iInt
        }
        return false
    }

    static func isPrerelease(_ version: String) -> Bool {
        let lower = version.lowercased()
        let markers = ["alpha", "beta", "rc", "dev", "nightly", "canary", "preview", "insider", "pre"]
        return markers.contains { lower.contains($0) }
    }

    static func normalize(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("v") || s.hasPrefix("V") {
            s.removeFirst()
        }
        // Homebrew Cask versions sometimes format as "1.2.3,4567" or "1.2.3:4567"
        if let comma = s.firstIndex(of: ",") {
            s = String(s[..<comma])
        }
        if let colon = s.firstIndex(of: ":") {
            s = String(s[..<colon])
        }
        // Strip trailing build metadata after +
        if let plus = s.firstIndex(of: "+") {
            s = String(s[..<plus])
        }
        // Strip trailing git commit SHA suffixes like "4.0.1-53be01da" or "7.86.0_f6d0464u"
        s = s.replacingOccurrences(
            of: "[-_][0-9a-fA-F]{7,40}[a-zA-Z]?$",
            with: "",
            options: .regularExpression
        )
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func compareNumericTokens(_ a: String, _ b: String) -> Int {
        let partsA = extractParts(a)
        let partsB = extractParts(b)
        let count = max(partsA.count, partsB.count)
        for i in 0..<count {
            let va = i < partsA.count ? partsA[i] : 0
            let vb = i < partsB.count ? partsB[i] : 0
            if va != vb {
                return va > vb ? 1 : -1
            }
        }
        return 0
    }

    private static func extractParts(_ s: String) -> [Int] {
        // Split on dots, dashes, underscores, spaces, and parentheses (e.g. "7.3.0 (93366)").
        // Only accept 100% pure numeric segments so hex commit hashes like "53be01da" are NEVER
        // misread as numeric version tokens.
        let separators = CharacterSet(charactersIn: ".-_ ()")
        return s.components(separatedBy: separators).compactMap { seg in
            guard !seg.isEmpty, seg.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            return Int(seg)
        }
    }
}

// MARK: - App Icon Cache (Real High-Res macOS Icons via NSWorkspace)

@MainActor
final class AppIconCache {
    static let shared = AppIconCache()
    private var cache: [String: NSImage] = [:]

    func icon(for path: URL) -> NSImage {
        let key = path.path
        if let existing = cache[key] {
            return existing
        }
        let img = NSWorkspace.shared.icon(forFile: key)
        img.size = NSSize(width: 128, height: 128)
        cache[key] = img
        return img
    }

    func invalidate(for path: URL) {
        cache.removeValue(forKey: path.path)
    }
}
