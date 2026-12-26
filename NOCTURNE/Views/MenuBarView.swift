import SwiftUI

struct MenuBarView: View {
    let coordinator: UpdateCoordinator
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("NOCTURNE")
                        .font(.headline)
                    Text(statusSubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if coordinator.isUpdatingAll {
                    Button("Cancel") {
                        coordinator.cancelAllUpdates()
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                } else if !coordinator.autoUpdatableApps.isEmpty {
                    Button("Update All") {
                        Task { await coordinator.updateAll() }
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)

            Divider()

            // Body list
            let popoverApps = coordinator.apps.filter { ($0.hasUpdate || $0.phase.isActive || $0.phase.isFailed) && !$0.isIgnored }
            if popoverApps.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "checkmark.circle")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("All Apps Up to Date")
                        .font(.subheadline.weight(.medium))
                    Text("\(coordinator.apps.count) applications monitored")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(popoverApps) { app in
                            HStack(spacing: 10) {
                                Button {
                                    coordinator.selectedSection = .updates
                                    coordinator.selectedAppID = app.id
                                    openWindow(id: "main")
                                    NSApp.activate(ignoringOtherApps: true)
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(nsImage: AppIconCache.shared.icon(for: app.path))
                                            .resizable()
                                            .interpolation(.high)
                                            .aspectRatio(contentMode: .fit)
                                            .frame(width: 28, height: 28)

                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(app.name)
                                                .font(.subheadline.weight(.medium))
                                                .lineLimit(1)
                                            if app.phase.isActive {
                                                Text(app.phase.compactStatusText)
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                                    .monospacedDigit()
                                            } else if case .failed(let msg) = app.phase {
                                                Text(msg)
                                                    .font(.caption2)
                                                    .foregroundStyle(.red)
                                                    .lineLimit(1)
                                            } else if let info = app.updateInfo {
                                                Text("\(app.installedVersion) → \(info.cleanDisplayVersion)")
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                                    .monospacedDigit()
                                            }
                                        }
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Spacer(minLength: 6)

                                if app.phase.isActive {
                                    ProgressView()
                                        .controlSize(.small)
                                } else if app.phase.isFailed {
                                    Button("Retry") {
                                        Task { await coordinator.update(appID: app.id) }
                                    }
                                    .buttonStyle(.glass)
                                    .controlSize(.mini)
                                } else if app.canAutoInstall {
                                    Button("Update") {
                                        Task { await coordinator.update(appID: app.id) }
                                    }
                                    .buttonStyle(.glass)
                                    .controlSize(.mini)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                        }
                    }
                    .padding(.vertical, 6)
                }
                .frame(maxHeight: 280)
            }

            Divider()

            // Footer controls
            HStack(spacing: 8) {
                Button("Open NOCTURNE") {
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }
                .buttonStyle(.plain)
                .font(.caption)

                Spacer()

                Button {
                    Task { await coordinator.scanAndCheckUpdates(forceRefreshCatalog: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.plain)
                .disabled(coordinator.isScanning)
                .help("Check for Updates")

                Button("Quit") {
                    NSApp.terminate(nil)
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .frame(width: 320)
    }

    private var statusSubtitle: String {
        if coordinator.isScanning {
            return "Checking for updates…"
        }
        let count = coordinator.updatableApps.count
        if count == 0 {
            return "Everything is up to date"
        }
        return count == 1 ? "1 update available" : "\(count) updates available"
    }
}
