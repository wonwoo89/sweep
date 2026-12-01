import AppKit
import CoreServices
import Foundation

public struct InstalledApp: Identifiable, Hashable, Codable, Sendable {
    public var id: String { url.path }
    public let url: URL
    public let name: String
    public let bundleID: String?
    public let version: String?
    public var size: Int64
    public let lastUsed: Date?

    /// Apple apps that ship with macOS (protected by SIP or required by the system).
    public var isProtected: Bool {
        guard let b = bundleID else { return false }
        return AppUninstaller.protectedBundleIDs.contains(b)
            || url.resolvingSymlinksInPath().path.hasPrefix("/System/")
    }
}

public enum AppUninstallError: Error, LocalizedError {
    case protected(String)
    case running(String)
    case notFound(String)
    case ambiguous(String, [String])

    public var errorDescription: String? {
        switch self {
        case .protected(let n): "\(n) 은(는) macOS 기본 앱이라 제거할 수 없습니다."
        case .running(let n): "\(n) 이(가) 실행 중입니다. 먼저 종료하세요."
        case .notFound(let q): "'\(q)' 와 일치하는 앱이 없습니다."
        case .ambiguous(let q, let names): "'\(q)' 와 일치하는 앱이 여러 개입니다: \(names.joined(separator: ", "))"
        }
    }
}

public enum AppUninstaller {
    static let protectedBundleIDs: Set<String> = [
        "com.apple.Safari", "com.apple.finder", "com.apple.systempreferences", "com.apple.AppStore",
    ]

    public static let searchDirs: [URL] = [URL(fileURLWithPath: "/Applications"), Paths.inHome("Applications")]

    // MARK: - Listing

    public static func listApps(withSizes: Bool = true) -> [InstalledApp] {
        var urls: [URL] = []
        for dir in searchDirs { collectApps(in: dir, depth: 0, into: &urls) }
        var apps = urls.map(makeApp)
        if withSizes {
            let sizes = DiskUsage.sizes(of: apps.map(\.url))
            for i in apps.indices { apps[i].size = sizes[i] }
        }
        return apps.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private static func collectApps(in dir: URL, depth: Int, into urls: inout [URL]) {
        guard depth <= 1, case .success(let entries) = FS.children(dir) else { return }
        for e in entries {
            if e.pathExtension == "app" {
                urls.append(e)
            } else if FS.isDirectory(e), !e.lastPathComponent.hasPrefix(".") {
                collectApps(in: e, depth: depth + 1, into: &urls)
            }
        }
    }

    public static func makeApp(_ url: URL) -> InstalledApp {
        let bundle = Bundle(url: url)
        let info = bundle?.infoDictionary
        let version = (info?["CFBundleShortVersionString"] as? String) ?? (info?["CFBundleVersion"] as? String)
        return InstalledApp(url: url, name: AppNames.appName(url), bundleID: bundle?.bundleIdentifier,
                            version: version, size: 0, lastUsed: spotlightLastUsed(url))
    }

    static func spotlightLastUsed(_ url: URL) -> Date? {
        guard let item = MDItemCreateWithURL(nil, url as CFURL) else { return nil }
        return MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
    }

    /// Finds an app by path, exact name, bundle id, then partial name.
    public static func resolve(_ query: String, in apps: [InstalledApp]) throws -> InstalledApp {
        let expanded = Paths.expand(query)
        if expanded.pathExtension == "app", FS.exists(expanded) { return makeApp(expanded) }
        let q = query.lowercased()
        let exact = apps.filter { $0.name.lowercased() == q || $0.bundleID?.lowercased() == q }
        if exact.count == 1 { return exact[0] }
        let partial = exact.isEmpty ? apps.filter { $0.name.lowercased().contains(q) } : exact
        if partial.count == 1 { return partial[0] }
        if partial.isEmpty { throw AppUninstallError.notFound(query) }
        throw AppUninstallError.ambiguous(query, partial.map { "\($0.name) (\(Paths.tilde($0.url)))" })
    }

    // MARK: - Leftovers

    /// The app bundle followed by its support files. Name-based matches are not recommended by default.
    public static func plan(for app: InstalledApp) -> [CleanItem] {
        let bundleItem = CleanItem(url: app.url, name: "\(app.name).app", detail: Paths.tilde(app.url.deletingLastPathComponent()),
                                   size: app.size > 0 ? app.size : DiskUsage.size(of: app.url), lastUsed: app.lastUsed,
                                   recommended: true, note: "앱 본체", removal: .trash)
        return [bundleItem] + leftovers(for: app)
    }

    public static func leftovers(for app: InstalledApp) -> [CleanItem] {
        var candidates: [Candidate] = []
        var seen = Set<String>()

        func add(_ url: URL, byName: Bool) {
            let path = url.standardizedFileURL.path
            guard FS.exists(url), !path.hasPrefix(app.url.path), seen.insert(path).inserted else { return }
            candidates.append(Candidate(url: url, name: url.lastPathComponent,
                                        detail: Paths.tilde(url.deletingLastPathComponent()),
                                        recommended: !byName,
                                        note: byName ? "앱 이름으로 매칭됨 — 확인 후 선택" : nil,
                                        removal: .trash))
        }

        func scanDir(_ rel: String, byName: Bool = false, _ match: (String) -> Bool) {
            guard case .success(let entries) = FS.children(Paths.lib(rel)) else { return }
            for e in entries where match(e.lastPathComponent) { add(e, byName: byName) }
        }

        if let b = app.bundleID, b.split(separator: ".").count >= 2 {
            let isB: (String) -> Bool = { $0 == b || $0.hasPrefix(b + ".") }
            for dir in ["Application Support", "Caches", "Containers", "Application Scripts", "HTTPStorages",
                        "WebKit", "Logs", "Preferences", "Preferences/ByHost", "Saved Application State", "Cookies"] {
                scanDir(dir, isB)
            }
            scanDir("Group Containers") { $0.hasSuffix("." + b) || $0 == "group." + b }
            scanDir("LaunchAgents") { $0.hasSuffix(".plist") && ($0.contains(b) || launchAgentPoints(into: app.url, plist: $0)) }
        }

        // Folders named after the app (e.g. "Application Support/Visual Studio Code").
        if app.name.count >= 3 {
            for dir in ["Application Support", "Caches", "Logs"] {
                scanDir(dir, byName: true) { $0 == app.name }
            }
        }
        candidates += systemCandidates(for: app)
        return materialize(candidates)
    }

    /// Leftovers outside the home folder: launchd plists, privileged helper tools and /Library support
    /// folders. They are moved with administrator approval (`.systemTrash`).
    static func systemCandidates(for app: InstalledApp, libraryRoot: URL = URL(fileURLWithPath: "/Library")) -> [Candidate] {
        guard let b = app.bundleID, b.split(separator: ".").count >= 2, !b.hasPrefix("com.apple.") else { return [] }
        let isB: (String) -> Bool = { $0 == b || $0.hasPrefix(b + ".") }
        var out: [Candidate] = []
        var seen = Set<String>()

        func add(_ url: URL, byName: Bool = false, note: String? = nil) {
            let path = url.standardizedFileURL.path
            guard FS.exists(url), !path.hasPrefix(app.url.path), seen.insert(path).inserted else { return }
            out.append(Candidate(url: url, name: url.lastPathComponent, detail: Paths.tilde(url.deletingLastPathComponent()),
                                 recommended: !byName,
                                 note: byName ? "앱 이름으로 매칭됨 — 확인 후 선택 (관리자 인증 필요)" : (note ?? "시스템 영역 — 관리자 인증 필요"),
                                 removal: .systemTrash))
        }
        func children(_ rel: String) -> [URL] {
            if case .success(let e) = FS.children(libraryRoot.appendingPathComponent(rel)) { return e }
            return []
        }

        // launchd jobs of the app, and the privileged helper each one starts.
        for dir in ["LaunchAgents", "LaunchDaemons"] {
            for plist in children(dir) where plist.pathExtension == "plist" {
                let dict = NSDictionary(contentsOf: plist) as? [String: Any]
                let label = (dict?["Label"] as? String) ?? plist.deletingPathExtension().lastPathComponent
                let program = (dict?["Program"] as? String) ?? (dict?["ProgramArguments"] as? [String])?.first
                let byLabel = isB(label) || isB(plist.deletingPathExtension().lastPathComponent)
                let byProgram = program?.hasPrefix(app.url.path + "/") == true
                guard byLabel || byProgram else { continue }
                add(plist)
                if let program, program.hasPrefix(libraryRoot.path + "/PrivilegedHelperTools/") {
                    add(URL(fileURLWithPath: program), note: "권한 상승 헬퍼 — 관리자 인증 필요")
                }
            }
        }
        for tool in children("PrivilegedHelperTools") where isB(tool.lastPathComponent) { add(tool, note: "권한 상승 헬퍼 — 관리자 인증 필요") }
        for dir in ["Application Support", "Caches", "Logs"] {
            for e in children(dir) where isB(e.lastPathComponent) { add(e) }
        }
        for e in children("Preferences") where e.pathExtension == "plist" && isB(e.deletingPathExtension().lastPathComponent) { add(e) }
        if app.name.count >= 3 {
            for dir in ["Application Support", "Caches", "Logs"] {
                for e in children(dir) where e.lastPathComponent == app.name { add(e, byName: true) }
            }
        }
        return out
    }

    private static func launchAgentPoints(into appURL: URL, plist name: String) -> Bool {
        let url = Paths.lib("LaunchAgents").appendingPathComponent(name)
        guard let dict = NSDictionary(contentsOf: url) else { return false }
        let program = (dict["Program"] as? String) ?? (dict["ProgramArguments"] as? [String])?.first
        return program?.hasPrefix(appURL.path + "/") == true
    }

    /// Throws if the app must not be uninstalled right now.
    public static func validate(_ app: InstalledApp) throws {
        if app.isProtected { throw AppUninstallError.protected(app.name) }
        if let b = app.bundleID, !NSRunningApplication.runningApplications(withBundleIdentifier: b).isEmpty {
            throw AppUninstallError.running(app.name)
        }
    }
}
