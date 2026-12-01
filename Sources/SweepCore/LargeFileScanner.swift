import Foundation

public struct LargeFileOptions: Sendable {
    public var minSize: Int64
    /// Only files not used for this many days (nil = any).
    public var olderThanDays: Int?
    public var roots: [URL]
    public var limit: Int

    public init(minSize: Int64 = 200_000_000, olderThanDays: Int? = nil, roots: [URL] = [Paths.home], limit: Int = 500) {
        self.minSize = minSize
        self.olderThanDays = olderThanDays
        self.roots = roots
        self.limit = limit
    }
}

/// Large (and optionally old) files in the home folder. Never recommended: the user decides.
public enum LargeFileScanner {
    /// Folders not descended into: system-managed data and dependency trees. Hidden folders are skipped too.
    static let skipNames: Set<String> = ["Library", "node_modules", "Pods"]
    /// Bundles shown by Finder as single files.
    static let packageExtensions: Set<String> = ["app", "photoslibrary", "musiclibrary", "tvlibrary", "bundle",
                                                 "framework", "xcarchive", "fcpbundle", "logicx", "imovielibrary"]

    public static func scan(_ options: LargeFileOptions) -> [CleanItem] {
        let cutoff = options.olderThanDays.map { Date().addingTimeInterval(-Double($0) * 86_400) }
        var items: [CleanItem] = []

        for root in ProjectScanner.dedupe(options.roots) {
            _ = DiskUsage.walk(root.path, skip: { ent in
                let name = (String(cString: ent.pointee.fts_path) as NSString).lastPathComponent
                return name.hasPrefix(".") || skipNames.contains(name)
                    || packageExtensions.contains((name as NSString).pathExtension.lowercased())
            }, visit: { ent, st in
                guard Int32(ent.pointee.fts_info) == FTS_F else { return 0 }
                let size = Int64(st.st_blocks) * 512
                guard size >= options.minSize else { return 0 }
                let url = URL(fileURLWithPath: String(cString: ent.pointee.fts_path))
                let name = url.lastPathComponent
                guard !name.hasPrefix(".") else { return 0 }
                let used = Date(timeIntervalSince1970: Double(max(st.st_atimespec.tv_sec, st.st_mtimespec.tv_sec)))
                if let cutoff, used > cutoff { return 0 }
                items.append(CleanItem(url: url, name: name, detail: Paths.tilde(url.deletingLastPathComponent()),
                                       size: size, lastUsed: used, recommended: false, removal: .trash))
                return 0
            })
        }
        return Array(items.sorted { $0.size > $1.size }.prefix(options.limit))
    }
}
