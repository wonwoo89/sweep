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

@Suite struct CleanerTrashAdminTests {
    @Test func onlyItemsInsideTheTrashQualify() {
        let home = Paths.home
        #expect(Cleaner.isInTrash(home.appendingPathComponent(".Trash/Slack.app")))
        #expect(!Cleaner.isInTrash(home.appendingPathComponent(".Trash")))
        #expect(!Cleaner.isInTrash(home.appendingPathComponent(".Trash/../Documents")))
        #expect(!Cleaner.isInTrash(home.appendingPathComponent("Documents/a")))
        #expect(!Cleaner.isInTrash(URL(fileURLWithPath: "/Applications/Slack.app")))
    }

    @Test func adminRemovalRefusesPathsOutsideTheTrash() {
        #expect(throws: CleanerError.self) { try Cleaner.removeAsAdmin(Paths.home.appendingPathComponent("Documents/x")) }
    }
}
