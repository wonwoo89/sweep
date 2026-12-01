import Foundation

public enum LaunchScope: String, Codable, Sendable, CaseIterable {
    case user, systemAgent, systemDaemon

    public var title: String {
        switch self {
        case .user: "사용자 에이전트"
        case .systemAgent: "전역 에이전트"
        case .systemDaemon: "시스템 데몬"
        }
    }

    var directory: URL {
        switch self {
        case .user: Paths.lib("LaunchAgents")
        case .systemAgent: URL(fileURLWithPath: "/Library/LaunchAgents")
        case .systemDaemon: URL(fileURLWithPath: "/Library/LaunchDaemons")
        }
    }

    var domain: String {
        self == .systemDaemon ? "system" : "gui/\(getuid())"
    }
}

public struct LaunchItem: Identifiable, Hashable, Codable, Sendable {
    public var id: String { url.path }
    public let url: URL
    public let label: String
    public let scope: LaunchScope
    public let program: String?
    public let runAtLoad: Bool
    public let keepAlive: Bool
    public let isLoaded: Bool
    public let pid: Int?
    public let isDisabled: Bool
    /// App bundle the program lives in, if any.
    public let owningApp: String?

    public var isApple: Bool { label.hasPrefix("com.apple.") }
    /// Only per-user agents can be changed without administrator rights.
    public var isEditable: Bool { scope == .user }

    public var status: String {
        if isDisabled { return "비활성" }
        if let pid { return "실행 중 (pid \(pid))" }
        return isLoaded ? "로드됨" : "로드 안 됨"
    }
}

public enum LaunchAgentError: Error, LocalizedError {
    case needsAdmin(String)
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .needsAdmin(let cmd): "관리자 권한이 필요합니다. 터미널에서 실행하세요: \(cmd)"
        case .failed(let msg): msg
        }
    }
}

public enum LaunchAgents {
    public static func list() -> [LaunchItem] {
        let loaded = loadedJobs()
        var disabled = disabledLabels(domain: LaunchScope.user.domain)
        disabled.merge(disabledLabels(domain: "system")) { a, _ in a }

        var items: [LaunchItem] = []
        for scope in LaunchScope.allCases {
            guard case .success(let entries) = FS.children(scope.directory) else { continue }
            for url in entries where url.pathExtension == "plist" {
                guard let dict = NSDictionary(contentsOf: url) as? [String: Any] else { continue }
                let label = (dict["Label"] as? String) ?? url.deletingPathExtension().lastPathComponent
                let program = (dict["Program"] as? String) ?? (dict["ProgramArguments"] as? [String])?.first
                let keepAlive: Bool = {
                    if let b = dict["KeepAlive"] as? Bool { return b }
                    return dict["KeepAlive"] is [String: Any]
                }()
                let isLoaded: Bool
                var pid: Int?
                if scope == .systemDaemon {
                    let r = Shell.run("/bin/launchctl", ["print", "system/\(label)"])
                    isLoaded = r.ok
                    pid = r.stdout.split(separator: "\n")
                        .first { $0.trimmingCharacters(in: .whitespaces).hasPrefix("pid = ") }
                        .flatMap { Int($0.split(separator: "=").last?.trimmingCharacters(in: .whitespaces) ?? "") }
                } else {
                    isLoaded = loaded[label] != nil
                    pid = loaded[label] ?? nil
                }
                let plistDisabled = (dict["Disabled"] as? Bool) ?? false
                items.append(LaunchItem(url: url, label: label, scope: scope, program: program,
                                        runAtLoad: (dict["RunAtLoad"] as? Bool) ?? false, keepAlive: keepAlive,
                                        isLoaded: isLoaded, pid: pid,
                                        isDisabled: disabled[label] ?? plistDisabled,
                                        owningApp: program.flatMap(owningApp)))
            }
        }
        let order = { (s: LaunchScope) in LaunchScope.allCases.firstIndex(of: s) ?? 0 }
        return items.sorted { (order($0.scope), $0.label) < (order($1.scope), $1.label) }
    }

    /// `launchctl list` -> label: pid (nil when loaded but not running).
    static func loadedJobs() -> [String: Int?] {
        let r = Shell.run("/bin/launchctl", ["list"])
        var out: [String: Int?] = [:]
        for line in r.stdout.split(separator: "\n").dropFirst() {
            let cols = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard cols.count >= 3 else { continue }
            out[String(cols[2])] = Int(cols[0])
        }
        return out
    }

    /// `launchctl print-disabled <domain>` -> label: disabled.
    static func disabledLabels(domain: String) -> [String: Bool] {
        let r = Shell.run("/bin/launchctl", ["print-disabled", domain])
        var out: [String: Bool] = [:]
        for line in r.stdout.split(separator: "\n") {
            let parts = line.components(separatedBy: "=>")
            guard parts.count == 2 else { continue }
            let label = parts[0].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            let value = parts[1].trimmingCharacters(in: .whitespaces)
            out[label] = value.hasPrefix("disabled") || value.hasPrefix("true")
        }
        return out
    }

    static func owningApp(_ program: String) -> String? {
        guard let r = program.range(of: ".app/") else { return nil }
        return AppNames.appName(URL(fileURLWithPath: String(program[..<r.lowerBound]) + ".app"))
    }

    // MARK: - Actions (user scope only)

    public static func disable(_ item: LaunchItem) throws {
        try requireEditable(item, verb: "disable")
        bootout(item)
        let r = Shell.run("/bin/launchctl", ["disable", "\(item.scope.domain)/\(item.label)"])
        if !r.ok { throw LaunchAgentError.failed("비활성화 실패: \(r.stderr)") }
    }

    public static func enable(_ item: LaunchItem) throws {
        try requireEditable(item, verb: "enable")
        let r = Shell.run("/bin/launchctl", ["enable", "\(item.scope.domain)/\(item.label)"])
        if !r.ok { throw LaunchAgentError.failed("활성화 실패: \(r.stderr)") }
        let b = Shell.run("/bin/launchctl", ["bootstrap", item.scope.domain, item.url.path])
        // 5 / 37: already loaded.
        if !b.ok, !(b.status == 5 || b.status == 37) {
            throw LaunchAgentError.failed("로드 실패 (\(b.status)): \(b.stderr.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }

    /// Unloads the agent and moves its plist to the Trash.
    public static func remove(_ item: LaunchItem) throws {
        try requireEditable(item, verb: "remove")
        bootout(item)
        try Safety.check(item.url, removal: .trash)
        try FileManager.default.trashItem(at: item.url, resultingItemURL: nil)
    }

    static func bootout(_ item: LaunchItem) {
        Shell.run("/bin/launchctl", ["bootout", item.scope.domain, item.url.path])
    }

    private static func requireEditable(_ item: LaunchItem, verb: String) throws {
        guard item.isEditable else {
            let cmd: String
            switch verb {
            case "disable": cmd = "sudo launchctl bootout \(item.scope.domain) \(item.url.path) && sudo launchctl disable \(item.scope.domain)/\(item.label)"
            case "enable": cmd = "sudo launchctl enable \(item.scope.domain)/\(item.label) && sudo launchctl bootstrap \(item.scope.domain) \(item.url.path)"
            default: cmd = "sudo launchctl bootout \(item.scope.domain) \(item.url.path) && sudo mv \(item.url.path) ~/.Trash/"
            }
            throw LaunchAgentError.needsAdmin(cmd)
        }
    }
}
