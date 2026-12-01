import Foundation
import Testing
@testable import SweepCore

struct SafetyTests {
    let home = Paths.home

    @Test func refusesPathsOutsideHome() {
        #expect(throws: SafetyError.self) { try Safety.check(URL(fileURLWithPath: "/etc/hosts"), removal: .trash) }
        #expect(throws: SafetyError.self) { try Safety.check(URL(fileURLWithPath: "/System/Library"), removal: .trash) }
    }

    @Test func refusesProtectedFolders() {
        for rel in ["Library", "Library/Caches", "Documents", "Desktop", ".Trash", "Library/Application Support"] {
            #expect(throws: SafetyError.self) { try Safety.check(home.appendingPathComponent(rel), removal: .trash) }
        }
        #expect(throws: SafetyError.self) { try Safety.check(home, removal: .trash) }
    }

    @Test func refusesInsideProtectedTrees() {
        #expect(throws: SafetyError.self) {
            try Safety.check(home.appendingPathComponent("Library/Keychains/login.keychain-db"), removal: .trash)
        }
        #expect(throws: SafetyError.self) { try Safety.check(home.appendingPathComponent(".ssh/id_ed25519"), removal: .trash) }
    }

    @Test func permanentDeleteOnlyInRegenerableLocations() throws {
        try Safety.check(home.appendingPathComponent("Library/Caches/com.example.app"), removal: .delete)
        try Safety.check(home.appendingPathComponent(".Trash/old.zip"), removal: .delete)
        #expect(throws: SafetyError.self) {
            try Safety.check(home.appendingPathComponent("Documents/report.pdf"), removal: .delete)
        }
        // Trash (recoverable) is fine for ordinary files.
        try Safety.check(home.appendingPathComponent("Documents/report.pdf"), removal: .trash)
    }

    @Test func projectArtifactNeedsMarker() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sweep-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("node_modules"), withIntermediateDirectories: true)
        let nm = dir.appendingPathComponent("node_modules")
        #expect(Safety.isProjectArtifact(nm) == false)
        FileManager.default.createFile(atPath: dir.appendingPathComponent("package.json").path, contents: Data("{}".utf8))
        #expect(Safety.isProjectArtifact(nm))
    }

    @Test func applicationsOnlyTrashable() throws {
        try Safety.check(URL(fileURLWithPath: "/Applications/Foo.app"), removal: .trash)
        #expect(throws: SafetyError.self) { try Safety.check(URL(fileURLWithPath: "/Applications/Foo.app"), removal: .delete) }
        #expect(throws: SafetyError.self) { try Safety.check(URL(fileURLWithPath: "/Applications/Utilities"), removal: .trash) }
    }
}

struct HelperTests {
    @Test func parsesSizes() {
        #expect(DiskUsage.parse("200M") == 200_000_000)
        #expect(DiskUsage.parse("1.5G") == 1_500_000_000)
        #expect(DiskUsage.parse("500mb") == 500_000_000)
        #expect(DiskUsage.parse("abc") == nil)
    }

    @Test func runtimeNames() {
        #expect(Simulators.runtimeName("com.apple.CoreSimulator.SimRuntime.iOS-17-2") == "iOS 17.2")
        #expect(Simulators.runtimeName("com.apple.CoreSimulator.SimRuntime.watchOS-10-0") == "watchOS 10.0")
    }

    @Test func hardLinksAreShared() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sweep-hl-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("a"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("b"), withIntermediateDirectories: true)
        let f = dir.appendingPathComponent("a/file")
        try Data(repeating: 1, count: 1_000_000).write(to: f)
        try FileManager.default.linkItem(at: f, to: dir.appendingPathComponent("b/file"))
        let a = DiskUsage.size(of: dir.appendingPathComponent("a"))
        let total = DiskUsage.size(of: dir)
        #expect(a > 0)
        #expect(total == a * 2)
    }

    @Test func dedupesNestedRoots() {
        let r = ProjectScanner.dedupe([URL(fileURLWithPath: "/tmp/x"), URL(fileURLWithPath: "/tmp/x/y"), URL(fileURLWithPath: "/tmp/z")])
        #expect(r.map(\.lastPathComponent).sorted() == ["x", "z"])
    }
}

struct CleanerGroupTests {
    @Test func leftoversSkippedWhenBundleFails() throws {
        let dir = Paths.home.appendingPathComponent(".sweep-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let leftover = dir.appendingPathComponent("leftover.plist")
        try Data("x".utf8).write(to: leftover)

        let missingBundle = CleanItem(url: dir.appendingPathComponent("Missing.app"), name: "Missing.app", size: 10,
                                      recommended: true, removal: .trash)
        let leftoverItem = CleanItem(url: leftover, name: "leftover.plist", size: 1, recommended: true, removal: .trash)
        let report = Cleaner.cleanGroups([[missingBundle, leftoverItem]])

        #expect(report.removed.isEmpty)
        #expect(report.failures.count == 2)
        #expect(report.failures.last?.reason == "앱 본체를 옮기지 못해 건너뜀")
        #expect(FileManager.default.fileExists(atPath: leftover.path))
    }

    @Test func singleItemGroupsDoNotSkipEachOther() {
        let a = CleanItem(url: Paths.home.appendingPathComponent(".sweep-missing-a"), name: "a", size: 1, recommended: true, removal: .trash)
        let b = CleanItem(url: Paths.home.appendingPathComponent(".sweep-missing-b"), name: "b", size: 1, recommended: true, removal: .trash)
        let report = Cleaner.clean([a, b])
        #expect(report.failures.count == 2)
        #expect(!report.failures.contains { $0.reason == "앱 본체를 옮기지 못해 건너뜀" })
    }
}

@Suite struct CleanerFinderFallbackTests {
    private let denied = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError)

    @Test func appsInApplicationsFallBackToFinder() {
        #expect(Cleaner.needsFinder(URL(fileURLWithPath: "/Applications/Slack.app"), error: denied))
    }

    @Test func otherPathsAndErrorsDoNot() {
        #expect(!Cleaner.needsFinder(URL(fileURLWithPath: "/Applications/Slack"), error: denied))
        #expect(!Cleaner.needsFinder(URL(fileURLWithPath: "/Users/x/Library/Caches/a.app"), error: denied))
        #expect(!Cleaner.needsFinder(URL(fileURLWithPath: "/Applications/Slack.app"),
                                     error: NSError(domain: NSCocoaErrorDomain, code: NSFileNoSuchFileError)))
    }
}

@Suite struct CleanerFinderHomeTests {
    @Test func rootOwnedItemsInHomeFallBackToFinder() {
        let denied = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError)
        #expect(Cleaner.needsFinder(Paths.home.appendingPathComponent("Library/Application Support/Logi"), error: denied))
        #expect(!Cleaner.needsFinder(URL(fileURLWithPath: "/etc/hosts"), error: denied))
    }
}

@Suite struct SystemSafetyTests {
    private func url(_ p: String) -> URL { URL(fileURLWithPath: p) }

    @Test func allowsDirectChildrenOfSystemFolders() throws {
        try Safety.checkSystem(url("/Library/LaunchDaemons/com.example.helper.plist"))
        try Safety.checkSystem(url("/Library/PrivilegedHelperTools/com.example.helper"))
        try Safety.checkSystem(url("/Library/Application Support/Example"))
    }

    @Test func refusesEverythingElse() {
        for p in ["/Library", "/Library/LaunchDaemons", "/Library/Application Support/Example/deep",
                  "/System/Library/LaunchDaemons/x.plist", "/usr/local/bin/x", "/Library/Preferences/SystemConfiguration",
                  "/Library/LaunchDaemons/com.apple.launchd.plist", "/Library/Application Support/Apple",
                  "/Library/LaunchDaemons/.hidden.plist", "/Library/Keychains/System.keychain"] {
            #expect(throws: SafetyError.self) { try Safety.checkSystem(url(p)) }
        }
    }

    @Test func removalChecksRouteSystemItems() {
        #expect(throws: SafetyError.self) { try Safety.check(url("/Library/LaunchDaemons"), removal: .systemTrash) }
        #expect(throws: SafetyError.self) { try Safety.check(url("/Library/LaunchDaemons/x.plist"), removal: .trash) }
    }

    @Test func quotingKeepsPathsLiteral() {
        #expect(Privileged.quote("/a b/it's") == "'/a b/it'\\''s'")
        #expect(Privileged.quote("$(rm -rf ~)") == "'$(rm -rf ~)'")
    }

    @Test func invalidPathsFailBeforeAnyPrompt() {
        let bad = Paths.home.appendingPathComponent("Documents/x")
        #expect(Privileged.trashSystemItems([bad])[bad] != nil)
        #expect(throws: SafetyError.self) { try Privileged.remove(bad.deletingLastPathComponent()) }
    }
}

@Suite struct SystemLeftoverScanTests {
    @Test func findsOnlyThisAppsSystemFiles() throws {
        let fm = FileManager.default
        let lib = fm.temporaryDirectory.appendingPathComponent("syslib-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: lib) }
        func make(_ rel: String, _ contents: String = "x") throws {
            let u = lib.appendingPathComponent(rel)
            try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try contents.write(to: u, atomically: true, encoding: .utf8)
        }
        let helper = lib.appendingPathComponent("PrivilegedHelperTools/org.other.tool").path
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>
        <key>Label</key><string>org.other.tool</string>
        <key>Program</key><string>\(helper)</string></dict></plist>
        """
        try make("LaunchDaemons/com.example.app.helper.plist")
        try make("LaunchAgents/com.example.app.agent.plist")
        try make("PrivilegedHelperTools/com.example.app.helper")
        try make("Application Support/com.example.app/data")
        try make("Preferences/com.example.app.plist")
        try make("Caches/com.example.apple/x")            // different bundle id sharing a prefix
        try make("LaunchDaemons/com.unrelated.plist")
        try make("Application Support/Unrelated/data")
        // A job named for another label whose program lives in the app bundle.
        let app = InstalledApp(url: URL(fileURLWithPath: "/Applications/Example.app"), name: "Example",
                               bundleID: "com.example.app", version: "1", size: 0, lastUsed: nil)
        try make("LaunchDaemons/org.other.tool.plist", plist.replacingOccurrences(of: helper, with: "/Applications/Example.app/Contents/MacOS/x"))

        let names = Set(AppUninstaller.systemCandidates(for: app, libraryRoot: lib).map(\.name))
        #expect(names == ["com.example.app.helper.plist", "com.example.app.agent.plist", "com.example.app.helper",
                          "com.example.app", "com.example.app.plist", "org.other.tool.plist"])
        #expect(AppUninstaller.systemCandidates(for: app, libraryRoot: lib).allSatisfy { $0.removal == .systemTrash })
    }

    @Test func appleAppsHaveNoSystemLeftovers() {
        let app = InstalledApp(url: URL(fileURLWithPath: "/Applications/Safari.app"), name: "Safari",
                               bundleID: "com.apple.Safari", version: "1", size: 0, lastUsed: nil)
        #expect(AppUninstaller.systemCandidates(for: app).isEmpty)
    }
}
