import Foundation

public enum Permissions {
    public static let fullDiskAccessSettings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!
    public static let loginItemsSettings = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!

    /// TCC.db is only readable with Full Disk Access (access(2) lies, so actually open it).
    public static func hasFullDiskAccess() -> Bool {
        let tcc = Paths.lib("Application Support/com.apple.TCC/TCC.db")
        if let h = try? FileHandle(forReadingFrom: tcc) {
            try? h.close()
            return true
        }
        return (try? FileManager.default.contentsOfDirectory(atPath: Paths.lib("Safari").path)) != nil
    }

    public struct Check: Sendable {
        public let title: String
        public let ok: Bool
        public let detail: String
    }

    public static func doctor() -> [Check] {
        var checks: [Check] = []
        let fda = hasFullDiskAccess()
        checks.append(Check(title: "전체 디스크 접근 권한", ok: fda,
                            detail: fda ? "휴지통·메일·Safari 캐시를 읽을 수 있습니다."
                                : "휴지통·메일 첨부 등이 비어 보입니다. 시스템 설정 > 개인정보 보호 및 보안 > 전체 디스크 접근 권한에 이 앱(CLI는 터미널 앱)을 추가하세요."))

        let sel = Shell.run("/usr/bin/xcode-select", ["-p"])
        let path = sel.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let isCLT = path.contains("CommandLineTools")
        checks.append(Check(title: "xcode-select", ok: sel.ok && !isCLT,
                            detail: !sel.ok ? "개발자 도구가 설치되지 않았습니다."
                                : isCLT ? "\(path) — 시뮬레이터 정리에 Xcode 경로가 필요합니다: sudo xcode-select -s /Applications/Xcode.app/Contents/Developer"
                                : path))

        let simctl = Shell.run("/usr/bin/xcrun", ["-f", "simctl"])
        checks.append(Check(title: "simctl", ok: simctl.ok,
                            detail: simctl.ok ? simctl.stdout.trimmingCharacters(in: .whitespacesAndNewlines) : "찾을 수 없음 — 시뮬레이터 항목은 건너뜁니다."))

        let roots = ProjectScanner.defaultRoots()
        checks.append(Check(title: "프로젝트 폴더", ok: !roots.isEmpty,
                            detail: roots.isEmpty ? "기본 위치(\(ProjectScanner.candidateRootNames.joined(separator: ", ")))가 없습니다. --root 로 지정하세요."
                                : roots.map(Paths.tilde).joined(separator: ", ")))
        return checks
    }
}
