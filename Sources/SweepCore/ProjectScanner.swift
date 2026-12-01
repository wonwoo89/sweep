import Foundation

/// Finds regenerable build artifacts (node_modules, .next, target, …) inside project folders.
public enum ProjectScanner {
    struct Rule {
        let name: String
        /// The parent folder must contain one of these files for the folder to count as an artifact.
        let markers: [String]
        /// Ambiguous names (build, dist…) are skipped when git tracks them.
        var checkTracked = false
    }

    static let rules: [Rule] = [
        Rule(name: "node_modules", markers: ["package.json"]),
        Rule(name: ".next", markers: ["package.json"]),
        Rule(name: ".nuxt", markers: ["package.json"]),
        Rule(name: ".output", markers: ["nuxt.config.ts", "nuxt.config.js"]),
        Rule(name: ".turbo", markers: ["package.json", "turbo.json"]),
        Rule(name: ".parcel-cache", markers: ["package.json"]),
        Rule(name: ".svelte-kit", markers: ["package.json"]),
        Rule(name: ".angular", markers: ["angular.json"]),
        Rule(name: ".expo", markers: ["package.json"]),
        Rule(name: "storybook-static", markers: ["package.json"], checkTracked: true),
        Rule(name: "dist", markers: ["package.json"], checkTracked: true),
        Rule(name: "coverage", markers: ["package.json"], checkTracked: true),
        Rule(name: "build", markers: ["build.gradle", "build.gradle.kts", "package.json"], checkTracked: true),
        Rule(name: ".gradle", markers: ["build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts"]),
        Rule(name: "target", markers: ["Cargo.toml", "pom.xml"], checkTracked: true),
        Rule(name: ".build", markers: ["Package.swift"]),
        Rule(name: "Pods", markers: ["Podfile"], checkTracked: true),
        Rule(name: ".venv", markers: ["pyproject.toml", "requirements.txt", "setup.py"]),
        Rule(name: "venv", markers: ["pyproject.toml", "requirements.txt", "setup.py"], checkTracked: true),
        Rule(name: ".pytest_cache", markers: ["pyproject.toml", "requirements.txt", "setup.py", "pytest.ini"]),
        Rule(name: ".mypy_cache", markers: ["pyproject.toml", "requirements.txt", "setup.py", "mypy.ini"]),
        Rule(name: ".dart_tool", markers: ["pubspec.yaml"]),
        Rule(name: "vendor", markers: ["composer.json"], checkTracked: true),
    ]

    static let rulesByName: [String: Rule] = Dictionary(uniqueKeysWithValues: rules.map { ($0.name, $0) })

    static let skipDirs: Set<String> = [".git", "Library", "Applications", ".Trash"]
    static let maxDepth = 7

    public static let candidateRootNames = ["Workspace", "Projects", "Developer", "dev", "code", "src", "repos",
                                            "GitHub", "Documents/GitHub", "Sites"]

    public static func defaultRoots() -> [URL] {
        candidateRootNames.map { Paths.inHome($0) }.filter { FS.isDirectory($0) }
    }

    public static func scan(roots: [URL], staleDays: Int) -> ScanResult {
        var found: [(url: URL, rule: Rule, project: URL)] = []
        var issues: [String] = []
        let roots = dedupe(roots)
        if roots.isEmpty {
            issues.append("스캔할 프로젝트 폴더가 없습니다 (--root 로 지정).")
        }
        for root in roots {
            guard FS.isDirectory(root) else {
                issues.append("\(Paths.tilde(root)) 폴더가 없습니다.")
                continue
            }
            walk(root, depth: 0, into: &found)
        }

        let cutoff = Date().addingTimeInterval(-Double(staleDays) * 86_400)
        var activity: [URL: Date?] = [:]
        var tracked: [URL: Bool] = [:]
        var candidates: [Candidate] = []
        for f in found {
            if f.rule.checkTracked {
                let isTracked = tracked[f.url] ?? isGitTracked(f.url, in: f.project)
                tracked[f.url] = isTracked
                if isTracked { continue }
            }
            let last = activity[f.project] ?? lastActivity(of: f.project)
            activity[f.project] = last
            let stale = (last ?? .distantPast) < cutoff
            candidates.append(Candidate(
                url: f.url,
                name: "\(f.project.lastPathComponent)/\(f.rule.name)",
                detail: Paths.tilde(f.project),
                recommended: stale,
                note: stale ? nil : "최근 \(staleDays)일 안에 작업한 프로젝트",
                removal: .delete,
                lastUsed: last
            ))
        }
        return ScanResult(category: .projects, items: materialize(candidates), issues: issues)
    }

    /// Drops roots nested in other roots.
    static func dedupe(_ roots: [URL]) -> [URL] {
        let paths = Set(roots.map { $0.standardizedFileURL.resolvingSymlinksInPath().path })
        return paths.filter { p in !paths.contains { $0 != p && p.hasPrefix($0 + "/") } }
            .sorted().map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    private static func walk(_ dir: URL, depth: Int, into found: inout [(url: URL, rule: Rule, project: URL)]) {
        guard depth <= maxDepth, case .success(let entries) = FS.children(dir) else { return }
        let names = Set(entries.map(\.lastPathComponent))
        for e in entries {
            guard let rv = try? e.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]),
                  rv.isDirectory == true, rv.isSymbolicLink != true else { continue }
            let name = e.lastPathComponent
            if let rule = rulesByName[name], rule.markers.contains(where: names.contains) {
                found.append((e, rule, dir))
                continue
            }
            if rv.isPackage == true || skipDirs.contains(name) || name.hasPrefix(".") || name == "node_modules" { continue }
            walk(e, depth: depth + 1, into: &found)
        }
    }

    /// Latest modification among the project's own top-level entries and git metadata.
    static func lastActivity(of project: URL) -> Date? {
        var dates: [Date] = []
        if case .success(let entries) = FS.children(project) {
            for e in entries where rulesByName[e.lastPathComponent] == nil && e.lastPathComponent != ".DS_Store" {
                if let d = FS.modificationDate(e) { dates.append(d) }
            }
        }
        for g in [".git/index", ".git/HEAD", ".git/FETCH_HEAD"] {
            if let d = FS.modificationDate(project.appendingPathComponent(g)) { dates.append(d) }
        }
        return dates.max()
    }

    static func isGitTracked(_ url: URL, in project: URL) -> Bool {
        guard FS.exists(project.appendingPathComponent(".git")) || isInsideGit(project) else { return false }
        let r = Shell.run("/usr/bin/git", ["-C", project.path, "ls-files", "--", url.lastPathComponent])
        return r.ok && !r.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func isInsideGit(_ dir: URL) -> Bool {
        var d = dir
        while d.path != "/" && d.path.count > 1 {
            if FS.exists(d.appendingPathComponent(".git")) { return true }
            d.deleteLastPathComponent()
        }
        return false
    }
}
