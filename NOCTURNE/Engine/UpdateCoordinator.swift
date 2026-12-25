import Foundation
import AppKit
import Observation

@MainActor
@Observable
final class UpdateCoordinator {
    var apps: [ManagedApp] = []
    var history: [UpdateHistoryItem] = []
    var ignoredBundleIDs: Set<String> = []

    var selectedSection: SidebarSection = .updates
    var selectedAppID: String?
    var searchText: String = ""

    var isScanning: Bool = false
    var isUpdatingAll: Bool = false
    var scanStatusText: String = ""
    var lastCheckedDate: Date?

    // User preferences
    var autoCheckIntervalHours: Int {
        didSet {
            UserDefaults.standard.set(autoCheckIntervalHours, forKey: Keys.autoCheckHours)
            scheduleBackgroundChecks()
        }
    }
    var relaunchAfterUpdate: Bool {
        didSet { UserDefaults.standard.set(relaunchAfterUpdate, forKey: Keys.relaunchAfterUpdate) }
    }
    var moveReplacedToTrash: Bool {
        didSet { UserDefaults.standard.set(moveReplacedToTrash, forKey: Keys.moveReplacedToTrash) }
    }

    private var backgroundTimerTask: Task<Void, Never>?
    private var activeUpdateTasks: [String: Task<Void, Never>] = [:]

    private enum Keys {
        static let ignored = "nocturne.ignoredBundleIDs"
        static let history = "nocturne.updateHistory"
        static let autoCheckHours = "nocturne.autoCheckHours"
        static let relaunchAfterUpdate = "nocturne.relaunchAfterUpdate"
        static let moveReplacedToTrash = "nocturne.moveReplacedToTrash"
        static let lastCheckedDate = "nocturne.lastCheckedDate"
    }

    init() {
        let defaults = UserDefaults.standard
        self.autoCheckIntervalHours = defaults.object(forKey: Keys.autoCheckHours) as? Int ?? 6
        self.relaunchAfterUpdate = defaults.object(forKey: Keys.relaunchAfterUpdate) as? Bool ?? true
        self.moveReplacedToTrash = defaults.object(forKey: Keys.moveReplacedToTrash) as? Bool ?? true
        self.lastCheckedDate = defaults.object(forKey: Keys.lastCheckedDate) as? Date

        if let savedIgnored = defaults.stringArray(forKey: Keys.ignored) {
            self.ignoredBundleIDs = Set(savedIgnored)
        }
        if let histData = defaults.data(forKey: Keys.history),
           let decoded = try? JSONDecoder().decode([UpdateHistoryItem].self, from: histData) {
            self.history = decoded
        }

        scheduleBackgroundChecks()
    }

    // MARK: - Filtered Collections

    var updatableApps: [ManagedApp] {
        apps.filter { $0.hasUpdate && !$0.isIgnored }
    }

    var autoUpdatableApps: [ManagedApp] {
        updatableApps.filter { $0.canAutoInstall && !$0.phase.isActive }
    }

    var activeUpdatesCount: Int {
        apps.filter { $0.phase.isActive }.count
    }

    var ignoredApps: [ManagedApp] {
        apps.filter { $0.isIgnored }
    }

    var displayedApps: [ManagedApp] {
        let base: [ManagedApp]
        switch selectedSection {
        case .updates:
            base = apps.filter { ($0.hasUpdate || $0.phase.isActive || isFailed($0.phase)) && !$0.isIgnored }
        case .allApps:
            base = apps
        case .ignored:
            base = apps.filter { $0.isIgnored }
        case .channel(let channel):
            base = apps.filter { $0.effectiveChannel == channel }
        case .history:
            return []
        }

        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return base }
        return base.filter {
            $0.name.localizedCaseInsensitiveContains(query)
                || $0.bundleIdentifier.localizedCaseInsensitiveContains(query)
                || ($0.developerName?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    var selectedApp: ManagedApp? {
        guard let id = selectedAppID else { return nil }
        return apps.first(where: { $0.id == id })
    }

    func count(for channel: UpdateChannel) -> Int {
        apps.filter { $0.effectiveChannel == channel }.count
    }

    // MARK: - Full Scan & Update Discovery

    func scanAndCheckUpdates(forceRefreshCatalog: Bool = false) async {
        guard !isScanning else { return }
        isScanning = true
        scanStatusText = "Scanning Applications…"

        let scanned = await Task.detached(priority: .userInitiated) {
            AppScanner.scanInstalledApps()
        }.value

        // Preserve active phases & ignored flags across rescans
        let existingByID = Dictionary(uniqueKeysWithValues: apps.map { ($0.id, $0) })
        let merged: [ManagedApp] = scanned.map { fresh in
            var item = fresh
            item.isIgnored = ignoredBundleIDs.contains(item.bundleIdentifier)
            if let old = existingByID[item.id] {
                if old.phase.isActive {
                    item.phase = old.phase
                    item.updateInfo = old.updateInfo
                } else {
                    item.updateInfo = old.updateInfo
                }
            }
            return item
        }
        apps = merged

        if selectedAppID == nil, let first = displayedApps.first {
            selectedAppID = first.id
        }

        scanStatusText = "Loading update catalogs…"
        await HomebrewCaskChecker.shared.ensureLoaded(forceRefresh: forceRefreshCatalog)

        scanStatusText = "Checking \(merged.count) applications…"

        // Concurrent bounded discovery across Sparkle feeds & Homebrew Cask JSON
        let results: [(String, UpdateInfo?)] = await withTaskGroup(of: (String, UpdateInfo?).self) { group in
            for app in merged where !app.hasAppStoreReceipt {
                group.addTask {
                    let info = await Self.discoverUpdate(for: app)
                    return (app.id, info)
                }
            }
            var collected: [(String, UpdateInfo?)] = []
            for await pair in group {
                collected.append(pair)
            }
            return collected
        }

        let infoMap = Dictionary(uniqueKeysWithValues: results)
        for idx in apps.indices {
            let id = apps[idx].id
            if let fetched = infoMap[id] {
                apps[idx].updateInfo = fetched
            }
        }

        // Auto-select first updatable app if nothing selected or selection isn't visible
        if selectedSection == .updates {
            if let current = selectedAppID, displayedApps.contains(where: { $0.id == current }) {
                // Keep selection
            } else {
                selectedAppID = displayedApps.first?.id
            }
        } else if selectedAppID == nil {
            selectedAppID = displayedApps.first?.id
        }

        lastCheckedDate = Date()
        UserDefaults.standard.set(lastCheckedDate, forKey: Keys.lastCheckedDate)
        updateDockBadge()
        scanStatusText = ""
        isScanning = false
    }

    private nonisolated static func discoverUpdate(for app: ManagedApp) async -> UpdateInfo? {
        // 1. Prefer native Sparkle feed when available (includes authentic release notes)
        var sparkleInfo: UpdateInfo?
        if app.sparkleFeedURL != nil {
            sparkleInfo = await SparkleFeedChecker.checkUpdate(for: app)
        }

        // 2. Also consult Homebrew Cask API (adds SHA-256 or catches newer releases when Sparkle lags/fails)
        let caskInfo = await HomebrewCaskChecker.shared.lookupUpdate(for: app)

        switch (sparkleInfo, caskInfo) {
        case (let sp?, let ck?):
            let spNewerThanCk = VersionComparator.isNewer(
                candidateVersion: sp.latestVersion,
                candidateBuild: sp.latestBuild,
                thanInstalledVersion: ck.latestVersion,
                installedBuild: ck.latestBuild
            )
            let ckNewerThanSp = VersionComparator.isNewer(
                candidateVersion: ck.latestVersion,
                candidateBuild: ck.latestBuild,
                thanInstalledVersion: sp.latestVersion,
                installedBuild: sp.latestBuild
            )
            if ckNewerThanSp && !ck.isSelfManaged {
                return ck
            }
            // Prefer Sparkle when equal or newer (richer release notes), borrowing homepage from Cask if missing
            return UpdateInfo(
                latestVersion: sp.latestVersion,
                latestBuild: sp.latestBuild,
                channel: .sparkle,
                downloadURL: sp.downloadURL ?? ck.downloadURL,
                sha256: spNewerThanCk ? sp.sha256 : (sp.sha256 ?? ck.sha256),
                fileSizeBytes: sp.fileSizeBytes ?? ck.fileSizeBytes,
                releaseNotesHTML: sp.releaseNotesHTML,
                releaseNotesPlain: sp.releaseNotesPlain ?? ck.releaseNotesPlain,
                releaseDate: sp.releaseDate,
                homepageURL: sp.homepageURL ?? ck.homepageURL,
                caskToken: ck.caskToken,
                isInstallerPkg: sp.isInstallerPkg,
                isSelfManaged: sp.isSelfManaged
            )
        case (let sp?, nil):
            return sp
        case (nil, let ck?):
            return ck
        case (nil, nil):
            return nil
        }
    }

    // MARK: - Single App & One-Click Update All

    func update(appID: String, allowQueued: Bool = false) async {
        guard let idx = apps.firstIndex(where: { $0.id == appID }) else { return }
        let app = apps[idx]
        guard let info = app.updateInfo, app.canAutoInstall else { return }
        if app.phase.isActive {
            if !(allowQueued && app.phase == .queued) {
                return
            }
        }

        let previousVersion = app.installedVersion
        let targetVersion = info.latestVersion
        let relaunch = relaunchAfterUpdate
        let trash = moveReplacedToTrash

        setPhase(.queued, for: appID)

        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let installedNewVersion = try await AppUpdaterEngine.performUpdate(
                    for: app,
                    info: info,
                    relaunchIfRunning: relaunch,
                    moveReplacedToTrash: trash
                ) { [weak self] phase in
                    await MainActor.run {
                        self?.setPhase(phase, for: appID)
                    }
                }

                // Refresh icon cache & re-inspect updated bundle on disk
                AppIconCache.shared.invalidate(for: app.path)
                if let refreshed = AppScanner.inspectAppBundle(at: app.path),
                   let currentIdx = self.apps.firstIndex(where: { $0.id == appID }) {
                    var updatedApp = refreshed
                    updatedApp.updateInfo = self.apps[currentIdx].updateInfo
                    updatedApp.isIgnored = self.apps[currentIdx].isIgnored
                    updatedApp.phase = .completed
                    self.apps[currentIdx] = updatedApp
                } else {
                    self.setPhase(.completed, for: appID)
                }
                self.updateDockBadge()

                self.recordHistory(UpdateHistoryItem(
                    id: UUID(),
                    appName: app.name,
                    bundleIdentifier: app.bundleIdentifier,
                    appPath: app.path.path,
                    fromVersion: previousVersion,
                    toVersion: installedNewVersion.isEmpty ? targetVersion : installedNewVersion,
                    channel: info.channel,
                    date: Date(),
                    succeeded: true,
                    note: info.isInstallerPkg ? "Opened macOS Installer" : nil
                ))

                // Gently clear "Updated" status after a short beat so UI settles cleanly
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(2.5))
                    await MainActor.run {
                        if let i = self?.apps.firstIndex(where: { $0.id == appID }),
                           self?.apps[i].phase == .completed {
                            self?.apps[i].phase = .idle
                        }
                    }
                }
            } catch is CancellationError {
                self.setPhase(.idle, for: appID)
            } catch {
                self.setPhase(.failed(error.localizedDescription), for: appID)
                self.recordHistory(UpdateHistoryItem(
                    id: UUID(),
                    appName: app.name,
                    bundleIdentifier: app.bundleIdentifier,
                    appPath: app.path.path,
                    fromVersion: previousVersion,
                    toVersion: targetVersion,
                    channel: info.channel,
                    date: Date(),
                    succeeded: false,
                    note: error.localizedDescription
                ))
            }
            self.activeUpdateTasks.removeValue(forKey: appID)
        }

        activeUpdateTasks[appID] = task
        await task.value
    }

    func cancelUpdate(appID: String) {
        activeUpdateTasks[appID]?.cancel()
        activeUpdateTasks.removeValue(forKey: appID)
        if let idx = apps.firstIndex(where: { $0.id == appID }), apps[idx].phase.isActive {
            apps[idx].phase = .idle
        }
    }

    func cancelAllUpdates() {
        for (_, task) in activeUpdateTasks {
            task.cancel()
        }
        activeUpdateTasks.removeAll()
        for idx in apps.indices where apps[idx].phase.isActive {
            apps[idx].phase = .idle
        }
        isUpdatingAll = false
    }

    func updateAll() async {
        let targets = autoUpdatableApps.map(\.id)
        guard !targets.isEmpty, !isUpdatingAll else { return }
        isUpdatingAll = true

        for id in targets {
            setPhase(.queued, for: id)
        }

        // Run up to 2 app updates concurrently for fast throughput while keeping disk & UI calm
        let maxConcurrent = 2
        var remaining = targets
        var runningTasks: [Task<Void, Never>] = []

        while !remaining.isEmpty || !runningTasks.isEmpty {
            while runningTasks.count < maxConcurrent && !remaining.isEmpty && isUpdatingAll {
                let id = remaining.removeFirst()
                if let idx = apps.firstIndex(where: { $0.id == id }), apps[idx].phase == .queued {
                    let t = Task<Void, Never> { @MainActor [weak self] in
                        guard let self else { return }
                        await self.update(appID: id, allowQueued: true)
                    }
                    runningTasks.append(t)
                }
            }

            if let first = runningTasks.first {
                await first.value
                runningTasks.removeFirst()
            } else {
                break
            }
        }

        isUpdatingAll = false
        updateDockBadge()
    }

    func recheckSingleApp(appID: String) async {
        guard let idx = apps.firstIndex(where: { $0.id == appID }) else { return }
        let app = apps[idx]
        apps[idx].phase = .checking
        let info = await Self.discoverUpdate(for: app)
        if let refreshedIdx = apps.firstIndex(where: { $0.id == appID }) {
            apps[refreshedIdx].updateInfo = info
            apps[refreshedIdx].phase = .idle
        }
    }

    // MARK: - Ignore / Unignore & Utility Actions

    func toggleIgnore(appID: String) {
        guard let idx = apps.firstIndex(where: { $0.id == appID }) else { return }
        let bid = apps[idx].bundleIdentifier
        if ignoredBundleIDs.contains(bid) {
            ignoredBundleIDs.remove(bid)
            apps[idx].isIgnored = false
        } else {
            ignoredBundleIDs.insert(bid)
            apps[idx].isIgnored = true
        }
        UserDefaults.standard.set(Array(ignoredBundleIDs), forKey: Keys.ignored)
        updateDockBadge()
    }

    func updateDockBadge() {
        let count = updatableApps.count
        NSApp?.dockTile.badgeLabel = count > 0 ? "\(count)" : nil
    }

    func revealInFinder(_ app: ManagedApp) {
        NSWorkspace.shared.activateFileViewerSelecting([app.path])
    }

    func openApp(_ app: ManagedApp) {
        let cfg = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.openApplication(at: app.path, configuration: cfg)
    }

    func openAppStoreUpdates() {
        if let url = URL(string: "macappstore://showUpdatesPage") {
            NSWorkspace.shared.open(url)
        }
    }

    func clearHistory() {
        history.removeAll()
        UserDefaults.standard.removeObject(forKey: Keys.history)
    }

    func clearCatalogCache() async {
        await HomebrewCaskChecker.shared.clearCache()
    }

    // MARK: - Private Helpers

    private func setPhase(_ phase: AppUpdatePhase, for appID: String) {
        guard let idx = apps.firstIndex(where: { $0.id == appID }) else { return }
        apps[idx].phase = phase
    }

    private func isFailed(_ phase: AppUpdatePhase) -> Bool {
        if case .failed = phase { return true }
        return false
    }

    private func recordHistory(_ item: UpdateHistoryItem) {
        history.insert(item, at: 0)
        if history.count > 150 {
            history = Array(history.prefix(150))
        }
        if let encoded = try? JSONEncoder().encode(history) {
            UserDefaults.standard.set(encoded, forKey: Keys.history)
        }
    }

    private func scheduleBackgroundChecks() {
        backgroundTimerTask?.cancel()
        guard autoCheckIntervalHours > 0 else { return }
        let hours = autoCheckIntervalHours
        backgroundTimerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(hours * 3600))
                guard !Task.isCancelled else { break }
                await self?.scanAndCheckUpdates(forceRefreshCatalog: true)
            }
        }
    }
}
