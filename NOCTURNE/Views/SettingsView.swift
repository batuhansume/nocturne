import SwiftUI
import ServiceManagement

struct SettingsView: View {
    @Bindable var coordinator: UpdateCoordinator
    @State private var selfUpdater = SelfUpdater.shared
    @State private var launchAtLogin: Bool = (SMAppService.mainApp.status == .enabled)
    @State private var cacheClearedNotice = false

    var body: some View {
        Form {
            Section("General") {
                Toggle("Launch NOCTURNE at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in
                        do {
                            if enabled {
                                try SMAppService.mainApp.register()
                            } else {
                                try SMAppService.mainApp.unregister()
                            }
                        } catch {
                            launchAtLogin = (SMAppService.mainApp.status == .enabled)
                        }
                    }

                Picker("Check for app updates", selection: $coordinator.autoCheckIntervalHours) {
                    Text("Every hour").tag(1)
                    Text("Every 6 hours").tag(6)
                    Text("Every 12 hours").tag(12)
                    Text("Daily").tag(24)
                    Text("Manually").tag(0)
                }
            }

            Section("Installation") {
                Toggle("Reopen updated apps automatically", isOn: $coordinator.relaunchAfterUpdate)
                Toggle("Move replaced app versions to Trash", isOn: $coordinator.moveReplacedToTrash)
            }

            Section("NOCTURNE Software Update") {
                Toggle("Automatically check for NOCTURNE updates", isOn: $selfUpdater.autoCheckSelfUpdates)

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("NOCTURNE \(selfUpdater.currentVersion)")
                        selfUpdateSubtitle
                    }
                    Spacer()
                    selfUpdateActionButton
                }

                HStack(spacing: 4) {
                    Text("Developed by Batuhan Süme")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Link("@batuhansume", destination: URL(string: "https://github.com/batuhansume")!)
                        .font(.caption)
                    Spacer()
                    Link("GitHub Repository", destination: URL(string: "https://github.com/batuhansume/nocturne")!)
                        .font(.caption)
                }
            }

            Section("Data") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Update Catalog Cache")
                        Text("Refreshes Homebrew Cask metadata on next check.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(cacheClearedNotice ? "Cleared" : "Clear Cache") {
                        Task {
                            await coordinator.clearCatalogCache()
                            cacheClearedNotice = true
                            try? await Task.sleep(for: .seconds(2))
                            cacheClearedNotice = false
                        }
                    }
                    .buttonStyle(.glass)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 460, height: 420)
    }

    @ViewBuilder
    private var selfUpdateSubtitle: some View {
        switch selfUpdater.state {
        case .idle:
            Text("Checks official GitHub Releases for new NOCTURNE versions.")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .checking:
            Text("Checking GitHub Releases…")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .upToDate:
            Text("NOCTURNE is up to date.")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .available(let release):
            Text("Version \(release.version) is available.")
                .font(.caption)
                .foregroundStyle(.primary)
        case .downloading(let progress):
            Text("Downloading update (\(Int(progress * 100))%)…")
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        case .installing:
            Text("Verifying signature and preparing relaunch…")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .notConfigured:
            Text("Set NOCTURNEGitHubRepo in Info.plist after publishing on GitHub.")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .failed(let msg):
            Text(msg)
                .font(.caption)
                .foregroundStyle(.red)
                .lineLimit(2)
        }
    }

    @ViewBuilder
    private var selfUpdateActionButton: some View {
        switch selfUpdater.state {
        case .checking, .downloading, .installing:
            ProgressView()
                .controlSize(.small)
        case .available(let release):
            Button("Update & Relaunch") {
                Task { await selfUpdater.installSelfUpdate(release) }
            }
            .buttonStyle(.glassProminent)
        default:
            Button("Check Now") {
                Task { await selfUpdater.checkForUpdates(silentIfUpToDate: false) }
            }
            .buttonStyle(.glass)
        }
    }
}
