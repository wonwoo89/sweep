import AppKit
import Foundation
import Security
import SweepCore

/// Checks GitHub releases and installs a newer, signature-verified build in place.
/// Disabled when the bundle has no `SweepUpdateRepo` / `SweepUpdatePublicKey` (local or unsigned builds).
@Observable @MainActor
final class Updater {
    static let shared = Updater()

    enum Phase: Equatable {
        case idle, checking, upToDate, available, downloading, installing
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    private(set) var latest: ReleaseInfo?
    private(set) var lastChecked: Date?
    var showSheet = false
    var autoCheck: Bool {
        didSet { UserDefaults.standard.set(autoCheck, forKey: Self.autoCheckKey) }
    }

    let current: SemVer?
    private let repo: String?
    private let publicKey: String?
    private var loop: Task<Void, Never>?

    private static let autoCheckKey = "autoCheckUpdates"
    private static let interval: Duration = .seconds(6 * 3600)

    init(bundle: Bundle = .main) {
        let info = bundle.infoDictionary ?? [:]
        current = (info["CFBundleShortVersionString"] as? String).flatMap(SemVer.init)
        repo = (info["SweepUpdateRepo"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        publicKey = (info["SweepUpdatePublicKey"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        autoCheck = UserDefaults.standard.object(forKey: Self.autoCheckKey) as? Bool ?? true
    }

    var isConfigured: Bool { repo != nil && publicKey != nil && current != nil }
    var isAvailable: Bool { (latest != nil && [.available, .downloading, .installing].contains(phase)) || isFailedWithUpdate }
    private var isFailedWithUpdate: Bool {
        if case .failed = phase, let latest, let current { return current < latest.version }
        return false
    }
    var isBusy: Bool { [.checking, .downloading, .installing].contains(phase) }
    var currentText: String { current?.description ?? "알 수 없음" }

    /// True when this build has no signing certificate (ad-hoc), so TCC grants follow the cdhash
    /// and won't carry over to the next version.
    let isAdHocSigned: Bool = {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any]
        else { return true }
        return (dict[kSecCodeInfoCertificates as String] as? [Any])?.isEmpty ?? true
    }()

    /// Checks shortly after launch, then every 6 hours while `autoCheck` is on.
    func startAutomaticChecks() {
        guard isConfigured, loop == nil else { return }
        loop = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            while !Task.isCancelled {
                if let self, self.autoCheck, !self.isBusy, !self.isAvailable { await self.check() }
                try? await Task.sleep(for: Self.interval)
            }
        }
    }

    func check() async {
        guard let repo, let current, !isBusy else { return }
        phase = .checking
        do {
            let release = try await Updates.fetchLatest(repo: repo)
            lastChecked = Date()
            if let release, current < release.version {
                latest = release
                phase = .available
            } else {
                latest = nil
                phase = .upToDate
            }
        } catch {
            lastChecked = Date()
            phase = .failed("업데이트를 확인하지 못했습니다: \(error.localizedDescription)")
        }
    }

    /// Opens the update sheet and checks right away (menu command / settings button).
    func checkFromUser() {
        showSheet = true
        if !isBusy && !isAvailable { Task { await check() } }
    }

    func install() async {
        guard let latest, let publicKey, !isBusy else { return }
        let target = Bundle.main.bundleURL
        do {
            try UpdateInstaller.checkLocation(target)
            phase = .downloading
            let staged = try await UpdateInstaller.stage(latest, publicKey: publicKey,
                                                         bundleID: Bundle.main.bundleIdentifier ?? "", next: target)
            phase = .installing
            try await Task.detached { try UpdateInstaller.swap(target, with: staged) }.value
            Self.relaunch(target)
        } catch {
            phase = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    /// Snapshot mode only: pretend `release` is available without touching the network.
    func simulateAvailable(_ release: ReleaseInfo) {
        latest = release
        phase = .available
    }

    func openReleasePage() {
        if let url = latest?.pageURL { NSWorkspace.shared.open(url) }
    }

    /// Waits for this process to exit, then reopens the (replaced) bundle.
    private static func relaunch(_ target: URL) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$2\"",
                       "sh", String(getpid()), target.path]
        try? p.run()
        // The bundle is already replaced, so quitting can't lose anything. An open sheet can swallow
        // terminate(_:), which would leave the helper above waiting forever; exit if it doesn't quit.
        Updater.shared.showSheet = false
        NSApp.terminate(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { exit(0) }
    }
}
