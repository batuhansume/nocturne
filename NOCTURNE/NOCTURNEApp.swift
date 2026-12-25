import SwiftUI

@main
struct NOCTURNEApp: App {
    @State private var coordinator = UpdateCoordinator()

    var body: some Scene {
        Window("NOCTURNE", id: "main") {
            MainContentView(coordinator: coordinator)
                .frame(minWidth: 920, minHeight: 580)
                .containerBackground(.ultraThinMaterial, for: .window)
                .task {
                    if coordinator.apps.isEmpty {
                        await coordinator.scanAndCheckUpdates()
                    }
                    await SelfUpdater.shared.checkIfEnabledOnLaunch()
                }
        }
        .windowStyle(.automatic)
        .windowToolbarStyle(.unified(showsTitle: true))
        .defaultSize(width: 1080, height: 690)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for NOCTURNE Updates…") {
                    Task { await SelfUpdater.shared.checkForUpdates(silentIfUpToDate: false) }
                    NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
                }

                Divider()

                Button("Check for App Updates…") {
                    Task { await coordinator.scanAndCheckUpdates(forceRefreshCatalog: true) }
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(coordinator.isScanning)

                Button("Update All") {
                    Task { await coordinator.updateAll() }
                }
                .keyboardShortcut("u", modifiers: [.command, .shift])
                .disabled(coordinator.autoUpdatableApps.isEmpty || coordinator.isUpdatingAll)
            }
        }

        MenuBarExtra {
            MenuBarView(coordinator: coordinator)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: coordinator.updatableApps.isEmpty ? "moon.stars" : "moon.stars.fill")
                if !coordinator.updatableApps.isEmpty {
                    Text("\(coordinator.updatableApps.count)")
                        .monospacedDigit()
                }
            }
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView(coordinator: coordinator)
        }
    }
}
