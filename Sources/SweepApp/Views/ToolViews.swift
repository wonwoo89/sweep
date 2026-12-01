import ServiceManagement
import SweepCore
import SwiftUI

// MARK: - Large files

struct LargeFilesView: View {
    @Environment(Store.self) private var store
    @State private var confirming = false

    var body: some View {
        @Bindable var store = store
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                PageHeader(symbol: "doc.badge.ellipsis", tint: .purple, title: "대용량 파일",
                           subtitle: "홈 폴더에서 큰 파일을 찾습니다. ~/Library, 숨김 폴더, node_modules 는 제외합니다.")
                HStack(spacing: 18) {
                    Picker("최소 크기", selection: $store.largeMinMB) {
                        ForEach([50, 100, 200, 500, 1000, 5000], id: \.self) { Text(DiskUsage.format(Int64($0) * 1_000_000)).tag($0) }
                    }
                    .fixedSize()
                    Picker("사용 안 한 기간", selection: $store.largeOlderDays) {
                        Text("전체").tag(0)
                        ForEach([30, 90, 180, 365], id: \.self) { Text("\($0)일 이상").tag($0) }
                    }
                    .fixedSize()
                    Button {
                        Task { await store.scanLarge() }
                    } label: { Label("찾기", systemImage: "magnifyingglass") }
                        .buttonStyle(GlassButtonStyle())
                        .disabled(store.largeScanning)
                    Spacer()
                }
                .font(.system(size: 12.5))
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .glass(12)
                ReportBanner()
            }
            .padding(.horizontal, 28)
            .padding(.top, 44)
            .padding(.bottom, 14)

            Group {
                if store.largeScanning {
                    EmptyState(symbol: "doc.text.magnifyingglass", title: "파일 찾는 중…", loading: true)
                } else if store.largeItems.isEmpty {
                    EmptyState(symbol: "doc.text.magnifyingglass",
                               title: store.largeScanned ? "조건에 맞는 파일이 없습니다" : "‘찾기’를 눌러 스캔하세요")
                } else {
                    ItemList(items: store.largeItems, selection: $store.largeSelection)
                }
            }
            .padding(.horizontal, 28)

            ActionFooter(count: store.largeSelectedItems.count, size: store.largeSelectedItems.reduce(0) { $0 + $1.size },
                         title: "휴지통", hint: "휴지통으로 이동 · 복구 가능") { confirming = true }
        }
        .task { if !store.largeScanned { await store.scanLarge() } }
        .confirmationDialog("\(store.largeSelectedItems.count)개 파일을 휴지통으로 옮길까요?", isPresented: $confirming,
                            titleVisibility: .visible) {
            Button("휴지통으로 이동", role: .destructive) { Task { await store.trashLarge() } }
        }
    }
}

// MARK: - Apps

struct AppsView: View {
    @Environment(Store.self) private var store

    var body: some View {
        @Bindable var store = store
        HStack(spacing: 16) {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Theme.tertiary)
                    TextField("앱 검색", text: $store.appSearch).textFieldStyle(.plain).font(.system(size: 13))
                    Menu {
                        Picker("정렬", selection: $store.appSort) {
                            ForEach(AppSort.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.inline)
                    } label: {
                        Image(systemName: "line.3.horizontal.decrease")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .padding(10)

                HStack {
                    Text(store.checkedApps.isEmpty ? "체크해서 여러 앱을 한 번에 제거" : "\(store.checkedApps.count)개 앱 선택됨")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(store.checkedApps.isEmpty ? Theme.tertiary : Theme.accent)
                    Spacer()
                    if !store.checkedApps.isEmpty {
                        Button("선택 해제") { store.checkedApps = [] }
                            .buttonStyle(.plain).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.secondary)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 6)

                if store.appsLoading {
                    EmptyState(symbol: "xmark.app", title: "앱 목록 읽는 중…", loading: true)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(store.visibleApps) { app in
                                AppRow(app: app, sized: store.appsSized, selected: store.selectedAppID == app.id,
                                       checked: store.checkedApps.contains(app.id),
                                       toggle: { store.toggleChecked(app) }) {
                                    store.selectedAppID = app.id
                                }
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.bottom, 8)
                    }
                }
            }
            .frame(width: 330)
            .glass()

            Group {
                if store.checkedApps.isEmpty {
                    AppDetail()
                } else {
                    BatchUninstallView()
                }
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 20)
        .padding(.top, 40)
        .padding(.bottom, 0)
        .task { if store.apps.isEmpty { await store.loadApps() } }
    }
}

struct AppRow: View {
    let app: InstalledApp
    let sized: Bool
    let selected: Bool
    let checked: Bool
    let toggle: () -> Void
    let select: () -> Void
    @State private var hover = false

    var body: some View {
        HStack(spacing: 10) {
            CheckCircle(isOn: checked)
                .opacity(app.isProtected ? 0.25 : 1)
                .padding(4)
                .contentShape(Rectangle())
                .onTapGesture(perform: toggle)
                .help(app.isProtected ? "macOS 기본 앱은 제거할 수 없습니다" : "일괄 제거에 추가")
            Image(nsImage: Icons.icon(app.url)).resizable().frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text(app.name).font(.system(size: 13.5, weight: .medium)).lineLimit(1)
                Text(app.lastUsed.map { "마지막 사용 \(formatDate($0))" } ?? "사용 기록 없음")
                    .font(.system(size: 11)).foregroundStyle(Theme.tertiary).lineLimit(1)
            }
            Spacer(minLength: 6)
            if sized {
                Text(DiskUsage.format(app.size)).font(.system(size: 12, weight: .medium)).monospacedDigit()
                    .foregroundStyle(Theme.secondary)
            } else {
                ProgressView().controlSize(.mini)
            }
        }
        .padding(.leading, 4)
        .padding(.trailing, 8)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color.white.opacity(selected ? 0.14 : hover ? 0.06 : 0)))
        .contentShape(Rectangle())
        .onTapGesture(perform: select)
        .onHover { hover = $0 }
    }
}

struct AppDetail: View {
    @Environment(Store.self) private var store
    @State private var confirming = false

    var body: some View {
        @Bindable var store = store
        if let app = store.selectedApp {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 16) {
                        Image(nsImage: Icons.icon(app.url)).resizable().frame(width: 64, height: 64)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(app.name).font(.system(size: 26, weight: .bold))
                            Text([app.version, app.bundleID].compactMap { $0 }.joined(separator: " · "))
                                .font(.system(size: 12.5)).foregroundStyle(Theme.secondary).textSelection(.enabled)
                            Text(Paths.tilde(app.url)).font(.system(size: 11.5)).foregroundStyle(Theme.tertiary)
                        }
                        Spacer()
                        Button("Finder에서 보기") { reveal(app.url) }.buttonStyle(GlassButtonStyle())
                    }
                    if app.isProtected {
                        Banner(kind: .info, text: "macOS 기본 앱이라 제거할 수 없습니다.")
                    }
                    if let m = store.appMessage {
                        Banner(kind: m.contains("완료") ? .success : .warning, text: m)
                    }
                    Text("앱 본체와 함께 지울 관련 파일입니다. 이름으로만 일치한 항목은 기본 선택되지 않습니다.")
                        .font(.system(size: 11.5)).foregroundStyle(Theme.tertiary)
                }
                .padding(.bottom, 12)

                if store.planLoading {
                    EmptyState(symbol: "xmark.app", title: "관련 파일 찾는 중…", loading: true)
                } else {
                    ItemList(items: store.plan, selection: $store.planSelection, showDate: false)
                }

                ActionFooter(count: store.planSelectedItems.count, size: store.planSelectedItems.reduce(0) { $0 + $1.size },
                             title: "제거", gradient: Theme.dangerGradient, disabled: app.isProtected,
                             hint: "휴지통으로 이동 · 복구 가능") { confirming = true }
                    .padding(.horizontal, -28)
            }
            .confirmationDialog("\(app.name)과(와) 선택한 관련 파일을 휴지통으로 옮길까요?", isPresented: $confirming,
                                titleVisibility: .visible) {
                Button("제거", role: .destructive) { Task { await store.uninstallSelected() } }
            } message: {
                Text("실행 중이면 먼저 종료하세요. 휴지통에서 복구할 수 있습니다.")
            }
        } else {
            VStack(spacing: 14) {
                IconTile(symbol: "xmark.app", tint: .cyan, size: 64)
                Text("앱 제거").font(.system(size: 28, weight: .bold))
                Text("왼쪽에서 앱을 고르면 앱 본체와 함께 ~/Library 에 남은\n설정·캐시·컨테이너를 찾아 제거합니다.\n체크박스로 여러 앱을 골라 한 번에 제거할 수도 있습니다.")
                    .font(.system(size: 13.5)).foregroundStyle(Theme.secondary).multilineTextAlignment(.center)
                if let m = store.appMessage {
                    Banner(kind: m.contains("완료") ? .success : .warning, text: m).frame(maxWidth: 520).padding(.top, 8)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Right panel when one or more apps are ticked.
struct BatchUninstallView: View {
    @Environment(Store.self) private var store
    @State private var confirming = false

    var body: some View {
        let apps = store.checkedAppList
        let running = apps.filter(store.isRunning)
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                PageHeader(symbol: "xmark.app", tint: .cyan, title: "앱 \(apps.count)개 일괄 제거",
                           subtitle: "앱 본체와 추천 관련 파일을 휴지통으로 옮깁니다. 본체를 옮기지 못한 앱은 관련 파일도 건드리지 않습니다.") {
                    Button("선택 해제") { store.checkedApps = [] }.buttonStyle(GlassButtonStyle())
                }
                if !running.isEmpty {
                    Banner(kind: .warning, text: "실행 중인 앱은 건너뜁니다: \(running.map(\.name).joined(separator: ", ")). 먼저 종료하세요.")
                }
                if let m = store.appMessage {
                    Banner(kind: m.contains("완료") ? .success : .warning, text: m)
                }
            }
            .padding(.bottom, 12)

            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(apps) { app in
                        BatchAppRow(app: app, running: store.isRunning(app))
                    }
                }
                .padding(8)
            }
            .glass()

            ActionFooter(count: apps.count - running.count, size: store.batchTotalSize,
                         title: "제거", gradient: Theme.dangerGradient, disabled: !store.batchLoading.isEmpty,
                         hint: store.batchLoading.isEmpty ? "휴지통으로 이동 · 복구 가능" : "관련 파일 찾는 중…") { confirming = true }
                .padding(.horizontal, -28)
        }
        .confirmationDialog("앱 \(apps.count - running.count)개와 관련 파일(\(DiskUsage.format(store.batchTotalSize)))을 휴지통으로 옮길까요?",
                            isPresented: $confirming, titleVisibility: .visible) {
            Button("제거", role: .destructive) { Task { await store.uninstallChecked() } }
        } message: {
            Text("휴지통에서 복구할 수 있습니다.")
        }
    }
}

private struct BatchAppRow: View {
    let app: InstalledApp
    let running: Bool
    @Environment(Store.self) private var store
    @State private var hover = false

    var body: some View {
        let items = store.batchItems(app)
        let leftovers = items.dropFirst()
        HStack(spacing: 12) {
            Image(nsImage: Icons.icon(app.url)).resizable().frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(app.name).font(.system(size: 13.5, weight: .medium)).lineLimit(1)
                    if running {
                        Text("실행 중").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.orange)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Color.orange.opacity(0.15), in: Capsule())
                    }
                }
                if store.batchLoading.contains(app.id) {
                    Text("관련 파일 찾는 중…").font(.system(size: 11.5)).foregroundStyle(Theme.tertiary)
                } else {
                    Text("본체 \(DiskUsage.format(items.first?.size ?? app.size)) · 관련 파일 \(leftovers.count)개 \(DiskUsage.format(leftovers.reduce(0) { $0 + $1.size }))")
                        .font(.system(size: 11.5)).foregroundStyle(Theme.tertiary)
                }
            }
            Spacer(minLength: 8)
            Text(DiskUsage.format(store.batchSize(app))).font(.system(size: 13.5, weight: .semibold)).monospacedDigit()
                .foregroundStyle(running ? Theme.tertiary : .white)
            Button {
                store.checkedApps.remove(app.id)
            } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.tertiary)
            }
            .buttonStyle(.plain)
            .help("목록에서 빼기")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(hover ? 0.07 : 0)))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .contextMenu {
            Button("Finder에서 보기") { reveal(app.url) }
        }
    }
}

// MARK: - Launch agents

struct AgentsView: View {
    @Environment(Store.self) private var store
    @State private var removing: LaunchItem?

    var body: some View {
        @Bindable var store = store
        VStack(alignment: .leading, spacing: 14) {
            PageHeader(symbol: "power", tint: .yellow, title: "시작 항목",
                       subtitle: "로그인·부팅 시 실행되는 LaunchAgent/Daemon. 전역 에이전트·시스템 데몬은 관리자 인증 후 바뀌고, Apple 항목은 바꿀 수 없습니다.") {
                HStack(spacing: 8) {
                    Toggle("Apple 항목", isOn: $store.showAppleAgents).toggleStyle(.checkbox).font(.system(size: 12.5))
                    Button("로그인 항목 설정") { NSWorkspace.shared.open(Permissions.loginItemsSettings) }
                        .buttonStyle(GlassButtonStyle())
                    Button {
                        Task { await store.loadAgents() }
                    } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(GlassButtonStyle())
                }
            }
            if let m = store.agentMessage {
                Banner(kind: .warning, text: m, buttonTitle: m.contains("sudo") ? "명령 복사" : nil) {
                    if let r = m.range(of: "sudo") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(String(m[r.lowerBound...]), forType: .string)
                    }
                }
            }

            if store.agentsLoading && store.agents.isEmpty {
                EmptyState(symbol: "power", title: "읽는 중…", loading: true)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(LaunchScope.allCases, id: \.self) { scope in
                            let group = store.visibleAgents.filter { $0.scope == scope }
                            if !group.isEmpty {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack {
                                        Text(scope.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.secondary)
                                        Text("\(group.count)").font(.system(size: 11)).foregroundStyle(Theme.tertiary)
                                        Spacer()
                                        if scope != .user {
                                            Text("변경 시 관리자 인증 필요").font(.system(size: 11)).foregroundStyle(Theme.tertiary)
                                        }
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.bottom, 4)
                                    ForEach(group) { item in
                                        AgentRow(item: item) { action in
                                            if action == .remove { removing = item } else { Task { await store.perform(action, on: item) } }
                                        }
                                    }
                                }
                                .padding(10)
                                .glass()
                            }
                        }
                    }
                    .padding(.bottom, 20)
                }
            }
        }
        .padding(.horizontal, 28)
        .padding(.top, 44)
        .task { if store.agents.isEmpty { await store.loadAgents() } }
        .confirmationDialog("\(removing?.label ?? "")을(를) 제거할까요?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), titleVisibility: .visible) {
            Button("언로드 후 휴지통으로", role: .destructive) {
                if let item = removing { Task { await store.perform(.remove, on: item) } }
            }
        } message: {
            Text("앱이 다시 설치하거나 등록할 수 있습니다. 앱 자체를 지우려면 ‘앱 제거’를 사용하세요.")
        }
    }
}

private struct AgentRow: View {
    let item: LaunchItem
    let act: (Store.AgentAction) -> Void
    @State private var hover = false

    var body: some View {
        HStack(spacing: 12) {
            Circle().fill(color).frame(width: 8, height: 8).shadow(color: color.opacity(0.7), radius: 4)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.label).font(.system(size: 13.5, weight: .medium)).lineLimit(1)
                Text(item.owningApp ?? item.program ?? "—").font(.system(size: 11.5)).foregroundStyle(Theme.tertiary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 2) {
                Text(item.status).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.secondary)
                Text([item.runAtLoad ? "로그인 시" : nil, item.keepAlive ? "상시 유지" : nil].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 11)).foregroundStyle(Theme.tertiary)
            }
            Menu {
                if item.isDisabled {
                    Button("활성화") { act(.enable) }
                } else {
                    Button("비활성화") { act(.disable) }
                }
                Button("제거…") { act(.remove) }
                Divider()
                Button("Finder에서 보기") { reveal(item.url) }
            } label: {
                Image(systemName: "ellipsis.circle").font(.system(size: 15))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(hover ? 0.06 : 0)))
        .onHover { hover = $0 }
        .help(item.url.path)
    }

    private var color: Color {
        if item.isDisabled { return .red }
        if item.pid != nil { return Theme.accent }
        return item.isLoaded ? Theme.accent2 : .gray
    }
}

// MARK: - Settings

struct SettingsView: View {
    @Environment(Store.self) private var store
    @AppStorage(MenuBarPrefs.showKey) private var showMenuBar = true
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    var body: some View {
        @Bindable var store = store
        Form {
            Section("일반") {
                Toggle("메뉴 막대에 표시", isOn: $showMenuBar)
                Toggle("로그인 시 실행", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, on in
                        do {
                            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                            loginError = nil
                        } catch {
                            loginError = error.localizedDescription
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }
                if let loginError {
                    Text(loginError).font(.caption).foregroundStyle(.orange)
                }
                Text("메뉴 막대가 켜져 있으면 창을 닫아도 앱이 메뉴 막대에 남습니다.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            UpdateSettingsSection()
            Section("프로젝트 빌드 산출물") {
                ForEach(store.projectRoots, id: \.self) { root in
                    HStack {
                        Image(systemName: "folder")
                        Text(root)
                        Spacer()
                        Button(role: .destructive) {
                            store.projectRoots.removeAll { $0 == root }
                        } label: { Image(systemName: "minus.circle") }.buttonStyle(.plain)
                    }
                }
                Button("폴더 추가…") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    panel.allowsMultipleSelection = true
                    if panel.runModal() == .OK {
                        for url in panel.urls where !store.projectRoots.contains(Paths.tilde(url)) {
                            store.projectRoots.append(Paths.tilde(url))
                        }
                    }
                }
                Stepper("미사용 기준: \(store.staleDays)일", value: $store.staleDays, in: 1...365)
            }
            Section("삭제 방식") {
                Toggle("영구 삭제 대신 휴지통으로 이동", isOn: $store.moveToTrash)
                Text("켜면 캐시·로그도 휴지통을 거칩니다. 휴지통을 비워야 공간이 확보됩니다.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("권한") {
                HStack {
                    Text("전체 디스크 접근")
                    Spacer()
                    Text(store.hasFullDiskAccess ? "허용됨" : "필요").foregroundStyle(store.hasFullDiskAccess ? .green : .orange)
                    Button("설정 열기") { NSWorkspace.shared.open(Permissions.fullDiskAccessSettings) }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 480, height: 640)
    }
}
