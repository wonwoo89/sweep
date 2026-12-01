import Foundation

/// Junk categories handled by the "smart scan".
public enum JunkCategory: String, CaseIterable, Codable, Sendable, Identifiable {
    case userCaches = "caches"
    case userLogs = "logs"
    case devCaches = "dev"
    case simulators = "simulators"
    case projects = "projects"
    case mailDownloads = "mail"
    case trash = "trash"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .userCaches: "사용자 캐시"
        case .userLogs: "사용자 로그"
        case .devCaches: "개발 도구 캐시"
        case .simulators: "사용 불가 시뮬레이터"
        case .projects: "프로젝트 빌드 산출물"
        case .mailDownloads: "메일 첨부 다운로드"
        case .trash: "휴지통"
        }
    }

    public var summary: String {
        switch self {
        case .userCaches: "~/Library/Caches 의 앱별 캐시. 앱이 다시 만듭니다."
        case .userLogs: "~/Library/Logs 의 앱 로그와 진단 리포트."
        case .devCaches: "Xcode DerivedData·DeviceSupport, npm·Gradle 등 패키지 매니저 캐시."
        case .simulators: "런타임이 삭제돼 더 이상 실행할 수 없는 iOS/watchOS 시뮬레이터."
        case .projects: "오래 손대지 않은 프로젝트의 node_modules·.next·target 등 재생성 가능한 폴더."
        case .mailDownloads: "Mail 앱이 첨부파일을 열 때 만든 사본. 메일 원본은 그대로 남습니다."
        case .trash: "휴지통의 항목을 영구 삭제합니다."
        }
    }

    public var symbol: String {
        switch self {
        case .userCaches: "archivebox"
        case .userLogs: "doc.text.magnifyingglass"
        case .devCaches: "hammer"
        case .simulators: "iphone.gen3.slash"
        case .projects: "shippingbox"
        case .mailDownloads: "paperclip"
        case .trash: "trash"
        }
    }

    /// Categories cleaned by default (`sweep clean` with no arguments). Emptying the Trash is opt-in.
    public static let defaultClean: [JunkCategory] = allCases.filter { $0 != .trash }
}

/// How an item is removed.
public enum Removal: Codable, Hashable, Sendable {
    /// Move to the Trash (recoverable).
    case trash
    /// Delete permanently (regenerable data, or items already in the Trash).
    case delete
    /// System-level item (/Library/…): moved to the Trash with administrator approval.
    case systemTrash
    /// `xcrun simctl delete <udid>`.
    case simctlDelete(udid: String)
}

public struct CleanItem: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let url: URL
    public let name: String
    public let detail: String?
    public let size: Int64
    public let lastUsed: Date?
    /// Selected by default.
    public let recommended: Bool
    /// Why the item is (not) recommended, shown next to it.
    public let note: String?
    public var removal: Removal

    public init(url: URL, name: String, detail: String? = nil, size: Int64, lastUsed: Date? = nil,
                recommended: Bool, note: String? = nil, removal: Removal) {
        self.id = url.path
        self.url = url
        self.name = name
        self.detail = detail
        self.size = size
        self.lastUsed = lastUsed
        self.recommended = recommended
        self.note = note
        self.removal = removal
    }
}

public struct ScanResult: Codable, Sendable {
    public let category: JunkCategory
    public let items: [CleanItem]
    /// Problems that may hide items (missing permission, missing tools…).
    public let issues: [String]

    public init(category: JunkCategory, items: [CleanItem], issues: [String] = []) {
        self.category = category
        self.items = items
        self.issues = issues
    }

    public var totalSize: Int64 { items.reduce(0) { $0 + $1.size } }
    public var recommendedItems: [CleanItem] { items.filter(\.recommended) }
    public var recommendedSize: Int64 { recommendedItems.reduce(0) { $0 + $1.size } }
}

/// Unsized candidate collected by scanners; `materialize` sizes them in parallel.
struct Candidate {
    var url: URL
    var name: String
    var detail: String? = nil
    var recommended: Bool = true
    var note: String? = nil
    var removal: Removal = .delete
    var lastUsed: Date? = nil
}

func materialize(_ candidates: [Candidate], dropEmpty: Bool = true) -> [CleanItem] {
    let sizes = DiskUsage.sizes(of: candidates.map(\.url))
    return zip(candidates, sizes)
        .filter { !dropEmpty || $0.1 > 0 }
        .map { c, size in
            CleanItem(url: c.url, name: c.name, detail: c.detail, size: size,
                      lastUsed: c.lastUsed ?? FS.modificationDate(c.url),
                      recommended: c.recommended, note: c.note, removal: c.removal)
        }
        .sorted { $0.size > $1.size }
}
