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
    /// Everything except Apple's own items can be changed; system-wide items ask for a password.
    public var isEditable: Bool { !isApple }
    /// True when changing the item shows the administrator password prompt.
    public var needsAdmin: Bool { scope != .user }

    public var status: String {
        if isDisabled { return "비활성" }
        if let pid { return "실행 중 (pid \(pid))" }
        return isLoaded ? "로드됨" : "로드 안 됨"
    }
}

public enum LaunchAgentError: Error, LocalizedError {
    case failed(String)

    public var errorDescription: String? {
        switch self {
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

    // MARK: - Actions

    /// Per-user items change without a password. Daemons (system domain) and the plist files of
    /// /Library items ask for administrator approval. Apple's own items are never touched.
    public static func disable(_ item: LaunchItem) throws {
        try requireChangeable(item)
        if item.scope == .systemDaemon {
            try runPrivileged([["bootout", "system", item.url.path], ["disable", "system/\(item.label)"]], lastMustSucceed: true)
            return
        }
        bootout(item)
        let r = Shell.run("/bin/launchctl", ["disable", "\(item.scope.domain)/\(item.label)"])
        if !r.ok { throw LaunchAgentError.failed("비활성화 실패: \(r.stderr)") }
    }

    public static func enable(_ item: LaunchItem) throws {
        try requireChangeable(item)
        if item.scope == .systemDaemon {
            try runPrivileged([["enable", "system/\(item.label)"], ["bootstrap", "system", item.url.path]], lastMustSucceed: false)
            return
        }
        let r = Shell.run("/bin/launchctl", ["enable", "\(item.scope.domain)/\(item.label)"])
        if !r.ok { throw LaunchAgentError.failed("활성화 실패: \(r.stderr)") }
        let b = Shell.run("/bin/launchctl", ["bootstrap", item.scope.domain, item.url.path])
        // 5 / 37: already loaded.
        if !b.ok, !(b.status == 5 || b.status == 37) {
            throw LaunchAgentError.failed("로드 실패 (\(b.status)): \(b.stderr.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }

    /// Unloads the item and moves its plist to the Trash.
    public static func remove(_ item: LaunchItem) throws {
        try requireChangeable(item)
        if item.scope == .user {
            bootout(item)
            try Safety.check(item.url, removal: .trash)
            try FileManager.default.trashItem(at: item.url, resultingItemURL: nil)
            return
        }
        if let failure = Privileged.trashSystemItems([item.url])[item.url] {
            throw LaunchAgentError.failed(Cleaner.describe(failure))
        }
    }

    static func bootout(_ item: LaunchItem) {
        Shell.run("/bin/launchctl", ["bootout", item.scope.domain, item.url.path])
    }

    private static func requireChangeable(_ item: LaunchItem) throws {
        guard item.isEditable else { throw LaunchAgentError.failed("Apple 시스템 항목은 변경할 수 없습니다: \(item.label)") }
    }

    /// Runs launchctl steps as root in one prompt. A failed first step is ignored (the job may not be
    /// loaded); with `lastMustSucceed` the final step's status is the result.
    private static func runPrivileged(_ steps: [[String]], lastMustSucceed: Bool) throws {
        do {
            let lines = steps.enumerated().map { i, args -> String in
                let cmd = (["/bin/launchctl"] + args).map(Privileged.quote).joined(separator: " ")
                return i == steps.count - 1 && lastMustSucceed ? cmd : "\(cmd) || true"
            }
            try Privileged.run(lines.joined(separator: "\n"))
        } catch {
            throw LaunchAgentError.failed(Cleaner.describe(error))
        }
    }
}
