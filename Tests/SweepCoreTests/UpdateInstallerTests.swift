import CryptoKit
import Foundation
import Testing
@testable import SweepCore

/// Builds real (tiny) app bundles and DMGs with hdiutil, then runs the installer against file:// URLs.
@Suite(.serialized)
struct UpdateInstallerTests {
    let bundleID = "dev.local.sweep.test"
    let key = Curve25519.Signing.PrivateKey()
    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("sweep-installer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private var publicKey: String { key.publicKey.rawRepresentation.base64EncodedString() }

    private func makeApp(at url: URL, version: String, id: String? = nil) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleIdentifier": id ?? bundleID, "CFBundleShortVersionString": version,
                                   "CFBundleExecutable": "Sweep", "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: url.appendingPathComponent("Contents/Info.plist"))
        try fm.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: url.appendingPathComponent("Contents/MacOS/Sweep"))
        #expect(Shell.run("/usr/bin/codesign", ["--force", "--sign", "-", url.path]).ok)
    }

    /// Returns a release pointing at a signed DMG that contains Sweep.app at `version`.
    private func makeRelease(version: String, appVersion: String? = nil, id: String? = nil,
                             tamper: Bool = false) throws -> ReleaseInfo {
        let src = root.appendingPathComponent("src-\(UUID().uuidString)")
        try makeApp(at: src.appendingPathComponent("Sweep.app"), version: appVersion ?? version, id: id)
        let dmg = root.appendingPathComponent("Sweep-\(version)-\(UUID().uuidString).dmg")
        let r = Shell.run("/usr/bin/hdiutil", ["create", "-volname", "Sweep", "-srcfolder", src.path,
                                               "-format", "UDZO", "-fs", "HFS+", dmg.path])
        #expect(r.ok, "hdiutil create: \(r.stderr)")
        var data = try Data(contentsOf: dmg)
        let sig = try key.signature(for: data).base64EncodedString()
        if tamper {
            data[data.count / 2] ^= 0xFF
            try data.write(to: dmg)
        }
        let sigURL = dmg.appendingPathExtension("sig")
        try Data(sig.utf8).write(to: sigURL)
        return ReleaseInfo(version: SemVer(version)!, tag: "v\(version)", notes: "", pageURL: dmg,
                           dmgURL: dmg, signatureURL: sigURL, publishedAt: nil)
    }

    private func installedVersion(_ app: URL) -> String? {
        (NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) as? [String: Any])?["CFBundleShortVersionString"] as? String
    }

    private func leftovers(_ dir: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix(".Sweep-update-") }
    }

    @Test func installsSignedUpdateInPlace() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let apps = root.appendingPathComponent("Applications")
        let target = apps.appendingPathComponent("Sweep.app")
        try makeApp(at: target, version: "0.1.0")

        let release = try makeRelease(version: "0.2.0")
        try UpdateInstaller.checkLocation(target)
        let staged = try await UpdateInstaller.stage(release, publicKey: publicKey, bundleID: bundleID, next: target)
        #expect(staged.deletingLastPathComponent().standardizedFileURL == apps.standardizedFileURL)
        try UpdateInstaller.swap(target, with: staged)

        #expect(installedVersion(target) == "0.2.0")
        #expect(try leftovers(apps).isEmpty)
        #expect(Shell.run("/usr/bin/codesign", ["--verify", "--strict", target.path]).ok)
    }

    @Test func rejectsTamperedDMG() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appendingPathComponent("Applications/Sweep.app")
        try makeApp(at: target, version: "0.1.0")
        let release = try makeRelease(version: "0.2.0", tamper: true)

        await #expect(throws: UpdateError.self) {
            _ = try await UpdateInstaller.stage(release, publicKey: publicKey, bundleID: bundleID, next: target)
        }
        #expect(installedVersion(target) == "0.1.0")
    }

    @Test func rejectsWrongKeyVersionAndBundleID() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appendingPathComponent("Applications/Sweep.app")
        try makeApp(at: target, version: "0.1.0")
        let otherKey = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()

        let good = try makeRelease(version: "0.2.0")
        await #expect(throws: UpdateError.self) {
            _ = try await UpdateInstaller.stage(good, publicKey: otherKey, bundleID: bundleID, next: target)
        }
        let wrongVersion = try makeRelease(version: "0.3.0", appVersion: "0.2.9")
        await #expect(throws: UpdateError.self) {
            _ = try await UpdateInstaller.stage(wrongVersion, publicKey: publicKey, bundleID: bundleID, next: target)
        }
        let wrongID = try makeRelease(version: "0.4.0", id: "com.example.other")
        await #expect(throws: UpdateError.self) {
            _ = try await UpdateInstaller.stage(wrongID, publicKey: publicKey, bundleID: bundleID, next: target)
        }
        #expect(installedVersion(target) == "0.1.0")
        #expect(try leftovers(target.deletingLastPathComponent()).isEmpty)
    }

    @Test func refusesTranslocatedApps() {
        let url = URL(fileURLWithPath: "/private/var/folders/x/AppTranslocation/ABC/d/Sweep.app")
        #expect(throws: UpdateError.self) { try UpdateInstaller.checkLocation(url) }
    }
}
