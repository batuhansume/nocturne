import SwiftUI

struct MainContentView: View {
    @Bindable var coordinator: UpdateCoordinator
    @State private var columnVisibility: NavigationSplitViewVisibility = .all

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebarView
                .navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 250)
        } content: {
            contentColumnView
                .navigationSplitViewColumnWidth(min: 280, ideal: 330, max: 420)
        } detail: {
            detailColumnView
        }
        .navigationTitle(coordinator.selectedSection.title)
        .searchable(text: $coordinator.searchText, placement: .toolbar, prompt: "Search")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await coordinator.scanAndCheckUpdates(forceRefreshCatalog: true) }
                } label: {
                    Label("Check for Updates", systemImage: "arrow.clockwise")
                }
                .disabled(coordinator.isScanning)
                .help("Check for Updates (⌘R)")
            }

            if coordinator.isUpdatingAll {
                ToolbarSpacer(.fixed, placement: .primaryAction)
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        coordinator.cancelAllUpdates()
                    } label: {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Updating…")
                        }
                    }
                    .help("Click to cancel remaining updates")
                }
            } else if !coordinator.autoUpdatableApps.isEmpty {
                ToolbarSpacer(.fixed, placement: .primaryAction)
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task { await coordinator.updateAll() }
                    } label: {
                        Text("Update All (\(coordinator.autoUpdatableApps.count))")
                            .monospacedDigit()
                    }
                    .buttonStyle(.glassProminent)
                }
                .sharedBackgroundVisibility(.hidden)
            }
        }
        .onChange(of: coordinator.selectedSection) { _, newSection in
            if newSection != .history {
                if let sel = coordinator.selectedAppID,
                   coordinator.displayedApps.contains(where: { $0.id == sel }) {
                    return
                }
                coordinator.selectedAppID = coordinator.displayedApps.first?.id
            }
        }
    }

    // MARK: - Column 1: Native Liquid Glass Sidebar

    private var sidebarView: some View {
        List(selection: $coordinator.selectedSection) {
            Section {
                Label("Updates", systemImage: "arrow.down.circle")
                    .badge(coordinator.updatableApps.count)
                    .tag(SidebarSection.updates)

                Label("Applications", systemImage: "square.grid.2x2")
                    .tag(SidebarSection.allApps)

                Label("History", systemImage: "clock")
                    .tag(SidebarSection.history)

                if !coordinator.ignoredApps.isEmpty {
                    Label("Ignored", systemImage: "eye.slash")
                        .badge(coordinator.ignoredApps.count)
                        .tag(SidebarSection.ignored)
                } else {
                    Label("Ignored", systemImage: "eye.slash")
                        .tag(SidebarSection.ignored)
                }
            }

            Section("Sources") {
                ForEach(UpdateChannel.allCases, id: \.self) { channel in
                    if channel == .appStore {
                        Label {
                            Text(channel.displayName)
                        } icon: {
                            Image("AppStoreGlyph")
                                .renderingMode(.template)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(width: 15, height: 15)
                        }
                        .tag(SidebarSection.channel(channel))
                    } else {
                        Label(channel.displayName, systemImage: channel.systemImage)
                            .tag(SidebarSection.channel(channel))
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            sidebarStatusFooter
        }
    }

    private var sidebarStatusFooter: some View {
        VStack(alignment: .leading, spacing: 6) {
            if case .available(let release) = SelfUpdater.shared.state {
                Button {
                    Task { await SelfUpdater.shared.installSelfUpdate(release) }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.down.circle.fill")
                        Text("NOCTURNE \(release.version)")
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        Text("Update")
                            .fontWeight(.medium)
                    }
                    .font(.caption)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.small)
            }

            HStack(spacing: 6) {
                if coordinator.isScanning {
                    ProgressView()
                        .controlSize(.mini)
                    Text(coordinator.scanStatusText.isEmpty ? "Checking…" : coordinator.scanStatusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else if let date = coordinator.lastCheckedDate {
                    Text("Checked \(date, style: .relative) ago")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Text("Ready")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: - Column 2: Applications / Updates / History List

    @ViewBuilder
    private var contentColumnView: some View {
        if coordinator.selectedSection == .history {
            historyListView
        } else if coordinator.isScanning && coordinator.apps.isEmpty {
            VStack(spacing: 12) {
                ProgressView()
                    .controlSize(.regular)
                Text("Scanning Applications…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if coordinator.displayedApps.isEmpty {
            emptyListPlaceholder
        } else {
            List(coordinator.displayedApps, selection: $coordinator.selectedAppID) { app in
                AppListRowView(app: app) {
                    Task { await coordinator.update(appID: app.id) }
                }
                .tag(app.id)
                .contextMenu {
                    if app.hasUpdate && app.canAutoInstall {
                        Button("Update Now") {
                            Task { await coordinator.update(appID: app.id) }
                        }
                    }
                    Button("Check for Update") {
                        Task { await coordinator.recheckSingleApp(appID: app.id) }
                    }
                    Divider()
                    Button(app.isIgnored ? "Stop Ignoring" : "Ignore Updates") {
                        coordinator.toggleIgnore(appID: app.id)
                    }
                    Button("Reveal in Finder") {
                        coordinator.revealInFinder(app)
                    }
                }
            }
            .listStyle(.inset)
        }
    }

    @ViewBuilder
    private var emptyListPlaceholder: some View {
        if !coordinator.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            ContentUnavailableView.search(text: coordinator.searchText)
        } else {
            switch coordinator.selectedSection {
            case .updates:
                ContentUnavailableView {
                    Label("Up to Date", systemImage: "checkmark.circle")
                } description: {
                    Text("All \(coordinator.apps.count) installed applications are running their latest known versions.")
                } actions: {
                    Button("Check Again") {
                        Task { await coordinator.scanAndCheckUpdates(forceRefreshCatalog: true) }
                    }
                    .buttonStyle(.glass)
                }
            case .ignored:
                ContentUnavailableView(
                    "No Ignored Applications",
                    systemImage: "eye.slash",
                    description: Text("Applications you choose to ignore will appear here.")
                )
            default:
                ContentUnavailableView(
                    "No Applications",
                    systemImage: "square.grid.2x2",
                    description: Text("No applications matched this source.")
                )
            }
        }
    }

    private var historyListView: some View {
        Group {
            if coordinator.history.isEmpty {
                ContentUnavailableView(
                    "No Update History",
                    systemImage: "clock",
                    description: Text("Completed updates will be logged here.")
                )
            } else {
                List {
                    ForEach(coordinator.history) { item in
                        HStack(spacing: 12) {
                            Image(nsImage: AppIconCache.shared.icon(for: URL(fileURLWithPath: item.appPath)))
                                .resizable()
                                .interpolation(.high)
                                .aspectRatio(contentMode: .fit)
                                .frame(width: 32, height: 32)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.appName)
                                    .font(.body.weight(.medium))
                                    .lineLimit(1)
                                HStack(spacing: 4) {
                                    Text("\(item.fromVersion) → \(item.toVersion)")
                                        .monospacedDigit()
                                    if !item.succeeded, let note = item.note {
                                        Text("· \(note)")
                                            .foregroundStyle(.red)
                                    }
                                }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            }

                            Spacer(minLength: 8)

                            VStack(alignment: .trailing, spacing: 2) {
                                Image(systemName: item.succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                    .foregroundStyle(item.succeeded ? Color.secondary : Color.orange)
                                    .font(.caption)
                                Text(item.date, style: .relative)
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .padding(.vertical, 3)
                    }
                }
                .listStyle(.inset)
            }
        }
    }

    // MARK: - Column 3: Editorial Detail Inspector

    @ViewBuilder
    private var detailColumnView: some View {
        if coordinator.selectedSection == .history {
            ContentUnavailableView {
                Label("Update Log", systemImage: "clock")
            } description: {
                if coordinator.history.isEmpty {
                    Text("No updates have been installed by NOCTURNE yet.")
                } else {
                    Text("\(coordinator.history.filter(\.succeeded).count) successful updates recorded.")
                }
            } actions: {
                if !coordinator.history.isEmpty {
                    Button("Clear History") {
                        coordinator.clearHistory()
                    }
                    .buttonStyle(.glass)
                }
            }
        } else if let app = coordinator.selectedApp {
            AppDetailView(app: app, coordinator: coordinator)
        } else {
            ContentUnavailableView(
                "No Application Selected",
                systemImage: "moon.stars",
                description: Text("Select an application to inspect its version, release notes, and update source.")
            )
        }
    }
}
