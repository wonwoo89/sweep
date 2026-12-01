import AppKit
import Foundation

public enum Paths {
    public static let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).standardizedFileURL
    public static var library: URL { home.appendingPathComponent("Library", isDirectory: true) }

    public static func lib(_ relative: String) -> URL { library.appendingPathComponent(relative) }
    public static func inHome(_ relative: String) -> URL { home.appendingPathComponent(relative) }

    /// `/Users/me/foo` -> `~/foo`.
    public static func tilde(_ url: URL) -> String {
        let p = url.path, h = home.path
        if p == h { return "~" }
        return p.hasPrefix(h + "/") ? "~" + p.dropFirst(h.count) : p
    }

    public static func expand(_ path: String) -> URL {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
    }
}

public enum DiskUsage {
    /// Allocated bytes on disk (recursive, symlinks not followed, same volume only).
    /// Hard-linked files (pnpm, Time Machine…) count `blocks / nlink`, so shared data isn't double counted.
    public static func size(of url: URL) -> Int64 {
        let path = url.path
        var st = stat()
        guard lstat(path, &st) == 0 else { return 0 }
        switch st.st_mode & S_IFMT {
        case S_IFLNK: return 0
        case S_IFDIR: break
        default: return share(st)
        }
        return walk(path) { ent, st in
            if Int32(ent.pointee.fts_info) == FTS_F { return share(st) }
            return 0
        }
    }

    static func share(_ st: stat) -> Int64 {
        let bytes = Int64(st.st_blocks) * 512
        return st.st_nlink > 1 ? bytes / Int64(st.st_nlink) : bytes
    }

    /// fts(3) walk; `visit` returns bytes to add. Return value of `skip` decides whether to prune a directory.
    static func walk(_ path: String, skip: ((UnsafeMutablePointer<FTSENT>) -> Bool)? = nil,
                     visit: (UnsafeMutablePointer<FTSENT>, stat) -> Int64) -> Int64 {
        guard let dup = strdup(path) else { return 0 }
        defer { free(dup) }
        var argv: [UnsafeMutablePointer<CChar>?] = [dup, nil]
        guard let fts = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return 0 }
        defer { fts_close(fts) }
        var total: Int64 = 0
        while let ent = fts_read(fts) {
            let info = Int32(ent.pointee.fts_info)
            if info == FTS_D, let skip, ent.pointee.fts_level > 0, skip(ent) {
                fts_set(fts, ent, FTS_SKIP)
                continue
            }
            if let st = ent.pointee.fts_statp, info == FTS_F || info == FTS_D {
                total += visit(ent, st.pointee)
            }
        }
        return total
    }

    /// Sizes computed concurrently, same order as `urls`.
    public static func sizes(of urls: [URL]) -> [Int64] {
        guard !urls.isEmpty else { return [] }
        let out = UnsafeMutableBufferPointer<Int64>.allocate(capacity: urls.count)
        defer { out.deallocate() }
        DispatchQueue.concurrentPerform(iterations: urls.count) { i in out[i] = size(of: urls[i]) }
        return Array(out)
    }

    public static func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// "200M", "1.5G", "500MB", "1024" (bytes) -> bytes.
    public static func parse(_ text: String) -> Int64? {
        let s = text.trimmingCharacters(in: .whitespaces).uppercased()
            .replacingOccurrences(of: "IB", with: "").replacingOccurrences(of: "B", with: "")
        let units: [(String, Double)] = [("T", 1e12), ("G", 1e9), ("M", 1e6), ("K", 1e3)]
        for (u, m) in units where s.hasSuffix(u) {
            guard let v = Double(s.dropLast()) else { return nil }
            return Int64(v * m)
        }
        return Int64(s)
    }
}

enum FS {
    static let fm = FileManager.default

    static func children(_ dir: URL) -> Result<[URL], Error> {
        Result {
            try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey,
                                                                             .isPackageKey, .contentModificationDateKey],
                                       options: [])
        }
    }

    static func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }

    static func isDirectory(_ url: URL) -> Bool {
        var d: ObjCBool = false
        return fm.fileExists(atPath: url.path, isDirectory: &d) && d.boolValue
    }

    static func modificationDate(_ url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    static func isPermissionError(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain, ns.code == NSFileReadNoPermissionError { return true }
        if let u = ns.userInfo[NSUnderlyingErrorKey] as? NSError, u.domain == NSPOSIXErrorDomain,
           u.code == Int(EPERM) || u.code == Int(EACCES) { return true }
        return ns.domain == NSPOSIXErrorDomain && (ns.code == Int(EPERM) || ns.code == Int(EACCES))
    }

    static func isNotFound(_ error: Error) -> Bool {
        let ns = error as NSError
        return ns.domain == NSCocoaErrorDomain && (ns.code == NSFileReadNoSuchFileError || ns.code == NSFileNoSuchFileError)
    }

    /// Human readable issue for a directory that could not be listed.
    static func issue(_ error: Error, _ dir: URL) -> String {
        if isPermissionError(error) {
            return "\(Paths.tilde(dir)) 를 읽을 권한이 없습니다 — 전체 디스크 접근 권한이 필요합니다."
        }
        return "\(Paths.tilde(dir)) 를 읽지 못했습니다: \(error.localizedDescription)"
    }
}

/// Apps currently running, for skipping their caches.
struct RunningApps {
    let bundleIDs: Set<String>
    let names: Set<String>

    static func current() -> RunningApps {
        let apps = NSWorkspace.shared.runningApplications
        return RunningApps(bundleIDs: Set(apps.compactMap(\.bundleIdentifier)),
                           names: Set(apps.compactMap(\.localizedName)))
    }

    func matches(_ folderName: String) -> Bool {
        bundleIDs.contains(folderName) || names.contains(folderName)
            || bundleIDs.contains { folderName.hasPrefix($0 + ".") }
    }
}

enum AppNames {
    /// "com.google.Chrome" -> "Google Chrome" when such an app is installed.
    static func name(forBundleID id: String) -> String? {
        guard id.split(separator: ".").count >= 2, !id.contains(" "),
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
        return appName(url)
    }

    static func appName(_ appURL: URL) -> String {
        let n = FileManager.default.displayName(atPath: appURL.path)
        return n.hasSuffix(".app") ? String(n.dropLast(4)) : n
    }
}
