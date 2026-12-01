import Foundation

public enum SafetyError: Error, LocalizedError, Equatable {
    case outsideAllowedRoots(String)
    case protectedPath(String)
    case insideProtected(String)
    case permanentOutsideTrash(String)

    public var errorDescription: String? {
        switch self {
        case .outsideAllowedRoots(let p): "홈 폴더 밖의 경로는 지울 수 없습니다: \(p)"
        case .protectedPath(let p): "보호된 경로라 지울 수 없습니다: \(p)"
        case .insideProtected(let p): "보호된 폴더 안의 항목이라 지울 수 없습니다: \(p)"
        case .permanentOutsideTrash(let p): "영구 삭제는 재생성 가능한 위치에서만 허용됩니다: \(p)"
        }
    }
}

/// Last line of defence before anything is removed.
public enum Safety {
    /// Paths (relative to home) that must never be removed themselves.
    static let protectedExact: Set<String> = [
        "", "Library", "Library/Caches", "Library/Logs", "Library/Preferences", "Library/Application Support",
        "Library/Containers", "Library/Group Containers", "Library/LaunchAgents", "Library/Developer",
        "Library/Developer/Xcode", "Library/Developer/CoreSimulator", "Library/Mail", "Library/Saved Application State",
        "Library/HTTPStorages", "Library/WebKit", "Library/Cookies", "Library/Application Scripts",
        "Desktop", "Documents", "Downloads", "Pictures", "Movies", "Music", "Public", "Applications", ".Trash",
        ".config", ".local", ".npm", ".gradle", ".cargo", ".m2", ".cocoapods", ".bun", ".yarn",
    ]

    /// Nothing inside these may ever be removed.
    static let protectedTrees: [String] = [
        "Library/Keychains", "Library/Mobile Documents", "Library/CloudStorage", "Library/Accounts",
        "Library/Messages", "Library/Photos", "Pictures/Photos Library.photoslibrary", ".ssh", ".gnupg", ".aws", ".kube",
    ]

    /// Permanent deletion is only allowed below these (data that is regenerable or already trashed).
    static let permanentRoots: [String] = [
        ".Trash", "Library/Caches", "Library/Logs", "Library/Developer", "Library/Containers/com.apple.mail/Data/Library/Mail Downloads",
        ".npm", ".yarn", ".bun", ".gradle", ".cargo", ".cocoapods", "Library/pnpm", ".m2",
    ]

    /// Project artifact folders (node_modules, .next, …) may be deleted permanently wherever they are.
    static func isProjectArtifact(_ url: URL) -> Bool {
        guard let rule = ProjectScanner.rulesByName[url.lastPathComponent] else { return false }
        let parent = url.deletingLastPathComponent()
        return rule.markers.contains { FS.exists(parent.appendingPathComponent($0)) }
    }

    /// System folders whose direct children Sweep may move to the Trash with administrator rights.
    static let systemRoots: Set<String> = [
        "/Library/LaunchAgents", "/Library/LaunchDaemons", "/Library/PrivilegedHelperTools",
        "/Library/Application Support", "/Library/Caches", "/Library/Logs", "/Library/Preferences",
    ]

    /// Children of the system folders that belong to macOS or are shared infrastructure.
    static let protectedSystemNames: Set<String> = [
        "Apple", "SystemConfiguration", "Keychains", "Audio", "ColorSync", "CoreMediaIO", "Printers",
        "Security", "Extensions", "Frameworks", "PreferencePanes", "Logs", "Caches", "Preferences",
    ]

    /// Only direct children of `systemRoots` qualify, never Apple's own items, never anything hidden.
    public static func checkSystem(_ url: URL) throws {
        let name = url.lastPathComponent
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath().path
        let path = parent + "/" + name
        guard systemRoots.contains(parent), !name.isEmpty, !name.hasPrefix("."), name != "..", !name.contains("/")
        else { throw SafetyError.outsideAllowedRoots(path) }
        if protectedSystemNames.contains(name) || name.hasPrefix("com.apple.") || name.hasPrefix("Apple ") {
            throw SafetyError.protectedPath(path)
        }
    }

    /// Throws when `url` must not be removed with `removal`.
    public static func check(_ url: URL, removal: Removal) throws {
        if case .systemTrash = removal { return try checkSystem(url) }
        // Resolve symlinks in the parent only: removing a symlink removes the link, not its target.
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath()
        let path = parent.appendingPathComponent(url.lastPathComponent).standardizedFileURL.path
        let home = Paths.home.resolvingSymlinksInPath().path

        // Application bundles in /Applications may be moved to the Trash.
        if path.hasPrefix("/Applications/"), path.hasSuffix(".app"), case .trash = removal { return }

        guard path.hasPrefix(home + "/") else { throw SafetyError.outsideAllowedRoots(path) }
        let rel = String(path.dropFirst(home.count + 1))

        if protectedExact.contains(rel) { throw SafetyError.protectedPath(Paths.tilde(url)) }
        for tree in protectedTrees where rel == tree || rel.hasPrefix(tree + "/") {
            throw SafetyError.insideProtected(Paths.tilde(url))
        }
        if case .delete = removal {
            let allowed = permanentRoots.contains { rel.hasPrefix($0 + "/") } || isProjectArtifact(url)
            if !allowed { throw SafetyError.permanentOutsideTrash(Paths.tilde(url)) }
        }
    }
}
