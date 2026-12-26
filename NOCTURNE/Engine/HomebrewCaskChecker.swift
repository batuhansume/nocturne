import Foundation

actor HomebrewCaskChecker {
    static let shared = HomebrewCaskChecker()

    private let catalogURL = URL(string: "https://formulae.brew.sh/api/cask.json")!
    private let cacheMaxAge: TimeInterval = 3600 // 1 hour

    private var isLoaded = false
    private var casksByToken: [String: CaskRecord] = [:]
    private var casksByAppFilename: [String: CaskRecord] = [:]
    private var casksByNormalizedName: [String: CaskRecord] = [:]

    /// Known exact bundle ID -> Homebrew cask token mappings for high-precision matching.
    private let bundleIDOverrides: [String: String] = [
        "com.figma.Desktop": "figma",
        "com.hnc.Discord": "discord",
        "com.spotify.client": "spotify",
        "md.obsidian": "obsidian",
        "com.google.Chrome": "google-chrome",
        "com.openai.chat": "chatgpt",
        "com.anthropic.claudefordesktop": "claude",
        "com.aone.keka": "keka",
        "org.localsend.localsendApp": "localsend",
        "com.cockos.reaper": "reaper",
        "com.jetbrains.rider": "rider",
        "com.jetbrains.intellij": "intellij-idea",
        "com.jetbrains.pycharm": "pycharm",
        "com.jetbrains.WebStorm": "webstorm",
        "com.electron.ollama": "ollama-app",
        "com.ollama.ollama": "ollama-app",
        "ch.protonvpn.mac": "protonvpn",
        "com.valvesoftware.steam": "steam",
        "com.microsoft.VSCode": "visual-studio-code",
        "com.todesktop.230313mzl4w4u92": "cursor",
        "com.tinyspeck.slackmacgap": "slack",
        "us.zoom.xos": "zoom",
        "com.brave.Browser": "brave-browser",
        "company.thebrowser.Browser": "arc",
        "org.mozilla.firefox": "firefox",
        "com.raycast.macos": "raycast",
        "com.1password.1password": "1password",
        "com.linear": "linear-linear",
        "notion.id": "notion",
        "com.docker.docker": "docker",
        "com.googlecode.iterm2": "iterm2",
        "com.mitchellh.ghostty": "ghostty",
        "dev.warp.Warp-Stable": "warp",
        "org.blenderfoundation.blender": "blender",
        "com.colliderli.iina": "iina",
        "org.videolan.vlc": "vlc",
        "com.sublimetext.4": "sublime-text",
        "net.whatsapp.WhatsApp": "whatsapp",
        "ru.keepcoder.Telegram": "telegram",
        "org.whispersystems.signal-desktop": "signal",
        "com.postmanlabs.mac": "postman",
        "com.github.GitHubClient": "github",
        "com.apple.dt.Xcode": "" // Explicitly skip Cask for Apple Xcode
    ]

    /// Apps whose launchers self-manage updates internally or require proprietary installers.
    private let selfManagedBundlePrefixes: [String] = [
        "com.valvesoftware.steam",
        "com.mojang.minecraftlauncher",
        "com.adobe.",
        "com.epicgames.",
        "com.blizzard.",
        "com.riotgames."
    ]

    // MARK: - Load & Index Official Cask JSON

    func ensureLoaded(forceRefresh: Bool = false) async {
        if isLoaded && !forceRefresh { return }

        let cacheFile = cacheFileURL()
        var rawData: Data?

        if !forceRefresh,
           let attrs = try? FileManager.default.attributesOfItem(atPath: cacheFile.path),
           let modDate = attrs[.modificationDate] as? Date,
           Date().timeIntervalSince(modDate) < cacheMaxAge,
           let diskData = try? Data(contentsOf: cacheFile),
           !diskData.isEmpty {
            rawData = diskData
        }

        if rawData == nil {
            do {
                let config = URLSessionConfiguration.ephemeral
                config.timeoutIntervalForRequest = 20
                config.timeoutIntervalForResource = 40
                let session = URLSession(configuration: config)
                let (data, response) = try await session.data(from: catalogURL)
                if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode), !data.isEmpty {
                    rawData = data
                    try? FileManager.default.createDirectory(
                        at: cacheFile.deletingLastPathComponent(),
                        withIntermediateDirectories: true
                    )
                    try? data.write(to: cacheFile, options: .atomic)
                }
            } catch {
                // Fallback to stale cache if offline
                rawData = try? Data(contentsOf: cacheFile)
            }
        }

        guard let data = rawData else { return }
        indexCatalog(data: data)
    }

    func clearCache() {
        isLoaded = false
        casksByToken.removeAll()
        casksByAppFilename.removeAll()
        casksByNormalizedName.removeAll()
        try? FileManager.default.removeItem(at: cacheFileURL())
    }

    private func cacheFileURL() -> URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("com.nocturne.updater/cask.json")
    }

    private func indexCatalog(data: Data) {
        guard let jsonArray = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return
        }

        var byToken: [String: CaskRecord] = [:]
        var byAppFile: [String: CaskRecord] = [:]
        var byName: [String: CaskRecord] = [:]

        for obj in jsonArray {
            guard let token = obj["token"] as? String else { continue }
            // Skip disabled/removed casks
            if (obj["disabled"] as? Bool) == true { continue }
            // Skip beta/nightly/dev cask variants so regular users only receive stable releases
            if token.contains("@beta") || token.contains("@nightly") || token.contains("@dev")
                || token.contains("@canary") || token.contains("-beta") || token.contains("-nightly") {
                continue
            }

            let names = obj["name"] as? [String] ?? []
            let desc = obj["desc"] as? String
            let homepage = Self.safeHTTPURL(obj["homepage"] as? String)

            // Resolve host-architecture variation dynamically (Apple Silicon arm64 vs Intel x86_64)
            var resolvedVersion = obj["version"] as? String ?? ""
            var resolvedURLString = obj["url"] as? String ?? ""
            var resolvedSHA = obj["sha256"] as? String

            if let variations = obj["variations"] as? [String: [String: Any]] {
                // Strictly ignore Linux variations (e.g. arm64_linux / x86_64_linux .AppImage/.deb)
                let macVariations = variations.filter { !$0.key.lowercased().contains("linux") }

                #if arch(arm64)
                let preferredKeys = [
                    "arm64_golden_gate", "arm64_tahoe", "arm64_sequoia", "arm64_sonoma", "arm64_ventura", "arm64_monterey", "arm64_big_sur"
                ]
                var chosen: [String: Any]?
                for key in preferredKeys {
                    if let v = macVariations[key] {
                        chosen = v
                        break
                    }
                }
                if chosen == nil {
                    chosen = macVariations.first(where: { $0.key.hasPrefix("arm64_") })?.value
                }
                #else
                let preferredKeys = [
                    "golden_gate", "tahoe", "sequoia", "sonoma", "ventura", "monterey", "big_sur"
                ]
                var chosen: [String: Any]?
                for key in preferredKeys {
                    if let v = macVariations[key] {
                        chosen = v
                        break
                    }
                }
                if chosen == nil {
                    chosen = macVariations.first(where: { !$0.key.hasPrefix("arm64") })?.value
                }
                #endif
                if let v = chosen {
                    if let ver = v["version"] as? String, !ver.isEmpty { resolvedVersion = ver }
                    if let u = v["url"] as? String, !u.isEmpty { resolvedURLString = u }
                    if let s = v["sha256"] as? String, !s.isEmpty { resolvedSHA = s }
                }
            }

            // Parse artifacts for .app names and .pkg flags
            var appFilenames: [String] = []
            var isPkg = false
            if let artifacts = obj["artifacts"] as? [[String: Any]] {
                for art in artifacts {
                    if let appEntries = art["app"] as? [Any] {
                        for entry in appEntries {
                            if let str = entry as? String, str.lowercased().hasSuffix(".app") {
                                appFilenames.append(URL(fileURLWithPath: str).lastPathComponent.lowercased())
                            } else if let dict = entry as? [String: Any],
                                      let target = dict["target"] as? String,
                                      target.lowercased().hasSuffix(".app") {
                                appFilenames.append(URL(fileURLWithPath: target).lastPathComponent.lowercased())
                            }
                        }
                    }
                    if art["pkg"] != nil {
                        isPkg = true
                    }
                }
            }

            // Split Homebrew compound version ("1.2.3,456" -> version "1.2.3", build "456")
            let (cleanVer, cleanBuild) = splitCaskVersion(resolvedVersion)

            let record = CaskRecord(
                token: token,
                names: names,
                desc: desc,
                homepageURL: homepage,
                downloadURL: Self.safeHTTPURL(resolvedURLString),
                version: cleanVer,
                build: cleanBuild,
                sha256: resolvedSHA,
                appFilenames: appFilenames,
                isInstallerPkg: isPkg && appFilenames.isEmpty
            )

            byToken[token] = record
            for file in appFilenames {
                if byAppFile[file] == nil {
                    byAppFile[file] = record
                }
            }
            for n in names {
                let norm = normalizeAppName(n)
                if !norm.isEmpty && byName[norm] == nil {
                    byName[norm] = record
                }
            }
        }

        self.casksByToken = byToken
        self.casksByAppFilename = byAppFile
        self.casksByNormalizedName = byName
        self.isLoaded = true
    }

    // MARK: - Lookup for Installed App

    func lookupUpdate(for app: ManagedApp) async -> UpdateInfo? {
        await ensureLoaded()

        // Skip Apple first-party apps (handled by macOS / App Store)
        if app.bundleIdentifier.hasPrefix("com.apple.") {
            return nil
        }

        let isSelfManaged = selfManagedBundlePrefixes.contains { app.bundleIdentifier.hasPrefix($0) }

        var matched: CaskRecord?

        if let overrideToken = bundleIDOverrides[app.bundleIdentifier] {
            if overrideToken.isEmpty { return nil }
            matched = casksByToken[overrideToken]
        }

        if matched == nil {
            let bundleFile = app.path.lastPathComponent.lowercased()
            matched = casksByAppFilename[bundleFile]
        }

        if matched == nil {
            let normName = normalizeAppName(app.name)
            matched = casksByNormalizedName[normName]
        }

        guard let cask = matched else { return nil }

        // Handle "latest" rolling versions cleanly (cannot determine numeric version bump safely)
        let isRollingLatest = cask.version.lowercased() == "latest" || cask.version.isEmpty
        if isRollingLatest {
            return UpdateInfo(
                latestVersion: app.installedVersion,
                latestBuild: app.installedBuild,
                channel: .homebrewCask,
                downloadURL: cask.downloadURL,
                sha256: cask.sha256,
                fileSizeBytes: nil,
                releaseNotesHTML: nil,
                releaseNotesPlain: cask.desc,
                releaseDate: nil,
                homepageURL: cask.homepageURL,
                caskToken: cask.token,
                isInstallerPkg: cask.isInstallerPkg,
                isSelfManaged: true
            )
        }

        let hasNewer = VersionComparator.isNewer(
            candidateVersion: cask.version,
            candidateBuild: cask.build,
            thanInstalledVersion: app.installedVersion,
            installedBuild: app.installedBuild
        )

        var fileSize: Int64?
        if hasNewer, let dlURL = cask.downloadURL {
            fileSize = await fetchContentLength(url: dlURL)
        }

        let releaseSummary: String?
        if let desc = cask.desc, !desc.isEmpty {
            releaseSummary = "\(desc)\n\nOfficial release package sourced via Homebrew Cask catalog (\(cask.token))."
        } else {
            releaseSummary = "Official release package sourced via Homebrew Cask catalog (\(cask.token))."
        }

        return UpdateInfo(
            latestVersion: cask.version,
            latestBuild: cask.build,
            channel: .homebrewCask,
            downloadURL: cask.downloadURL,
            sha256: cask.sha256,
            fileSizeBytes: fileSize,
            releaseNotesHTML: nil,
            releaseNotesPlain: releaseSummary,
            releaseDate: nil,
            homepageURL: cask.homepageURL,
            caskToken: cask.token,
            isInstallerPkg: cask.isInstallerPkg,
            isSelfManaged: isSelfManaged
        )
    }

    private func fetchContentLength(url: URL) async -> Int64? {
        var req = URLRequest(url: url)
        req.httpMethod = "HEAD"
        req.timeoutInterval = 5
        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            if let http = resp as? HTTPURLResponse,
               let str = http.value(forHTTPHeaderField: "Content-Length"),
               let len = Int64(str), len > 0 {
                return len
            }
        } catch {
            return nil
        }
        return nil
    }

    private func splitCaskVersion(_ raw: String) -> (String, String?) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let comma = trimmed.firstIndex(of: ",") {
            let ver = String(trimmed[..<comma])
            let build = String(trimmed[trimmed.index(after: comma)...])
            return (ver, build.isEmpty ? nil : build)
        }
        if let colon = trimmed.firstIndex(of: ":") {
            let ver = String(trimmed[..<colon])
            let build = String(trimmed[trimmed.index(after: colon)...])
            return (ver, build.isEmpty ? nil : build)
        }
        return (trimmed, nil)
    }

    private func normalizeAppName(_ name: String) -> String {
        name.lowercased()
            .replacingOccurrences(of: ".app", with: "")
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .joined()
    }

    private static func safeHTTPURL(_ raw: String?) -> URL? {
        guard let raw, !raw.isEmpty,
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http"
        else { return nil }
        return url
    }
}

private struct CaskRecord: Sendable {
    let token: String
    let names: [String]
    let desc: String?
    let homepageURL: URL?
    let downloadURL: URL?
    let version: String
    let build: String?
    let sha256: String?
    let appFilenames: [String]
    let isInstallerPkg: Bool
}
