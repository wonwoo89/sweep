import Foundation

public struct CleanFailure: Sendable, Codable {
    public let item: CleanItem
    public let reason: String
}

public struct CleanReport: Sendable, Codable {
    public var freed: Int64 = 0
    public var removed: [CleanItem] = []
    public var failures: [CleanFailure] = []
    /// Bytes moved to the Trash (not freed until it is emptied).
    public var trashed: Int64 = 0
}

public enum Cleaner {
    /// Removes `items`. Every path passes `Safety.check` first.
    public static func clean(_ items: [CleanItem], progress: ((Int, Int, CleanItem) -> Void)? = nil) -> CleanReport {
        cleanGroups(items.map { [$0] }, progress: progress)
    }

    /// Removes groups in order. The first item of a group (e.g. an app bundle) is removed first;
    /// if it fails, the rest of that group (its leftovers) is skipped so nothing is half-uninstalled.
    /// `progress` receives the index into the flattened item list.
    public static func cleanGroups(_ groups: [[CleanItem]], progress: ((Int, Int, CleanItem) -> Void)? = nil) -> CleanReport {
        var report = CleanReport()
        let total = groups.reduce(0) { $0 + $1.count }
        var index = 0
        for group in groups {
            var headFailed = false
            for (j, item) in group.enumerated() {
                defer { index += 1 }
                if headFailed {
                    report.failures.append(CleanFailure(item: item, reason: "앱 본체를 옮기지 못해 건너뜀"))
                    continue
                }
                progress?(index, total, item)
                if !remove(item, into: &report), j == 0, group.count > 1 { headFailed = true }
            }
        }
        return report
    }

    private static func remove(_ item: CleanItem, into report: inout CleanReport) -> Bool {
        do {
            switch item.removal {
            case .trash:
                try Safety.check(item.url, removal: .trash)
                unloadIfLaunchAgent(item.url)
                try trash(item.url)
                report.trashed += item.size
            case .delete:
                try Safety.check(item.url, removal: .delete)
                do {
                    try removeAllowingPartial(item.url)
                } catch {
                    // Root-owned items (App Store apps) can't be removed by the user; ask for administrator approval.
                    guard isInTrash(item.url), FS.exists(item.url) else { throw error }
                    try removeAsAdmin(item.url)
                }
                report.freed += item.size
            case .simctlDelete(let udid):
                let r = Shell.run("/usr/bin/xcrun", ["simctl", "delete", udid])
                if !r.ok { throw CleanerError.command(r.stderr.trimmingCharacters(in: .whitespacesAndNewlines)) }
                report.freed += item.size
            }
            report.removed.append(item)
            return true
        } catch {
            report.failures.append(CleanFailure(item: item, reason: describe(error)))
            return false
        }
    }

    /// Moves to the Trash. App Store apps are owned by root, so a plain rename is refused;
    /// for those, Finder does the move (it asks for administrator approval itself).
    static func trash(_ url: URL) throws {
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        } catch {
            guard needsFinder(url, error: error) else { throw error }
            let script = ["on run argv", "tell application \"Finder\" to delete (POSIX file (item 1 of argv) as alias)", "end run"]
            let r = Shell.run("/usr/bin/osascript", script.flatMap { ["-e", $0] } + [url.path])
            guard r.ok else { throw CleanerError.finder(r.stderr.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
    }

    /// True for an app bundle in /Applications that couldn't be moved because of permissions.
    static func needsFinder(_ url: URL, error: Error) -> Bool {
        let ns = error as NSError
        let denied = FS.isPermissionError(error)
            || (ns.domain == NSCocoaErrorDomain && ns.code == NSFileWriteNoPermissionError)
        let path = url.standardizedFileURL.path
        return denied && path.hasPrefix("/Applications/") && path.hasSuffix(".app")
    }

    /// True for an item inside the user's Trash (never the Trash folder itself).
    static func isInTrash(_ url: URL) -> Bool {
        let trash = Paths.inHome(".Trash").standardizedFileURL.path + "/"
        let path = url.standardizedFileURL.path
        return path.hasPrefix(trash) && path.count > trash.count && !path.contains("/../")
    }

    /// Removes a Trash item with administrator rights (system password prompt). The path is passed as an
    /// argument and shell-quoted by AppleScript, never spliced into the script text.
    static func removeAsAdmin(_ url: URL) throws {
        guard isInTrash(url) else { throw CleanerError.admin("휴지통 밖의 항목입니다") }
        let script = ["on run argv",
                      "do shell script \"/bin/rm -rf \" & quoted form of (item 1 of argv) with administrator privileges",
                      "end run"]
        let r = Shell.run("/usr/bin/osascript", script.flatMap { ["-e", $0] } + [url.standardizedFileURL.path])
        guard r.ok else { throw CleanerError.admin(r.stderr.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    /// Deletes a folder's contents one by one so a single locked file doesn't abort the rest.
    static func removeAllowingPartial(_ url: URL) throws {
        let fm = FileManager.default
        do {
            try fm.removeItem(at: url)
        } catch {
            guard FS.isDirectory(url), case .success(let children) = FS.children(url) else { throw error }
            var firstError: Error?
            for c in children {
                do { try fm.removeItem(at: c) } catch { firstError = firstError ?? error }
            }
            try? fm.removeItem(at: url)
            if let firstError, FS.exists(url) { throw CleanerError.partial(describe(firstError)) }
        }
    }

    static func unloadIfLaunchAgent(_ url: URL) {
        guard url.pathExtension == "plist",
              url.deletingLastPathComponent().standardizedFileURL.path == Paths.lib("LaunchAgents").path else { return }
        Shell.run("/bin/launchctl", ["bootout", "gui/\(getuid())", url.path])
    }

    static func describe(_ error: Error) -> String {
        if let e = error as? CleanerError, case .admin(let m) = e {
            if m.contains("-128") { return "관리자 인증이 취소되어 삭제하지 않았습니다." }
            return "관리자 권한으로 삭제하지 못했습니다: \(m)"
        }
        if let e = error as? CleanerError, case .finder(let m) = e {
            if m.contains("-128") { return "관리자 인증이 취소되어 앱을 옮기지 않았습니다." }
            if m.contains("-1743") || m.contains("-600") {
                return "Finder 제어 권한이 없습니다. 시스템 설정 → 개인정보 보호 및 보안 → 자동화에서 Sweep의 Finder를 허용하세요."
            }
            return "Finder로 옮기지 못했습니다: \(m)"
        }
        if FS.isPermissionError(error) { return "권한 없음 (SIP 보호 또는 전체 디스크 접근 권한 필요)" }
        return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}

enum CleanerError: Error, LocalizedError {
    case command(String)
    case partial(String)
    case finder(String)
    case admin(String)

    var errorDescription: String? {
        switch self {
        case .command(let m): "명령 실패: \(m)"
        case .partial(let m): "일부만 삭제됨: \(m)"
        case .finder(let m): "Finder로 옮기지 못했습니다: \(m)"
        case .admin(let m): "관리자 권한으로 삭제하지 못했습니다: \(m)"
        }
    }
}
