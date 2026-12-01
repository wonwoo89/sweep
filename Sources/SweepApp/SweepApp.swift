import AppKit
import SweepCore
import SwiftUI

@main
struct SweepApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var store = Store()
    @State private var monitor = SystemMonitor()
    @State private var updater = Updater.shared
    @AppStorage(MenuBarPrefs.showKey) private var showMenuBar = true

    var body: some Scene {
        Window("Sweep", id: "main") {
            ContentView()
                .environment(store)
                .environment(updater)
                .frame(minWidth: 980, minHeight: 640)
                .onAppear {
                    if let dir = SnapshotRunner.outputDir { SnapshotRunner.run(store: store, monitor: monitor, updater: updater, dir: dir) }
                }
        }
        .windowStyle(.hiddenTitleBar)
        .windowBackgroundDragBehavior(.enabled)
        .defaultSize(width: 1120, height: 740)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("업데이트 확인…") { updater.checkFromUser() }
                    .disabled(!updater.isConfigured)
            }
            CommandGroup(after: .newItem) {
                Button("다시 스캔") { Task { await store.scanAll() } }
                    .keyboardShortcut("r")
                    .disabled(store.isScanning)
            }
        }

        MenuBarExtra(isInserted: $showMenuBar) {
            MenuBarPanel()
                .environment(store)
                .environment(monitor)
                .environment(updater)
        } label: {
            Image(systemName: "sparkles")
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView().environment(store).environment(updater)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if SnapshotRunner.outputDir == nil { Updater.shared.startAutomaticChecks() }
    }

    /// Keep running in the menu bar after the main window closes (when the menu bar item is enabled).
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !MenuBarPrefs.showMenuBar
    }
}

enum MenuBarPrefs {
    static let showKey = "showMenuBar"
    static var showMenuBar: Bool { UserDefaults.standard.object(forKey: showKey) as? Bool ?? true }
}

struct ContentView: View {
    @Environment(Store.self) private var store
    @Environment(Updater.self) private var updater

    var body: some View {
        @Bindable var updater = updater
        HStack(spacing: 0) {
            Sidebar()
            Rectangle().fill(Color.white.opacity(0.06)).frame(width: 1)
            Group {
                switch store.route ?? .overview {
                case .overview: OverviewView()
                case .category(let c): CategoryView(category: c).id(c)
                case .large: LargeFilesView()
                case .apps: AppsView()
                case .agents: AgentsView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .foregroundStyle(.white)
        .background(Theme.background)
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
        .focusEffectDisabled()
        .tint(Theme.accent)
        .task {
            if store.results.isEmpty && SnapshotRunner.outputDir == nil { await store.scanAll() }
        }
        .sheet(isPresented: $updater.showSheet) {
            UpdateSheet().environment(updater).environment(store)
        }
        .onChange(of: store.cleaning) { _, cleaning in
            if !cleaning { NotificationCenter.default.post(name: .sweepCleaned, object: nil) }
        }
    }
}
