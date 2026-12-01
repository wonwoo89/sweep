import AppKit
import Observation
import SweepCore
import SwiftUI

enum Route: Hashable {
    case overview
    case category(JunkCategory)
    case large
    case apps
    case agents
}

enum AppSort: String, CaseIterable, Identifiable {
    case size = "크기", name = "이름", lastUsed = "오래 안 쓴 순"
    var id: String { rawValue }
}

@Observable @MainActor
final class Store {
    var route: Route? = .overview

    // MARK: Junk

    var results: [JunkCategory: ScanResult] = [:]
    var selection: [JunkCategory: Set<String>] = [:]
    var scanning: Set<JunkCategory> = []
    var cleaning = false
    var cleanProgress: String?
    /// 0…1 by bytes while cleaning, nil otherwise.
    var cleanFraction: Double?
    var lastReport: CleanReport?
    var hasFullDiskAccess = Permissions.hasFullDiskAccess()

    // MARK: Settings (persisted)

    var projectRoots: [String] {
        didSet { UserDefaults.standard.set(projectRoots, forKey: "projectRoots") }
    }
    var staleDays: Int {
        didSet { UserDefaults.standard.set(staleDays, forKey: "staleDays") }
    }
    var moveToTrash: Bool {
        didSet { UserDefaults.standard.set(moveToTrash, forKey: "moveToTrash") }
    }

    // MARK: Large files

    var largeItems: [CleanItem] = []
    var largeSelection: Set<String> = []
    var largeScanning = false
    var largeScanned = false
    var largeMinMB = 200
    var largeOlderDays = 0

    // MARK: Apps

    var apps: [InstalledApp] = []
    var appsLoading = false
    var appsSized = false
    var appSearch = ""
    var appSort: AppSort = .size
    var selectedAppID: String? {
        didSet { if oldValue != selectedAppID { Task { await loadPlan() } } }
    }
    var plan: [CleanItem] = []
    var planSelection: Set<String> = []
    var planLoading = false
    var appMessage: String?

    // MARK: Agents

    var agents: [LaunchItem] = []
    var agentsLoading = false
    var showAppleAgents = false
    var agentMessage: String?

    init() {
        let d = UserDefaults.standard
        projectRoots = d.stringArray(forKey: "projectRoots") ?? ProjectScanner.defaultRoots().map(Paths.tilde)
        staleDays = d.object(forKey: "staleDays") as? Int ?? 14
        moveToTrash = d.bool(forKey: "moveToTrash")
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.hasFullDiskAccess = Permissions.hasFullDiskAccess() }
        }
    }

    var scanOptions: ScanOptions {
        ScanOptions(projectRoots: projectRoots.map(Paths.expand), projectStaleDays: staleDays)
    }

    // MARK: - Junk scanning / cleaning

    var isScanning: Bool { !scanning.isEmpty }

    func scanAll() async {
        await withTaskGroup(of: Void.self) { group in
            for c in JunkCategory.allCases {
                group.addTask { await self.scan(c) }
            }
        }
    }

    func scan(_ c: JunkCategory) async {
        scanning.insert(c)
        let options = scanOptions
        let r = await Task.detached(priority: .userInitiated) { JunkScanner.scan(c, options: options) }.value
        results[c] = r
        selection[c] = Set(r.recommendedItems.map(\.id))
        scanning.remove(c)
    }

    func selectionBinding(_ c: JunkCategory) -> Binding<Set<String>> {
        Binding(get: { self.selection[c] ?? [] }, set: { self.selection[c] = $0 })
    }

    func selectedItems(_ c: JunkCategory) -> [CleanItem] {
        let sel = selection[c] ?? []
        return (results[c]?.items ?? []).filter { sel.contains($0.id) }
    }

    func selectedSize(_ c: JunkCategory) -> Int64 { selectedItems(c).reduce(0) { $0 + $1.size } }

    /// Categories included by the overview's "clean" button (Trash only when explicitly selected in its page).
    var overviewCategories: [JunkCategory] { JunkCategory.defaultClean }

    var overviewSelectedSize: Int64 { overviewCategories.reduce(0) { $0 + selectedSize($1) } }
    var overviewSelectedCount: Int { overviewCategories.reduce(0) { $0 + selectedItems($1).count } }

    func clean(_ categories: [JunkCategory]) async {
        var items = categories.flatMap(selectedItems)
        if moveToTrash {
            for i in items.indices where items[i].removal == .delete && !items[i].url.path.contains("/.Trash/") {
                items[i].removal = .trash
            }
        }
        lastReport = await run(items)
        await withTaskGroup(of: Void.self) { group in
            for c in categories { group.addTask { await self.scan(c) } }
        }
    }

    /// Runs `Cleaner` off the main thread with progress.
    private func run(_ items: [CleanItem]) async -> CleanReport {
        await runGroups(items.map { [$0] })
    }

    /// Like `run`, but each group's first item must succeed before the rest of the group is touched.
    private func runGroups(_ groups: [[CleanItem]]) async -> CleanReport {
        cleaning = true
        cleanFraction = 0
        defer {
            cleaning = false
            cleanProgress = nil
            cleanFraction = nil
        }
        // Bytes removed before item i, so the ring reflects freed space rather than item count.
        let items = groups.flatMap { $0 }
        let total = max(1, items.reduce(Int64(0)) { $0 + $1.size })
        var before: [Int64] = []
        var acc: Int64 = 0
        for item in items {
            before.append(acc)
            acc += item.size
        }
        let report = await Task.detached(priority: .userInitiated) {
            Cleaner.cleanGroups(groups) { i, n, item in
                let fraction = Double(before[i]) / Double(total)
                Task { @MainActor in
                    guard self.cleaning else { return }
                    self.cleanProgress = "[\(i + 1)/\(n)] \(item.name)"
                    self.cleanFraction = fraction
                }
            }
        }.value
        cleanFraction = 1
        try? await Task.sleep(for: .milliseconds(350))
        return report
    }

    // MARK: - Large files

    func scanLarge() async {
        largeScanning = true
        let opts = LargeFileOptions(minSize: Int64(largeMinMB) * 1_000_000,
                                    olderThanDays: largeOlderDays > 0 ? largeOlderDays : nil)
        largeItems = await Task.detached(priority: .userInitiated) { LargeFileScanner.scan(opts) }.value
        largeSelection = []
        largeScanning = false
        largeScanned = true
    }

    var largeSelectedItems: [CleanItem] { largeItems.filter { largeSelection.contains($0.id) } }

    func trashLarge() async {
        let items = largeSelectedItems
        lastReport = await run(items)
        let removed = Set(lastReport?.removed.map(\.id) ?? [])
        largeItems.removeAll { removed.contains($0.id) }
        largeSelection.subtract(removed)
    }

    // MARK: - Apps

    func loadApps() async {
        appsLoading = true
        apps = await Task.detached { AppUninstaller.listApps(withSizes: false) }.value
        appsLoading = false
        let unsized = apps
        let sized = await Task.detached(priority: .utility) {
            let sizes = DiskUsage.sizes(of: unsized.map(\.url))
            return zip(unsized, sizes).map { app, size in
                var a = app
                a.size = size
                return a
            }
        }.value
        apps = sized
        appsSized = true
    }

    var visibleApps: [InstalledApp] {
        var list = apps
        let q = appSearch.trimmingCharacters(in: .whitespaces).lowercased()
        if !q.isEmpty {
            list = list.filter { $0.name.lowercased().contains(q) || ($0.bundleID?.lowercased().contains(q) ?? false) }
        }
        switch appSort {
        case .size: list.sort { $0.size > $1.size }
        case .name: break
        case .lastUsed: list.sort { ($0.lastUsed ?? .distantPast) < ($1.lastUsed ?? .distantPast) }
        }
        return list
    }

    var selectedApp: InstalledApp? { apps.first { $0.id == selectedAppID } }

    func loadPlan() async {
        // Keep the result message when selection is cleared after an uninstall.
        guard let app = selectedApp else {
            plan = []
            return
        }
        appMessage = nil
        planLoading = true
        let p = await Task.detached { AppUninstaller.plan(for: app) }.value
        guard app.id == selectedAppID else { return }
        plan = p
        planSelection = Set(p.filter(\.recommended).map(\.id))
        planLoading = false
    }

    var planSelectedItems: [CleanItem] { plan.filter { planSelection.contains($0.id) } }

    func uninstallSelected() async {
        guard let app = selectedApp else { return }
        do { try AppUninstaller.validate(app) } catch {
            appMessage = error.localizedDescription
            return
        }
        let report = await run(planSelectedItems)
        lastReport = report
        if report.failures.isEmpty {
            appMessage = "\(app.name) 제거 완료 — \(DiskUsage.format(report.trashed)) 휴지통으로 이동"
        } else {
            appMessage = "\(report.failures.count)개 항목 실패: " + report.failures.map { "\($0.item.name) (\($0.reason))" }.joined(separator: ", ")
        }
        if !FileManager.default.fileExists(atPath: app.url.path) {
            apps.removeAll { $0.id == app.id }
            checkedApps.remove(app.id)
            selectedAppID = nil
        } else {
            await loadPlan()
        }
    }

    // MARK: - Batch uninstall

    /// Apps ticked for batch removal (protected apps can't be ticked).
    var checkedApps: Set<String> = [] {
        didSet {
            batchPlans = batchPlans.filter { checkedApps.contains($0.key) }
            Task { await loadBatchPlans() }
        }
    }
    /// app id -> full plan (bundle + leftovers); recommended items are what gets removed.
    var batchPlans: [String: [CleanItem]] = [:]
    var batchLoading: Set<String> = []

    func toggleChecked(_ app: InstalledApp) {
        guard !app.isProtected else { return }
        if checkedApps.contains(app.id) { checkedApps.remove(app.id) } else { checkedApps.insert(app.id) }
    }

    var checkedAppList: [InstalledApp] {
        apps.filter { checkedApps.contains($0.id) }.sorted { batchSize($0) > batchSize($1) }
    }

    func batchItems(_ app: InstalledApp) -> [CleanItem] { (batchPlans[app.id] ?? []).filter(\.recommended) }

    func batchSize(_ app: InstalledApp) -> Int64 {
        batchPlans[app.id] == nil ? app.size : batchItems(app).reduce(0) { $0 + $1.size }
    }

    var batchTotalSize: Int64 { checkedAppList.reduce(0) { $0 + batchSize($1) } }

    func isRunning(_ app: InstalledApp) -> Bool {
        guard let b = app.bundleID else { return false }
        return !NSRunningApplication.runningApplications(withBundleIdentifier: b).isEmpty
    }

    private func loadBatchPlans() async {
        let pending = apps.filter { checkedApps.contains($0.id) && batchPlans[$0.id] == nil && !batchLoading.contains($0.id) }
        guard !pending.isEmpty else { return }
        batchLoading.formUnion(pending.map(\.id))
        await withTaskGroup(of: (String, [CleanItem]).self) { group in
            for app in pending {
                group.addTask { (app.id, await Task.detached { AppUninstaller.plan(for: app) }.value) }
            }
            for await (id, plan) in group {
                if checkedApps.contains(id) { batchPlans[id] = plan }
                batchLoading.remove(id)
            }
        }
    }

    /// Removes every ticked app (bundle first, then its recommended leftovers). Running apps are skipped.
    func uninstallChecked() async {
        appMessage = nil
        var groups: [(InstalledApp, [CleanItem])] = []
        var skipped: [String] = []
        for app in checkedAppList {
            do { try AppUninstaller.validate(app) } catch {
                skipped.append(app.name)
                continue
            }
            let plan: [CleanItem]
            if let p = batchPlans[app.id] {
                plan = p
            } else {
                plan = await Task.detached { AppUninstaller.plan(for: app) }.value
            }
            groups.append((app, plan.filter(\.recommended)))
        }
        let report = await runGroups(groups.map(\.1))
        lastReport = report

        let removed = groups.map(\.0).filter { !FileManager.default.fileExists(atPath: $0.url.path) }
        let removedIDs = Set(removed.map(\.id))
        apps.removeAll { removedIDs.contains($0.id) }
        checkedApps.subtract(removedIDs)
        if let s = selectedAppID, removedIDs.contains(s) { selectedAppID = nil }

        var parts: [String] = []
        if !removed.isEmpty {
            parts.append("\(removed.count)개 앱 제거 완료 — \(DiskUsage.format(report.trashed)) 휴지통으로 이동")
        }
        if !skipped.isEmpty { parts.append("실행 중이라 건너뜀: \(skipped.joined(separator: ", "))") }
        let failedApps = Set(report.failures.map(\.item.url.path)).intersection(groups.map(\.0.url.path))
        if !failedApps.isEmpty {
            parts.append("본체를 옮기지 못함: " + groups.map(\.0).filter { failedApps.contains($0.url.path) }.map(\.name).joined(separator: ", "))
        } else if !report.failures.isEmpty {
            parts.append("관련 파일 \(report.failures.count)개 실패")
        }
        appMessage = parts.joined(separator: " · ")
    }

    // MARK: - Agents

    func loadAgents() async {
        agentsLoading = true
        agents = await Task.detached { LaunchAgents.list() }.value
        agentsLoading = false
    }

    var visibleAgents: [LaunchItem] { showAppleAgents ? agents : agents.filter { !$0.isApple } }

    enum AgentAction { case disable, enable, remove }

    func perform(_ action: AgentAction, on item: LaunchItem) async {
        agentMessage = nil
        let result: Result<Void, Error> = await Task.detached {
            Result {
                switch action {
                case .disable: try LaunchAgents.disable(item)
                case .enable: try LaunchAgents.enable(item)
                case .remove: try LaunchAgents.remove(item)
                }
            }
        }.value
        if case .failure(let e) = result { agentMessage = e.localizedDescription }
        await loadAgents()
    }
}

/// App icons are expensive to load; cache by path.
@MainActor
enum Icons {
    private static var cache: [String: NSImage] = [:]

    /// App icon when the item belongs to an installed app (caches named by bundle id), else the file icon.
    static func icon(for item: CleanItem) -> NSImage {
        if let id = item.detail, !id.contains("/"), id.contains("."), let key = Optional("app:" + id) {
            if let i = cache[key] { return i }
            if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                let i = NSWorkspace.shared.icon(forFile: app.path)
                cache[key] = i
                return i
            }
        }
        return icon(item.url)
    }

    static func icon(_ url: URL) -> NSImage {
        if let i = cache[url.path] { return i }
        let i = NSWorkspace.shared.icon(forFile: url.path)
        cache[url.path] = i
        return i
    }
}

extension CleanItem {
    var sortDate: Date { lastUsed ?? .distantPast }
}

func formatDate(_ d: Date?) -> String {
    guard let d else { return "—" }
    return d.formatted(.dateTime.year().month(.twoDigits).day(.twoDigits))
}

func reveal(_ url: URL) {
    NSWorkspace.shared.activateFileViewerSelecting([url])
}
