import SwiftUI

struct AppDetailView: View {
    let app: ManagedApp
    let coordinator: UpdateCoordinator

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                headerSection
                actionSection

                if let errorMsg = failureMessage {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                            .padding(.top, 1)
                        Text(errorMsg)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }

                Divider()

                releaseNotesSection

                Divider()

                quietMetadataFooter
            }
            .padding(28)
            .frame(maxWidth: 740, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Hero Header (Real High-Res macOS Icon + Clean Typography)

    private var headerSection: some View {
        HStack(alignment: .center, spacing: 18) {
            Image(nsImage: AppIconCache.shared.icon(for: app.path))
                .resizable()
                .interpolation(.high)
                .antialiased(true)
                .aspectRatio(contentMode: .fit)
                .frame(width: 68, height: 68)

            VStack(alignment: .leading, spacing: 5) {
                Text(app.name)
                    .font(.title.weight(.semibold))
                    .lineLimit(2)

                HStack(spacing: 6) {
                    if app.hasUpdate, let info = app.updateInfo {
                        Text("\(app.installedVersion) → \(info.cleanDisplayVersion)")
                            .fontWeight(.medium)
                            .foregroundStyle(.primary)
                        if let size = info.formattedSize {
                            Text("·")
                            Text(size)
                        }
                    } else {
                        Text("Version \(app.installedVersion)")
                        if !app.isIgnored {
                            Text("·")
                            Text("Up to Date")
                        } else {
                            Text("·")
                            Text("Ignored")
                        }
                    }
                    Text("·")
                    Text(app.architecture)
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            }

            Spacer(minLength: 0)
        }
    }

    // MARK: - Native macOS 27 Liquid Glass Action Bar

    @ViewBuilder
    private var actionSection: some View {
        if app.phase.isActive {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Text(app.phase.statusText)
                        .font(.subheadline.weight(.medium))
                        .monospacedDigit()
                    Spacer()
                    if case .downloading(_, let received, let total, let bps) = app.phase, total > 0 {
                        let speedSuffix = bps >= 100_000 ? String(format: " · %.1f MB/s", bps / 1_000_000.0) : ""
                        Text("\(formatBytes(received)) of \(formatBytes(total))\(speedSuffix)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    if case .queued = app.phase {
                        Button("Cancel") {
                            coordinator.cancelUpdate(appID: app.id)
                        }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                    } else if case .downloading = app.phase {
                        Button("Cancel") {
                            coordinator.cancelUpdate(appID: app.id)
                        }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                    }
                }
                if let progress = app.phase.numericProgress {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                }
            }
            .padding(.vertical, 4)
        } else {
            GlassEffectContainer(spacing: 10) {
                HStack(spacing: 10) {
                    if app.hasUpdate && app.canAutoInstall {
                        Button {
                            Task { await coordinator.update(appID: app.id) }
                        } label: {
                            Text(app.updateInfo?.isInstallerPkg == true ? "Download Installer" : "Update")
                                .padding(.horizontal, 8)
                        }
                        .buttonStyle(.glassProminent)
                        .controlSize(.large)
                    } else if app.hasAppStoreReceipt {
                        Button("Open App Store") {
                            coordinator.openAppStoreUpdates()
                        }
                        .buttonStyle(.glass)
                        .controlSize(.large)
                    } else {
                        Button("Open") {
                            coordinator.openApp(app)
                        }
                        .buttonStyle(.glass)
                        .controlSize(.large)
                    }

                    Button(app.isIgnored ? "Stop Ignoring" : "Ignore") {
                        coordinator.toggleIgnore(appID: app.id)
                    }
                    .buttonStyle(.glass)
                    .controlSize(.large)

                    Menu {
                        Button("Check for Update") {
                            Task { await coordinator.recheckSingleApp(appID: app.id) }
                        }
                        Button("Reveal in Finder") {
                            coordinator.revealInFinder(app)
                        }
                        if let home = app.updateInfo?.homepageURL {
                            Button("Visit Website") {
                                NSWorkspace.shared.open(home)
                            }
                        }
                        if let dl = app.updateInfo?.downloadURL {
                            Divider()
                            Button("Copy Download URL") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(dl.absoluteString, forType: .string)
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.glass)
                    .controlSize(.large)
                    .menuIndicator(.hidden)
                }
            }
        }
    }

    // MARK: - Editorial Release Notes

    private var releaseNotesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(app.hasUpdate ? "What’s New" : "Release Information")
                    .font(.headline)
                Spacer()
                if let date = app.updateInfo?.releaseDate {
                    Text(date, format: .dateTime.month(.abbreviated).day().year())
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if let notes = app.updateInfo?.releaseNotesPlain, !notes.isEmpty {
                Text(notes)
                    .font(.body)
                    .foregroundStyle(.primary.opacity(0.88))
                    .lineSpacing(4)
                    .textSelection(.enabled)
            } else if app.hasAppStoreReceipt {
                Text("Managed by the Mac App Store. Open the App Store Updates tab to install signed App Store updates.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .lineSpacing(4)
            } else if app.updateInfo?.isSelfManaged == true {
                Text("\(app.name) manages updates through its built-in updater or proprietary launcher.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .lineSpacing(4)
            } else {
                Text("No release notes were published for this version.")
                    .font(.body)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Quiet Single-Block Technical Footnote (Zero AI-Slop Cards)

    private var quietMetadataFooter: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 20, verticalSpacing: 8) {
            GridRow {
                Text("Source")
                    .foregroundStyle(.tertiary)
                    .gridColumnAlignment(.trailing)
                Text(sourceDetailText)
                    .foregroundStyle(.secondary)
            }

            if let dev = app.developerName {
                GridRow {
                    Text("Developer")
                        .foregroundStyle(.tertiary)
                    Text(app.developerTeamID.map { "\(dev) (\($0))" } ?? dev)
                        .foregroundStyle(.secondary)
                }
            }

            GridRow {
                Text("Bundle ID")
                    .foregroundStyle(.tertiary)
                Text(app.bundleIdentifier)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            GridRow {
                Text("Location")
                    .foregroundStyle(.tertiary)
                Button(app.path.path) {
                    coordinator.revealInFinder(app)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .underline(false)
            }
        }
        .font(.caption)
    }

    private var sourceDetailText: String {
        switch app.effectiveChannel {
        case .sparkle:
            return "Sparkle Appcast"
        case .homebrewCask:
            if let token = app.updateInfo?.caskToken {
                return "Homebrew Cask API (\(token))"
            }
            return "Homebrew Cask API"
        case .appStore:
            return "Mac App Store"
        case .external:
            return "External / Self-managed"
        }
    }

    private var failureMessage: String? {
        if case .failed(let msg) = app.phase { return msg }
        return nil
    }

    private func formatBytes(_ bytes: Int64) -> String {
        let fmt = ByteCountFormatter()
        fmt.allowedUnits = [.useMB, .useGB]
        fmt.countStyle = .file
        return fmt.string(fromByteCount: bytes)
    }
}
