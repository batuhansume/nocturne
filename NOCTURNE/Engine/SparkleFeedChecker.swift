import Foundation

enum SparkleFeedChecker {
    private static let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 10
        cfg.timeoutIntervalForResource = 15
        cfg.httpAdditionalHeaders = [
            "User-Agent": "NOCTURNE/1.0 Sparkle/2.6 (Macintosh; arm64 Mac OS X)"
        ]
        return URLSession(configuration: cfg)
    }()

    static func checkUpdate(for app: ManagedApp) async -> UpdateInfo? {
        guard let feedURL = app.sparkleFeedURL else { return nil }

        do {
            let (data, response) = try await session.data(from: feedURL)
            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  !data.isEmpty
            else {
                return nil
            }

            let parser = AppcastParser()
            let items = parser.parse(data: data)
            guard !items.isEmpty else { return nil }

            let installedIsPre = VersionComparator.isPrerelease(app.installedVersion)
                || VersionComparator.isPrerelease(app.installedBuild ?? "")

            let osVersion = ProcessInfo.processInfo.operatingSystemVersion
            let currentOSString = "\(osVersion.majorVersion).\(osVersion.minorVersion).\(osVersion.patchVersion)"

            let eligible = items.filter { item in
                // Must have a safe http(s) macOS-compatible download URL
                guard let url = item.downloadURL,
                      let scheme = url.scheme?.lowercased(),
                      scheme == "https" || scheme == "http"
                else { return false }
                if let os = item.os?.lowercased(), os != "macos" && os != "osx" {
                    return false
                }
                // Skip beta/canary channels unless installed version is prerelease
                if let ch = item.sparkleChannel?.lowercased(), !ch.isEmpty, ch != "release", ch != "stable" {
                    if !installedIsPre { return false }
                }
                let ver = item.displayVersion
                if !installedIsPre && VersionComparator.isPrerelease(ver) {
                    return false
                }
                // Respect minimum macOS version if specified
                if let minOS = item.minimumSystemVersion, !minOS.isEmpty {
                    if VersionComparator.compareNumericTokens(
                        VersionComparator.normalize(minOS),
                        VersionComparator.normalize(currentOSString)
                    ) > 0 {
                        return false
                    }
                }
                let ext = url.pathExtension.lowercased()
                let supported = ["zip", "dmg", "pkg", "gz", "tgz", "xz", "bz2", "tbz", "tbz2", "tar", ""]
                return supported.contains(ext)
            }

            guard let best = eligible.max(by: { lhs, rhs in
                let cmp = VersionComparator.compareNumericTokens(
                    VersionComparator.normalize(lhs.displayVersion),
                    VersionComparator.normalize(rhs.displayVersion)
                )
                if cmp != 0 { return cmp < 0 }
                if let lb = lhs.buildVersion, let rb = rhs.buildVersion {
                    let bcmp = VersionComparator.compareNumericTokens(
                        VersionComparator.normalize(lb),
                        VersionComparator.normalize(rb)
                    )
                    if bcmp != 0 { return bcmp < 0 }
                }
                // Prefer host architecture download when versions tie
                #if arch(arm64)
                let lhsPreferred = lhs.downloadURL?.absoluteString.lowercased().contains("arm64") == true
                let rhsPreferred = rhs.downloadURL?.absoluteString.lowercased().contains("arm64") == true
                #else
                let lhsPreferred = lhs.downloadURL?.absoluteString.lowercased().contains("x86_64") == true
                    || lhs.downloadURL?.absoluteString.lowercased().contains("intel") == true
                let rhsPreferred = rhs.downloadURL?.absoluteString.lowercased().contains("x86_64") == true
                    || rhs.downloadURL?.absoluteString.lowercased().contains("intel") == true
                #endif
                if lhsPreferred != rhsPreferred { return !lhsPreferred && rhsPreferred }
                return false
            }) else {
                return nil
            }

            let plainNotes = best.descriptionHTML.map { Self.stripHTML($0) }
            let isPkg = best.downloadURL?.pathExtension.lowercased() == "pkg"

            return UpdateInfo(
                latestVersion: best.displayVersion,
                latestBuild: best.buildVersion,
                channel: .sparkle,
                downloadURL: best.downloadURL,
                sha256: nil,
                fileSizeBytes: best.fileSizeBytes,
                releaseNotesHTML: best.descriptionHTML,
                releaseNotesPlain: plainNotes,
                releaseDate: best.pubDate,
                homepageURL: best.releaseNotesLink ?? best.link,
                caskToken: nil,
                isInstallerPkg: isPkg,
                isSelfManaged: false
            )
        } catch {
            return nil
        }
    }

    static func stripHTML(_ html: String) -> String {
        var text = html
        // Convert common block tags to newlines/bullets before stripping tags
        let replacements: [(String, String)] = [
            ("(?i)<br\\s*/?>", "\n"),
            ("(?i)</p>", "\n\n"),
            ("(?i)</div>", "\n"),
            ("(?i)</h[1-6]>", "\n"),
            ("(?i)<li[^>]*>", "• "),
            ("(?i)</li>", "\n"),
            ("(?i)<style[^>]*>[\\s\\S]*?</style>", ""),
            ("(?i)<script[^>]*>[\\s\\S]*?</script>", ""),
            ("<[^>]+>", "")
        ]
        for (pattern, replacement) in replacements {
            text = text.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        // Decode common HTML entities
        let entities: [(String, String)] = [
            ("&amp;", "&"),
            ("&lt;", "<"),
            ("&gt;", ">"),
            ("&quot;", "\""),
            ("&#39;", "'"),
            ("&apos;", "'"),
            ("&rsquo;", "’"),
            ("&lsquo;", "‘"),
            ("&ldquo;", "“"),
            ("&rdquo;", "”"),
            ("&#8217;", "’"),
            ("&#8220;", "“"),
            ("&#8221;", "”"),
            ("&hellip;", "…"),
            ("&nbsp;", " "),
            ("&mdash;", "—"),
            ("&ndash;", "–"),
            ("&bull;", "•")
        ]
        for (entity, char) in entities {
            text = text.replacingOccurrences(of: entity, with: char)
        }
        // Collapse excessive blank lines
        let lines = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }

        var collapsed: [String] = []
        var prevBlank = false
        for line in lines {
            if line.isEmpty {
                if !prevBlank && !collapsed.isEmpty {
                    collapsed.append("")
                }
                prevBlank = true
            } else {
                collapsed.append(line)
                prevBlank = false
            }
        }
        return collapsed.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Sparkle Appcast XML Parser

private final class AppcastParser: NSObject, XMLParserDelegate {
    struct Item {
        var title: String?
        var shortVersion: String?
        var buildVersion: String?
        var minimumSystemVersion: String?
        var sparkleChannel: String?
        var os: String?
        var downloadURL: URL?
        var fileSizeBytes: Int64?
        var descriptionHTML: String?
        var pubDate: Date?
        var link: URL?
        var releaseNotesLink: URL?

        var displayVersion: String {
            if let sv = shortVersion, !sv.isEmpty { return sv }
            if let bv = buildVersion, !bv.isEmpty { return bv }
            return ""
        }
    }

    private var items: [Item] = []
    private var currentItem: Item?
    private var currentText = ""
    private var insideItem = false

    func parse(data: Data) -> [Item] {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.shouldProcessNamespaces = false
        parser.parse()
        return items
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let local = elementName.lowercased()
        currentText = ""

        if local == "item" {
            insideItem = true
            currentItem = Item()
        } else if insideItem && local == "enclosure" {
            let attrs = Dictionary(uniqueKeysWithValues: attributeDict.map { ($0.key.lowercased(), $0.value) })
            if let urlStr = attrs["url"], let url = Self.safeHTTPURL(urlStr) {
                currentItem?.downloadURL = url
            }
            if let lenStr = attrs["length"], let len = Int64(lenStr), len > 0 {
                currentItem?.fileSizeBytes = len
            }
            if let sv = attrs["sparkle:shortversionstring"], !sv.isEmpty {
                currentItem?.shortVersion = sv
            }
            if let bv = attrs["sparkle:version"], !bv.isEmpty {
                currentItem?.buildVersion = bv
            }
            if let os = attrs["sparkle:os"], !os.isEmpty {
                currentItem?.os = os
            }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if insideItem {
            currentText += string
        }
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if insideItem, let str = String(data: CDATABlock, encoding: .utf8) {
            currentText += str
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let local = elementName.lowercased()
        let trimmed = currentText.trimmingCharacters(in: .whitespacesAndNewlines)

        if insideItem {
            switch local {
            case "item":
                if let item = currentItem {
                    items.append(item)
                }
                currentItem = nil
                insideItem = false
            case "title":
                if !trimmed.isEmpty { currentItem?.title = trimmed }
            case "sparkle:shortversionstring":
                if !trimmed.isEmpty { currentItem?.shortVersion = trimmed }
            case "sparkle:version":
                if !trimmed.isEmpty { currentItem?.buildVersion = trimmed }
            case "sparkle:minimumsystemversion":
                if !trimmed.isEmpty { currentItem?.minimumSystemVersion = trimmed }
            case "sparkle:channel":
                if !trimmed.isEmpty { currentItem?.sparkleChannel = trimmed }
            case "description":
                if !trimmed.isEmpty { currentItem?.descriptionHTML = trimmed }
            case "link":
                if let url = Self.safeHTTPURL(trimmed) { currentItem?.link = url }
            case "sparkle:releasenoteslink":
                if let url = Self.safeHTTPURL(trimmed) { currentItem?.releaseNotesLink = url }
            case "pubdate":
                currentItem?.pubDate = parseRFC2822Date(trimmed)
            default:
                break
            }
        }
        currentText = ""
    }

    private func parseRFC2822Date(_ str: String) -> Date? {
        let formats = [
            "EEE, dd MMM yyyy HH:mm:ss Z",
            "EEE, d MMM yyyy HH:mm:ss Z",
            "EEE, dd MMM yyyy HH:mm:ss zzz",
            "yyyy-MM-dd'T'HH:mm:ssZ"
        ]
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        for fmt in formats {
            df.dateFormat = fmt
            if let date = df.date(from: str) { return date }
        }
        return nil
    }

    private static func safeHTTPURL(_ raw: String) -> URL? {
        guard let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http"
        else { return nil }
        return url
    }
}
