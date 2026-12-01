import Foundation

/// Operations that need administrator rights. Each call shows the system password prompt
/// (AppleScript `with administrator privileges`). Commands are built here from validated paths only,
/// and every path is single-quoted, so nothing the caller passes can become shell syntax.
enum Privileged {
    static func quote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Runs `command` (absolute paths only) as root. The command travels as an AppleScript argument.
    static func run(_ command: String) throws {
        let script = ["on run argv", "do shell script (item 1 of argv) with administrator privileges", "end run"]
        let r = Shell.run("/usr/bin/osascript", script.flatMap { ["-e", $0] } + [command])
        guard r.ok else { throw CleanerError.admin(r.stderr.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    /// `rm -rf` of a path that already passed `Safety.check(…, removal: .delete)`.
    static func remove(_ url: URL) throws {
        try Safety.check(url, removal: .delete)
        try run("/bin/rm -rf -- \(quote(url.standardizedFileURL.path))")
    }

    /// `launchctl` plus an optional follow-up, for items in the system domain.
    static func launchctl(_ steps: [[String]]) throws {
        let lines = steps.map { (["/bin/launchctl"] + $0).map(quote).joined(separator: " ") }
        try run(lines.joined(separator: "; "))
    }

    /// Moves system-level items (launch plists, helper tools, /Library support folders) into the user's
    /// Trash and hands ownership to the user, so they can be restored or emptied later. One password prompt
    /// for the whole batch. Returns the items that are still in place afterwards, with the failure.
    static func trashSystemItems(_ urls: [URL]) -> [URL: Error] {
        var failures: [URL: Error] = [:]
        var valid: [URL] = []
        for u in urls {
            do { try Safety.checkSystem(u); valid.append(u) } catch { failures[u] = error }
        }
        guard !valid.isEmpty else { return failures }

        let trash = Paths.inHome(".Trash")
        let stamp = Int(Date().timeIntervalSince1970)
        var lines = ["rc=0"]
        for u in valid {
            var dest = trash.appendingPathComponent(u.lastPathComponent)
            if FS.exists(dest) { dest = trash.appendingPathComponent("\(u.lastPathComponent) \(stamp)") }
            let src = quote(u.standardizedFileURL.path), dst = quote(dest.path)
            if u.deletingLastPathComponent().path == "/Library/LaunchDaemons" {
                lines.append("/bin/launchctl bootout system \(src) 2>/dev/null")
            } else if u.deletingLastPathComponent().path == "/Library/LaunchAgents" {
                // Per-user domain: the user can unload it without root.
                Shell.run("/bin/launchctl", ["bootout", "gui/\(getuid())", u.path])
            }
            lines.append("/bin/mv -f -- \(src) \(dst) || rc=1")
            lines.append("/usr/sbin/chown -R \(getuid()):\(getgid()) \(dst) 2>/dev/null")
        }
        lines.append("exit $rc")

        var runError: Error?
        do { try run(lines.joined(separator: "\n")) } catch { runError = error }
        for u in valid where FS.exists(u) {
            failures[u] = runError ?? CleanerError.admin("옮기지 못했습니다")
        }
        return failures
    }
}
