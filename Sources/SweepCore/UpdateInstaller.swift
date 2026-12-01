import Foundation

/// Downloads, verifies, and swaps in a new Sweep.app. UI-free so it can be tested with local files.
public enum UpdateInstaller {
    /// Rejects locations the app can't replace itself in.
    public static func checkLocation(_ target: URL) throws {
        if target.path.contains("/AppTranslocation/") {
            throw UpdateError.install("앱이 임시 위치에서 실행 중입니다. Sweep.app을 응용 프로그램 폴더로 옮긴 뒤 다시 실행해 주세요.")
        }
        let parent = target.deletingLastPathComponent().path
        guard FileManager.default.isWritableFile(atPath: parent) else {
            throw UpdateError.install("\(parent)에 쓸 권한이 없습니다. 릴리스 페이지에서 DMG를 받아 직접 설치해 주세요.")
        }
    }

    /// Downloads the DMG and its signature, verifies both the Ed25519 signature and the bundle inside,
    /// then copies the new app next to `target` (same volume, so the swap is a rename). Returns the copy.
    public static func stage(_ release: ReleaseInfo, publicKey: String, bundleID: String, next target: URL,
                             session: URLSession = .shared) async throws -> URL {
        guard let sigURL = release.signatureURL else { throw UpdateError.missingSignature }
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("sweep-update-\(UUID().uuidString)")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        let (dmgTemp, dmgResponse) = try await session.download(from: release.dmgURL)
        try checkResponse(dmgResponse)
        let dmg = work.appendingPathComponent("update.dmg")
        try fm.moveItem(at: dmgTemp, to: dmg)
        let (sigData, sigResponse) = try await session.data(from: sigURL)
        try checkResponse(sigResponse)

        let dmgData = try Data(contentsOf: dmg, options: .mappedIfSafe)
        guard Updates.verify(data: dmgData, signatureBase64: String(decoding: sigData, as: UTF8.self),
                             publicKeyBase64: publicKey)
        else { throw UpdateError.badSignature }

        let mount = work.appendingPathComponent("mnt")
        try fm.createDirectory(at: mount, withIntermediateDirectories: true)
        let attach = Shell.run("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-noautoopen",
                                                    "-mountpoint", mount.path, dmg.path])
        guard attach.ok else { throw UpdateError.badPackage("디스크 이미지를 열 수 없음 (\(attach.stderr.trimmed))") }
        defer { Shell.run("/usr/bin/hdiutil", ["detach", "-force", mount.path]) }

        let newApp = mount.appendingPathComponent("Sweep.app")
        let info = NSDictionary(contentsOf: newApp.appendingPathComponent("Contents/Info.plist")) as? [String: Any] ?? [:]
        guard info["CFBundleIdentifier"] as? String == bundleID else {
            throw UpdateError.badPackage("번들 ID가 다름")
        }
        guard (info["CFBundleShortVersionString"] as? String).flatMap(SemVer.init) == release.version else {
            throw UpdateError.badPackage("버전이 릴리스(\(release.version))와 다름")
        }
        let verify = Shell.run("/usr/bin/codesign", ["--verify", "--strict", newApp.path])
        guard verify.ok else { throw UpdateError.badPackage("코드 서명 검증 실패 (\(verify.stderr.trimmed))") }

        let staged = target.deletingLastPathComponent().appendingPathComponent(".Sweep-update-\(UUID().uuidString).app")
        let copy = Shell.run("/usr/bin/ditto", [newApp.path, staged.path])
        guard copy.ok else {
            try? fm.removeItem(at: staged)
            throw UpdateError.install("새 버전을 복사하지 못했습니다 (\(copy.stderr.trimmed))")
        }
        return staged
    }

    /// Replaces `target` with `staged`. The running process keeps its already-open files.
    public static func swap(_ target: URL, with staged: URL) throws {
        do {
            _ = try FileManager.default.replaceItemAt(target, withItemAt: staged)
        } catch {
            try? FileManager.default.removeItem(at: staged)
            throw UpdateError.install("앱을 교체하지 못했습니다: \(error.localizedDescription)")
        }
    }

    private static func checkResponse(_ response: URLResponse) throws {
        if response.url?.isFileURL == true { return }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw UpdateError.http(code) }
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
