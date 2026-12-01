import Foundation
import SweepCore

// MARK: - Output helpers

let stdoutTTY = isatty(1) != 0
let stderrTTY = isatty(2) != 0

func paint(_ s: String, _ code: String) -> String { stdoutTTY ? "\u{1B}[\(code)m\(s)\u{1B}[0m" : s }
func bold(_ s: String) -> String { paint(s, "1") }
func dim(_ s: String) -> String { paint(s, "2") }
func green(_ s: String) -> String { paint(s, "32") }
func yellow(_ s: String) -> String { paint(s, "33") }
func red(_ s: String) -> String { paint(s, "31") }
func cyan(_ s: String) -> String { paint(s, "36") }

func lpad(_ s: String, _ width: Int) -> String { String(repeating: " ", count: max(0, width - s.count)) + s }
func size(_ b: Int64) -> String { DiskUsage.format(b) }

func status(_ message: String) {
    guard stderrTTY else { return }
    FileHandle.standardError.write(Data("\u{1B}[2K\r\(message)".utf8))
}

func clearStatus() { if stderrTTY { FileHandle.standardError.write(Data("\u{1B}[2K\r".utf8)) } }

func fail(_ message: String, code: Int32 = 1) -> Never {
    clearStatus()
    FileHandle.standardError.write(Data((red("오류: ") + message + "\n").utf8))
    exit(code)
}

let dateFormatter: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd"
    return f
}()

func day(_ d: Date?) -> String { d.map(dateFormatter.string) ?? "-" }

func printJSON<T: Encodable>(_ value: T) {
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    enc.dateEncodingStrategy = .iso8601
    guard let data = try? enc.encode(value) else { fail("JSON 인코딩 실패") }
    print(String(decoding: data, as: UTF8.self))
}

func confirm(_ question: String) -> Bool {
    print(question + " [y/N] ", terminator: "")
    fflush(stdout)
    guard let line = readLine() else { return false }
    return ["y", "yes", "ㅛ"].contains(line.trimmingCharacters(in: .whitespaces).lowercased())
}

// MARK: - Arguments

struct Args {
    var positionals: [String] = []
    var flags: Set<String> = []
    var options: [String: [String]] = [:]

    static let valued: Set<String> = ["--min", "--older", "--root", "--days", "--sort"]
    static let aliases: [String: String] = ["-y": "--yes", "-n": "--dry-run", "-h": "--help", "-a": "--all", "-d": "--details"]

    init(_ raw: [String]) {
        var i = 0
        while i < raw.count {
            let a = Args.aliases[raw[i]] ?? raw[i]
            if a.hasPrefix("--"), let eq = a.firstIndex(of: "=") {
                options[String(a[..<eq]), default: []].append(String(a[a.index(after: eq)...]))
                i += 1
                continue
            }
            if Args.valued.contains(a) {
                guard i + 1 < raw.count else { fail("\(a) 에 값이 필요합니다.") }
                options[a, default: []].append(raw[i + 1])
                i += 2
                continue
            }
            if a.hasPrefix("-") && a.count > 1 {
                flags.insert(a)
            } else {
                positionals.append(a)
            }
            i += 1
        }
    }

    func has(_ flag: String) -> Bool { flags.contains(flag) }
    func value(_ key: String) -> String? { options[key]?.last }
    func values(_ key: String) -> [String] { options[key] ?? [] }

    func int(_ key: String) -> Int? {
        guard let v = value(key) else { return nil }
        guard let n = Int(v) else { fail("\(key) 는 숫자여야 합니다: \(v)") }
        return n
    }

    var scanOptions: ScanOptions {
        let roots = values("--root").map(Paths.expand)
        return ScanOptions(projectRoots: roots.isEmpty ? nil : roots, projectStaleDays: int("--days") ?? 14)
    }

    func categories(default def: [JunkCategory]) -> [JunkCategory] {
        if positionals.isEmpty { return def }
        return positionals.map { name in
            guard let c = JunkCategory(rawValue: name.lowercased()) else {
                fail("알 수 없는 카테고리: \(name)\n카테고리: \(JunkCategory.allCases.map(\.rawValue).joined(separator: " "))")
            }
            return c
        }
    }
}

// MARK: - Rendering

func printItem(_ item: CleanItem, selected: Bool) {
    let mark = selected ? green("✓") : dim("·")
    var line = "  \(lpad(size(item.size), 10))  \(mark)  \(item.name)"
    if let d = item.detail { line += dim("  \(d)") }
    if let n = item.note { line += "  " + yellow(n) }
    print(line)
}

func printResults(_ results: [ScanResult], details: Bool, includeAll: Bool) {
    print(bold("  \(lpad("전체", 10))  \(lpad("추천", 10))  카테고리"))
    for r in results {
        let count = dim("(\(r.items.count)개)")
        print("  \(lpad(size(r.totalSize), 10))  \(green(lpad(size(r.recommendedSize), 10)))  \(r.category.title) \(count) \(dim(r.category.rawValue))")
        for issue in r.issues { print("  " + yellow("⚠ \(issue)")) }
        if details {
            for item in r.items { printItem(item, selected: includeAll || item.recommended) }
            if !r.items.isEmpty { print("") }
        }
    }
}

// MARK: - Commands

func cmdScan(_ a: Args) {
    let cats = a.categories(default: JunkCategory.allCases)
    status("스캔 중: \(cats.map(\.title).joined(separator: ", "))…")
    let results = JunkScanner.scan(cats, options: a.scanOptions)
    clearStatus()
    if a.has("--json") { return printJSON(results) }
    printResults(results, details: a.has("--details"), includeAll: false)
    let rec = results.reduce(Int64(0)) { $0 + $1.recommendedSize }
    print("\n추천 항목 정리 시 확보: \(bold(green(size(rec))))  " + dim("→ sweep clean [카테고리] (--details 로 항목 보기)"))
}

func cmdClean(_ a: Args) {
    let cats = a.categories(default: JunkCategory.defaultClean)
    status("스캔 중…")
    let results = JunkScanner.scan(cats, options: a.scanOptions)
    clearStatus()
    let includeAll = a.has("--all")
    var items = results.flatMap { includeAll ? $0.items : $0.recommendedItems }
    if a.has("--to-trash") {
        for i in items.indices where items[i].removal == .delete && !items[i].url.path.contains("/.Trash/") {
            items[i].removal = .trash
        }
    }
    printResults(results, details: a.has("--details") || a.has("--dry-run"), includeAll: includeAll)
    let total = items.reduce(Int64(0)) { $0 + $1.size }
    guard !items.isEmpty else { return print("\n정리할 항목이 없습니다.") }

    let verb = a.has("--to-trash") ? "휴지통으로 이동" : "삭제"
    print("\n\(items.count)개 항목, \(bold(size(total))) \(verb) 예정")
    if a.has("--dry-run") { return print(dim("(dry-run — 아무것도 지우지 않았습니다)")) }
    if cats.contains(.trash) { print(yellow("휴지통 항목은 영구 삭제되어 복구할 수 없습니다.")) }
    guard a.has("--yes") || confirm("계속할까요?") else { return print("취소했습니다.") }
    runClean(items)
}

func runClean(_ items: [CleanItem]) {
    let report = Cleaner.clean(items) { i, n, item in status("[\(i + 1)/\(n)] \(item.name)") }
    clearStatus()
    printReport(report)
}

func printReport(_ report: CleanReport) {
    if report.freed > 0 { print(green("✓ \(size(report.freed)) 확보")) }
    if report.trashed > 0 { print(green("✓ \(size(report.trashed)) 휴지통으로 이동") + dim(" (휴지통을 비워야 공간이 확보됩니다)")) }
    if !report.failures.isEmpty {
        print(yellow("⚠ \(report.failures.count)개 항목 실패:"))
        for f in report.failures.prefix(30) { print("  \(f.item.name)  " + dim(f.reason)) }
        if report.failures.count > 30 { print(dim("  … 외 \(report.failures.count - 30)개")) }
    }
}

func cmdLarge(_ a: Args) {
    var opts = LargeFileOptions()
    if let m = a.value("--min") {
        guard let b = DiskUsage.parse(m) else { fail("--min 형식: 200M, 1G 등") }
        opts.minSize = b
    }
    opts.olderThanDays = a.int("--older")
    let roots = a.values("--root").map(Paths.expand)
    if !roots.isEmpty { opts.roots = roots }
    status("큰 파일 찾는 중 (\(opts.roots.map(Paths.tilde).joined(separator: ", ")))…")
    let items = LargeFileScanner.scan(opts)
    clearStatus()
    if a.has("--json") { return printJSON(items) }
    guard !items.isEmpty else { return print("\(size(opts.minSize)) 이상인 파일이 없습니다.") }
    print(bold("  \(lpad("크기", 10))  마지막 사용  경로"))
    for i in items {
        print("  \(lpad(size(i.size), 10))  \(day(i.lastUsed))  \(i.detail ?? "")/\(bold(i.name))")
    }
    let total = items.reduce(Int64(0)) { $0 + $1.size }
    print("\n\(items.count)개, 합계 \(bold(size(total)))  " + dim("→ sweep rm <경로…> 로 휴지통 이동"))
}

func cmdRemove(_ a: Args) {
    guard !a.positionals.isEmpty else { fail("지울 경로를 지정하세요: sweep rm <경로…>") }
    let removal: Removal = a.has("--permanent") ? .delete : .trash
    var items: [CleanItem] = []
    for p in a.positionals {
        let url = Paths.expand(p)
        guard FileManager.default.fileExists(atPath: url.path) else { fail("없는 경로: \(p)") }
        do { try Safety.check(url, removal: removal) } catch { fail(error.localizedDescription) }
        items.append(CleanItem(url: url, name: Paths.tilde(url), size: DiskUsage.size(of: url), recommended: true, removal: removal))
    }
    for i in items { printItem(i, selected: true) }
    let verb = removal == .delete ? "영구 삭제" : "휴지통으로 이동"
    guard a.has("--yes") || confirm("\(items.count)개 항목을 \(verb)할까요?") else { return print("취소했습니다.") }
    runClean(items)
}

func cmdApps(_ a: Args) {
    status("앱 목록 읽는 중…")
    var apps = AppUninstaller.listApps(withSizes: !a.has("--no-size"))
    clearStatus()
    if let q = a.positionals.first?.lowercased() {
        apps = apps.filter { $0.name.lowercased().contains(q) || ($0.bundleID?.lowercased().contains(q) ?? false) }
    }
    switch a.value("--sort") ?? (a.has("--no-size") ? "name" : "size") {
    case "size": apps.sort { $0.size > $1.size }
    case "used": apps.sort { ($0.lastUsed ?? .distantPast) < ($1.lastUsed ?? .distantPast) }
    default: break
    }
    if a.has("--json") { return printJSON(apps) }
    print(bold("  \(lpad("크기", 10))  마지막 사용  앱"))
    for app in apps {
        var line = "  \(lpad(a.has("--no-size") ? "-" : size(app.size), 10))  \(day(app.lastUsed))  \(app.name)"
        if let v = app.version { line += dim(" \(v)") }
        if let b = app.bundleID { line += dim("  \(b)") }
        if app.isProtected { line += yellow("  (기본 앱)") }
        print(line)
    }
    print(dim("\n\(apps.count)개 앱 — sweep uninstall <앱 이름|번들ID…> 로 제거 (여러 개 가능)"))
}

func cmdUninstall(_ a: Args) {
    guard !a.positionals.isEmpty else { fail("제거할 앱을 지정하세요: sweep uninstall <앱 이름|번들ID|경로…>") }
    status("앱 찾는 중…")
    let installed = AppUninstaller.listApps(withSizes: false)
    var apps: [InstalledApp] = []
    for query in a.positionals {
        do {
            let app = try AppUninstaller.resolve(query, in: installed)
            if !apps.contains(app) { apps.append(app) }
        } catch { fail(error.localizedDescription) }
    }

    let includeAll = a.has("--all")
    var groups: [(InstalledApp, [CleanItem])] = []
    var blocked: [String] = []
    for app in apps {
        status("\(app.name) 관련 파일 찾는 중…")
        var plan = AppUninstaller.plan(for: app)
        clearStatus()
        if a.has("--keep-app") { plan.removeFirst() }
        print(bold("\(app.name)") + dim("  \(app.bundleID ?? "-")  \(Paths.tilde(app.url))"))
        for item in plan { printItem(item, selected: includeAll || item.recommended) }
        let items = plan.filter { includeAll || $0.recommended }
        let skipped = plan.count - items.count
        if skipped > 0 { print(dim("  (· 표시 \(skipped)개는 제외 — 포함하려면 --all)")) }
        do {
            try AppUninstaller.validate(app)
            groups.append((app, items))
        } catch {
            blocked.append(app.name)
            print("  " + yellow("⚠ \(error.localizedDescription) — 건너뜀"))
        }
        print("")
    }

    let total = groups.flatMap(\.1).reduce(Int64(0)) { $0 + $1.size }
    print("앱 \(groups.count)개, \(groups.flatMap(\.1).count)개 항목, \(bold(size(total))) 휴지통으로 이동 예정")
    if a.has("--dry-run") { return print(dim("(dry-run — 아무것도 지우지 않았습니다)")) }
    guard !groups.isEmpty else { fail("제거할 수 있는 앱이 없습니다.") }
    let names = groups.map(\.0.name).joined(separator: ", ")
    guard a.has("--yes") || confirm("\(names) 을(를) 제거할까요?") else { return print("취소했습니다.") }

    // App bundle first; if it can't be moved, that app's leftovers are left alone.
    let report = Cleaner.cleanGroups(groups.map(\.1)) { i, n, item in status("[\(i + 1)/\(n)] \(item.name)") }
    clearStatus()
    printReport(report)
}

func cmdAgents(_ a: Args) {
    let sub = a.positionals.first
    if let sub, ["disable", "enable", "remove"].contains(sub) {
        guard a.positionals.count >= 2 else { fail("라벨을 지정하세요: sweep agents \(sub) <label>") }
        let label = a.positionals[1]
        guard let item = LaunchAgents.list().first(where: { $0.label == label }) else { fail("'\(label)' 항목이 없습니다.") }
        if sub == "remove" && !a.has("--yes") && !confirm("\(label) 을(를) 언로드하고 plist 를 휴지통으로 옮길까요?") {
            return print("취소했습니다.")
        }
        do {
            switch sub {
            case "disable": try LaunchAgents.disable(item)
            case "enable": try LaunchAgents.enable(item)
            default: try LaunchAgents.remove(item)
            }
        } catch { fail(error.localizedDescription) }
        return print(green("✓ \(label) \(sub == "disable" ? "비활성화" : sub == "enable" ? "활성화" : "제거")됨"))
    }

    var items = LaunchAgents.list()
    if !a.has("--all") { items = items.filter { !$0.isApple } }
    if a.has("--json") { return printJSON(items) }
    for scope in LaunchScope.allCases {
        let group = items.filter { $0.scope == scope }
        guard !group.isEmpty else { continue }
        print(bold("\n\(scope.title)") + dim("  \(group.first!.url.deletingLastPathComponent().path)"))
        for i in group {
            let dot = i.isDisabled ? red("✕") : i.pid != nil ? green("●") : i.isLoaded ? cyan("○") : dim("○")
            var line = "  \(dot) \(i.label)"
            if let app = i.owningApp { line += "  " + cyan(app) } else if let p = i.program { line += dim("  \(p)") }
            line += dim("  [\(i.status)\(i.runAtLoad ? ", 로그인 시 실행" : "")\(i.keepAlive ? ", 상시 유지" : "")]")
            print(line)
        }
    }
    print(dim("\n● 실행 중  ○ 로드됨/안 됨  ✕ 비활성 — sweep agents disable|enable|remove <label> (시스템 항목은 관리자 인증 필요, Apple 항목 제외)"))
    print(dim("앱이 등록한 로그인 항목은 시스템 설정 > 일반 > 로그인 항목에서 관리합니다."))
}

func cmdDoctor(_ a: Args) {
    for c in Permissions.doctor() {
        print("\(c.ok ? green("✓") : yellow("⚠")) \(bold(c.title))  \(c.detail)")
    }
}

let usage = """
\(bold("sweep")) — macOS 정리 도구

\(bold("사용법")): sweep <명령> [옵션]

\(bold("정리"))
  scan [카테고리…]        정리 가능한 용량 스캔 (기본: 전체)
      -d, --details         항목별 목록      --json  JSON 출력
  clean [카테고리…]       추천 항목 정리 (기본: 휴지통 제외 전체)
      -n, --dry-run         지우지 않고 계획만 표시
      -a, --all             추천되지 않은 항목도 포함
      -y, --yes             확인 없이 실행
      --to-trash            영구 삭제 대신 휴지통으로 이동
  공통: --root <경로> (프로젝트 스캔 루트, 반복 가능), --days <N> (프로젝트 미사용 기준, 기본 14)

  카테고리: \(JunkCategory.allCases.map(\.rawValue).joined(separator: " "))

\(bold("파일"))
  large [--min 200M] [--older <일>] [--root <경로>]   큰 파일 찾기
  rm <경로…> [--permanent] [-y]                       안전 검사 후 휴지통으로 이동

\(bold("앱"))
  apps [검색어] [--sort size|name|used] [--no-size]   설치된 앱과 크기
  uninstall <앱 이름|번들ID|경로…> [-n] [-a] [-y] [--keep-app]
                                                      앱과 관련 파일 제거 (휴지통, 여러 개 가능)

\(bold("시작 항목"))
  agents [--all]                     LaunchAgents/Daemons 목록 (--all: Apple 항목 포함)
  agents disable|enable|remove <label>

\(bold("기타"))
  doctor                             권한·도구 상태 점검
"""

// MARK: - Main

let raw = Array(CommandLine.arguments.dropFirst())
guard let command = raw.first, command != "help", command != "--help", command != "-h" else {
    print(usage)
    exit(0)
}
let args = Args(Array(raw.dropFirst()))
if args.has("--help") {
    print(usage)
    exit(0)
}

switch command {
case "scan": cmdScan(args)
case "clean": cmdClean(args)
case "large": cmdLarge(args)
case "rm": cmdRemove(args)
case "apps": cmdApps(args)
case "uninstall": cmdUninstall(args)
case "agents": cmdAgents(args)
case "doctor": cmdDoctor(args)
default: fail("알 수 없는 명령: \(command)\n\(usage)")
}
