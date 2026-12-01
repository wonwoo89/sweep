import Foundation

public struct ScanOptions: Sendable {
    public var projectRoots: [URL]
    /// Projects untouched for this many days get their artifacts recommended.
    public var projectStaleDays: Int

    public init(projectRoots: [URL]? = nil, projectStaleDays: Int = 14) {
        self.projectRoots = projectRoots ?? ProjectScanner.defaultRoots()
        self.projectStaleDays = projectStaleDays
    }
}

public enum JunkScanner {
    public static func scan(_ category: JunkCategory, options: ScanOptions = ScanOptions()) -> ScanResult {
        switch category {
        case .userCaches: userCaches()
        case .userLogs: userLogs()
        case .devCaches: devCaches()
        case .simulators: Simulators.scan()
        case .projects: ProjectScanner.scan(roots: options.projectRoots, staleDays: options.projectStaleDays)
        case .mailDownloads: mailDownloads()
        case .trash: trash()
        }
    }

    /// Scans several categories concurrently; results keep the input order.
    public static func scan(_ categories: [JunkCategory], options: ScanOptions = ScanOptions()) -> [ScanResult] {
        let out = UnsafeMutableBufferPointer<ScanResult?>.allocate(capacity: categories.count)
        out.initialize(repeating: nil)
        defer { out.deallocate() }
        DispatchQueue.concurrentPerform(iterations: categories.count) { i in
            out[i] = scan(categories[i], options: options)
        }
        return out.compactMap { $0 }
    }

    // MARK: - Caches

    /// Apple-owned folders that don't use a com.apple. prefix.
    static let appleOwnedCaches: Set<String> = ["CloudKit", "FamilyCircle", "GeoServices", "PassKit", "familycircled",
                                                 "storeassetd", "SiriTTS", "Metadata", "Comms"]

    static func userCaches() -> ScanResult {
        let dir = Paths.lib("Caches")
        let entries: [URL]
        switch FS.children(dir) {
        case .success(let e): entries = e
        case .failure(let e): return ScanResult(category: .userCaches, items: [], issues: [FS.issue(e, dir)])
        }
        let running = RunningApps.current()
        let candidates = entries.filter { !$0.lastPathComponent.hasPrefix(".") }.map { url -> Candidate in
            let folder = url.lastPathComponent
            var c = Candidate(url: url, name: folder, removal: .delete)
            if let app = AppNames.name(forBundleID: folder) {
                c.name = app
                c.detail = folder
            }
            if folder.hasPrefix("com.apple.") || appleOwnedCaches.contains(folder) {
                c.recommended = false
                c.note = "Apple 시스템 캐시 — 기본 선택 안 함"
            } else if running.matches(folder) {
                c.recommended = false
                c.note = "실행 중인 앱 — 종료 후 정리 권장"
            }
            return c
        }
        return ScanResult(category: .userCaches, items: materialize(candidates))
    }

    // MARK: - Logs

    static func userLogs() -> ScanResult {
        let dir = Paths.lib("Logs")
        switch FS.children(dir) {
        case .failure(let e): return ScanResult(category: .userLogs, items: [], issues: [FS.issue(e, dir)])
        case .success(let entries):
            let candidates = entries.filter { !$0.lastPathComponent.hasPrefix(".") }.map {
                Candidate(url: $0, name: $0.lastPathComponent, removal: .delete)
            }
            return ScanResult(category: .userLogs, items: materialize(candidates))
        }
    }

    // MARK: - Developer caches

    struct DevPath {
        let path: String
        let title: String
        var recommended = true
        var note: String? = nil
    }

    static let devPaths: [DevPath] = [
        DevPath(path: "Library/Developer/Xcode/DerivedData", title: "Xcode DerivedData", note: "다음 빌드 때 재생성"),
        DevPath(path: "Library/Developer/Xcode/iOS DeviceSupport", title: "iOS DeviceSupport", note: "기기 연결 시 재생성"),
        DevPath(path: "Library/Developer/Xcode/watchOS DeviceSupport", title: "watchOS DeviceSupport", note: "기기 연결 시 재생성"),
        DevPath(path: "Library/Developer/Xcode/tvOS DeviceSupport", title: "tvOS DeviceSupport", note: "기기 연결 시 재생성"),
        DevPath(path: "Library/Developer/Xcode/macOS DeviceSupport", title: "macOS DeviceSupport", note: "기기 연결 시 재생성"),
        DevPath(path: "Library/Developer/Xcode/visionOS DeviceSupport", title: "visionOS DeviceSupport", note: "기기 연결 시 재생성"),
        DevPath(path: "Library/Developer/Xcode/iOS Device Logs", title: "iOS 기기 로그"),
        DevPath(path: "Library/Developer/Xcode/DocumentationCache", title: "Xcode 문서 캐시"),
        DevPath(path: "Library/Developer/Xcode/UserData/Previews", title: "SwiftUI 프리뷰 시뮬레이터"),
        DevPath(path: "Library/Developer/CoreSimulator/Caches", title: "시뮬레이터 캐시"),
        DevPath(path: "Library/Developer/Xcode/Archives", title: "Xcode Archives", recommended: false,
                note: "dSYM 포함 — 크래시 심볼리케이션에 필요할 수 있음"),
        DevPath(path: ".npm/_cacache", title: "npm 캐시"),
        DevPath(path: ".npm/_logs", title: "npm 로그"),
        DevPath(path: ".yarn/berry/cache", title: "Yarn Berry 전역 캐시"),
        DevPath(path: "Library/pnpm/store", title: "pnpm 스토어", recommended: false, note: "`pnpm store prune` 권장"),
        DevPath(path: ".bun/install/cache", title: "Bun 캐시"),
        DevPath(path: ".gradle/caches", title: "Gradle 캐시"),
        DevPath(path: ".cargo/registry/cache", title: "Cargo 레지스트리 캐시"),
        DevPath(path: ".m2/repository", title: "Maven 로컬 저장소", recommended: false, note: "오프라인 빌드에 필요할 수 있음"),
        DevPath(path: ".cocoapods/repos", title: "CocoaPods 스펙 저장소", recommended: false, note: "CDN 사용 시 불필요"),
    ]

    static func devCaches() -> ScanResult {
        let candidates = devPaths.map { ($0, Paths.inHome($0.path)) }.filter { FS.exists($0.1) }.map { d, url in
            Candidate(url: url, name: d.title, detail: Paths.tilde(url), recommended: d.recommended, note: d.note, removal: .delete)
        }
        return ScanResult(category: .devCaches, items: materialize(candidates))
    }

    // MARK: - Mail downloads

    static let mailDownloadsDir = Paths.lib("Containers/com.apple.mail/Data/Library/Mail Downloads")

    static func mailDownloads() -> ScanResult {
        let dir = mailDownloadsDir
        guard FS.exists(Paths.lib("Containers/com.apple.mail")) else { return ScanResult(category: .mailDownloads, items: []) }
        switch FS.children(dir) {
        case .failure(let e) where FS.isNotFound(e): return ScanResult(category: .mailDownloads, items: [])
        case .failure(let e): return ScanResult(category: .mailDownloads, items: [], issues: [FS.issue(e, dir)])
        case .success(let entries):
            let candidates = entries.filter { !$0.lastPathComponent.hasPrefix(".") }.map {
                Candidate(url: $0, name: $0.lastPathComponent, removal: .delete)
            }
            return ScanResult(category: .mailDownloads, items: materialize(candidates))
        }
    }

    // MARK: - Trash

    static func trash() -> ScanResult {
        let dir = Paths.inHome(".Trash")
        switch FS.children(dir) {
        case .failure(let e):
            return ScanResult(category: .trash, items: [], issues: [FS.issue(e, dir)])
        case .success(let entries):
            let candidates = entries.filter { $0.lastPathComponent != ".DS_Store" }.map {
                Candidate(url: $0, name: $0.lastPathComponent, removal: .delete)
            }
            return ScanResult(category: .trash, items: materialize(candidates, dropEmpty: false))
        }
    }
}
