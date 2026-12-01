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
                try FileManager.default.trashItem(at: item.url, resultingItemURL: nil)
                report.trashed += item.size
            case .delete:
                try Safety.check(item.url, removal: .delete)
                try removeAllowingPartial(item.url)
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
        if FS.isPermissionError(error) { return "권한 없음 (SIP 보호 또는 전체 디스크 접근 권한 필요)" }
        return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}

enum CleanerError: Error, LocalizedError {
    case command(String)
    case partial(String)

    var errorDescription: String? {
        switch self {
        case .command(let m): "명령 실패: \(m)"
        case .partial(let m): "일부만 삭제됨: \(m)"
        }
    }
}
