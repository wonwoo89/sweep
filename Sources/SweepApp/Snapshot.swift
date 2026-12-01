import AppKit
import SweepCore
import SwiftUI

/// Debug aid: `SweepApp --snapshot <dir>` scans (read-only), renders every page of the real window
/// to PNG in light and dark mode, then exits. Lets the UI be checked without Screen Recording permission.
@MainActor
enum SnapshotRunner {
    static var outputDir: String? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    static func run(store: Store, monitor: SystemMonitor, updater: Updater, dir: String) {
        Task { @MainActor in
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            async let junk: Void = store.scanAll()
            async let apps: Void = store.loadApps()
            async let agents: Void = store.loadAgents()
            async let large: Void = store.scanLarge()
            _ = await (junk, apps, agents, large)
            store.selectedAppID = store.visibleApps.first { !$0.isProtected }?.id
            try? await Task.sleep(for: .seconds(2))

            let routes: [(String, Route)] = [
                ("overview", .overview), ("caches", .category(.userCaches)), ("projects", .category(.projects)),
                ("trash", .category(.trash)), ("large", .large), ("apps", .apps), ("agents", .agents),
            ]
            for (appearance, suffix) in [(NSAppearance.Name.darkAqua, "dark")] {
                NSApp.appearance = NSAppearance(named: appearance)
                for (name, route) in routes {
                    store.route = route
                    try? await Task.sleep(for: .seconds(1.2))
                    capture("\(dir)/\(name)-\(suffix).png")
                }
            }
            // Busy states (simulated; nothing is removed).
            store.route = .overview
            store.cleaning = true
            store.cleanFraction = 0.37
            store.cleanProgress = "[92/177] next-FECH-1874/node_modules"
            try? await Task.sleep(for: .seconds(1.2))
            capture("\(dir)/cleaning-dark.png")
            store.cleaning = false
            store.cleanFraction = nil
            store.cleanProgress = nil
            store.scanning.insert(.userLogs)
            try? await Task.sleep(for: .seconds(1.2))
            capture("\(dir)/scanning-dark.png")
            store.scanning.remove(.userLogs)

            // Batch uninstall panel (apps only ticked, nothing removed).
            store.route = .apps
            store.checkedApps = Set(store.visibleApps.filter { !$0.isProtected }.prefix(4).map(\.id))
            try? await Task.sleep(for: .seconds(4))
            capture("\(dir)/apps-batch-dark.png")
            store.checkedApps = []

            // Update sheet with a sample release (nothing is downloaded).
            updater.simulateAvailable(ReleaseInfo(
                version: SemVer("9.9.9")!, tag: "v9.9.9",
                notes: "## 주요 변경\n- **자동 업데이트**: 새 버전을 앱에서 바로 설치\n- 서명 검증 후 교체\n\n```\ncode fence\n```",
                pageURL: URL(string: "https://github.com")!, dmgURL: URL(string: "https://github.com/a.dmg")!,
                signatureURL: nil, publishedAt: Date()))
            store.route = .overview
            try? await Task.sleep(for: .seconds(1.2))
            capture("\(dir)/update-sidebar-dark.png")
            updater.showSheet = true
            try? await Task.sleep(for: .seconds(1.5))
            if let sheet = NSApp.windows.first(where: { $0.isSheet && $0.isVisible }) { capture(sheet, "\(dir)/update-sheet-dark.png") }
            updater.showSheet = false
            try? await Task.sleep(for: .seconds(0.8))

            // Menu bar panel (rendered offscreen).
            monitor.start()
            try? await Task.sleep(for: .seconds(4.5))
            let panel = MenuBarPanel().environment(store).environment(monitor).environment(updater)
            let r = ImageRenderer(content: panel)
            r.scale = 2
            if let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: "\(dir)/menubar-dark.png"))
            }
            monitor.stop()
            NSApp.terminate(nil)
        }
    }

    private static func capture(_ file: String) {
        guard let win = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil && !$0.isSheet }) else { return }
        capture(win, file)
    }

    private static func capture(_ win: NSWindow, _ file: String) {
        guard let frameView = win.contentView?.superview else { return }
        let bounds = frameView.bounds
        guard let rep = frameView.bitmapImageRepForCachingDisplay(in: bounds) else { return }
        frameView.cacheDisplay(in: bounds, to: rep)
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: file))
        }
    }
}
