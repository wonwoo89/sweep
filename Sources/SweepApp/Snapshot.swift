import AppKit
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

    static func run(store: Store, monitor: SystemMonitor, dir: String) {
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

            // Menu bar panel (rendered offscreen).
            monitor.start()
            try? await Task.sleep(for: .seconds(4.5))
            let panel = MenuBarPanel().environment(store).environment(monitor)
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
        guard let win = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }),
              let frameView = win.contentView?.superview else { return }
        let bounds = frameView.bounds
        guard let rep = frameView.bitmapImageRepForCachingDisplay(in: bounds) else { return }
        frameView.cacheDisplay(in: bounds, to: rep)
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: file))
        }
    }
}
