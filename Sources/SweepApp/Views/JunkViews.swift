import SweepCore
import SwiftUI

extension Notification.Name {
    static let sweepCleaned = Notification.Name("sweepCleaned")
}

// MARK: - Sidebar

struct Sidebar: View {
    @Environment(Store.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            SidebarItem(route: .overview, title: "스마트 스캔", symbol: "sparkles", tint: Theme.accent2) { EmptyView() }
                .padding(.bottom, 6)

            SectionLabel("정리")
            ForEach(JunkCategory.allCases) { c in
                SidebarItem(route: .category(c), title: c.shortTitle, symbol: c.symbol, tint: c.tint) { trailing(c) }
            }

            SectionLabel("도구").padding(.top, 8)
            SidebarItem(route: .large, title: "대용량 파일", symbol: "doc.badge.ellipsis", tint: .purple) { EmptyView() }
            SidebarItem(route: .apps, title: "앱 제거", symbol: "xmark.app", tint: .cyan) { EmptyView() }
            SidebarItem(route: .agents, title: "시작 항목", symbol: "power", tint: .yellow) { EmptyView() }

            Spacer()
            UpdateSidebarCard()
            HStack(spacing: 7) {
                Circle().fill(store.hasFullDiskAccess ? Theme.accent : Color.orange).frame(width: 7, height: 7)
                Text(store.hasFullDiskAccess ? "전체 디스크 접근 허용됨" : "전체 디스크 접근 권한 없음")
                    .font(.system(size: 11.5)).foregroundStyle(Theme.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 14)
        }
        .padding(.horizontal, 12)
        .padding(.top, 48)
        .frame(width: 240)
        .background(Color.black.opacity(0.18))
    }

    @ViewBuilder
    private func trailing(_ c: JunkCategory) -> some View {
        if store.scanning.contains(c) {
            ProgressView().controlSize(.mini)
        } else if let r = store.results[c] {
            if !r.issues.isEmpty && r.items.isEmpty {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.system(size: 11))
            } else {
                Text(DiskUsage.format(r.totalSize)).font(.system(size: 11.5)).monospacedDigit().foregroundStyle(Theme.tertiary)
            }
        }
    }
}

private struct SectionLabel: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.tertiary)
            .padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 4)
    }
}

private struct SidebarItem<Trailing: View>: View {
    let route: Route
    let title: String
    let symbol: String
    let tint: Color
    @ViewBuilder var trailing: Trailing
    @Environment(Store.self) private var store
    @State private var hover = false

    var body: some View {
        let selected = (store.route ?? .overview) == route
        Button {
            store.route = route
        } label: {
            HStack(spacing: 10) {
                IconTile(symbol: symbol, tint: tint, size: 24)
                Text(title).font(.system(size: 13.5, weight: selected ? .semibold : .medium))
                    .foregroundStyle(.white.opacity(selected ? 1 : 0.85))
                    .lineLimit(1)
                Spacer(minLength: 4)
                trailing
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.white.opacity(selected ? 0.13 : hover ? 0.06 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { hover = $0 }
    }
}

// MARK: - Overview

struct OverviewView: View {
    @Environment(Store.self) private var store
    @State private var confirming = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button {
                    Task { await store.scanAll() }
                } label: {
                    Label("다시 스캔", systemImage: "arrow.clockwise")
                }
                .buttonStyle(GlassButtonStyle())
                .disabled(store.isScanning || store.cleaning)
            }
            .padding(.top, 16)
            .padding(.horizontal, 28)

            GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 22) {
                    HStack(alignment: .center, spacing: 44) {
                        HeroRing().frame(width: 270, height: 270)
                        VStack(alignment: .leading, spacing: 14) {
                            Text("스마트 스캔").font(.system(size: 34, weight: .bold))
                            Text("다시 만들어지는 캐시·로그·빌드 산출물을 찾아 한 번에 정리합니다.")
                                .font(.system(size: 14)).foregroundStyle(Theme.secondary)
                            VStack(spacing: 2) {
                                ForEach(JunkCategory.allCases) { OverviewRow(category: $0) }
                            }
                            .padding(.top, 4)
                        }
                        .frame(maxWidth: 460)
                    }
                    .frame(maxWidth: .infinity)

                    VStack(spacing: 10) {
                        FullDiskAccessBanner()
                        ReportBanner()
                    }
                    .frame(maxWidth: 780)
                }
                .padding(.horizontal, 32)
                .frame(minHeight: proxy.size.height)
            }
            }

            ActionFooter(count: store.overviewSelectedCount, size: store.overviewSelectedSize, title: "정리",
                         disabled: store.isScanning, busy: store.isScanning,
                         hint: store.isScanning ? "스캔 중… (\(store.scanning.count)개 카테고리)" : "휴지통은 휴지통 페이지에서 따로 비웁니다") {
                confirming = true
            }
        }
        .confirmationDialog("선택한 항목 \(DiskUsage.format(store.overviewSelectedSize))를 정리할까요?",
                            isPresented: $confirming, titleVisibility: .visible) {
            Button(store.moveToTrash ? "휴지통으로 이동" : "삭제", role: .destructive) {
                Task { await store.clean(store.overviewCategories) }
            }
        } message: {
            Text(store.moveToTrash ? "항목을 휴지통으로 옮깁니다." : "캐시·로그·빌드 산출물은 영구 삭제되며 앱과 빌드 도구가 필요할 때 다시 만듭니다.")
        }
    }
}

/// Disk usage ring with the reclaimable size in the middle.
struct HeroRing: View {
    @Environment(Store.self) private var store
    @State private var disk = HeroRing.readDisk()

    var body: some View {
        let used = disk.total > 0 ? Double(disk.total - disk.free) / Double(disk.total) : 0
        ZStack {
            Circle()
                .fill(RadialGradient(colors: [Theme.accent2.opacity(0.5), .clear], center: .center, startRadius: 10, endRadius: 160))
                .blur(radius: 24)
            Circle().stroke(Color.white.opacity(0.08), lineWidth: 14)
            Circle()
                .trim(from: 0, to: used)
                .stroke(AngularGradient(colors: [Theme.accent, Theme.accent2, Theme.accent], center: .center),
                        style: StrokeStyle(lineWidth: 14, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .shadow(color: Theme.accent.opacity(0.5), radius: 10)
            VStack(spacing: 6) {
                Image(systemName: "sparkles").font(.system(size: 28, weight: .semibold)).foregroundStyle(Theme.accent)
                Text(DiskUsage.format(store.overviewSelectedSize))
                    .font(.system(size: 34, weight: .bold, design: .rounded)).monospacedDigit()
                    .contentTransition(.numericText())
                Text("정리 가능").font(.system(size: 13)).foregroundStyle(Theme.secondary)
                Text("디스크 \(Int(used * 100))% 사용 · \(DiskUsage.format(disk.free)) 남음")
                    .font(.system(size: 11.5)).foregroundStyle(Theme.tertiary).padding(.top, 4)
            }
            .padding(30)
        }
        .animation(.easeOut, value: store.overviewSelectedSize)
        .onReceive(NotificationCenter.default.publisher(for: .sweepCleaned)) { _ in disk = HeroRing.readDisk() }
    }

    static func readDisk() -> (free: Int64, total: Int64) {
        let v = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey])
        return (v?.volumeAvailableCapacityForImportantUsage ?? 0, Int64(v?.volumeTotalCapacity ?? 0))
    }
}

private struct OverviewRow: View {
    let category: JunkCategory
    @Environment(Store.self) private var store
    @State private var hover = false

    var body: some View {
        let r = store.results[category]
        Button {
            store.route = .category(category)
        } label: {
            HStack(spacing: 12) {
                IconTile(symbol: category.symbol, tint: category.tint, size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(category.title).font(.system(size: 13.5, weight: .medium))
                    Text(subtitle(r)).font(.system(size: 11.5))
                        .foregroundStyle(r?.issues.isEmpty == false ? Color.orange.opacity(0.9) : Theme.tertiary)
                        .lineLimit(1)
                }
                Spacer()
                if store.scanning.contains(category) {
                    ProgressView().controlSize(.small)
                } else if r != nil {
                    Text(DiskUsage.format(store.selectedSize(category)))
                        .font(.system(size: 14, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(store.selectedSize(category) > 0 ? .white : Theme.tertiary)
                }
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(hover ? 0.07 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }

    private func subtitle(_ r: ScanResult?) -> String {
        guard let r else { return store.scanning.contains(category) ? "스캔 중…" : "스캔 대기" }
        if !r.issues.isEmpty && r.items.isEmpty { return "권한 필요 — 눌러서 확인" }
        if category == .trash { return "\(r.items.count)개 항목 · 이 페이지에서 따로 비움" }
        return "\(r.items.count)개 항목 · \(store.selectedItems(category).count)개 선택"
    }
}

// MARK: - Category page

struct CategoryView: View {
    let category: JunkCategory
    @Environment(Store.self) private var store
    @State private var confirming = false

    var body: some View {
        let r = store.results[category]
        let items = r?.items ?? []
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                PageHeader(symbol: category.symbol, tint: category.tint, title: category.title, subtitle: category.summary) {
                    Button {
                        Task { await store.scan(category) }
                    } label: { Label("다시 스캔", systemImage: "arrow.clockwise") }
                        .buttonStyle(GlassButtonStyle())
                        .disabled(store.scanning.contains(category))
                }
                if category == .projects {
                    Text("최근 \(store.staleDays)일간 변경 없는 프로젝트만 추천 · 스캔 위치 \(store.projectRoots.joined(separator: ", "))")
                        .font(.system(size: 11.5)).foregroundStyle(Theme.tertiary)
                }
                ForEach(r?.issues ?? [], id: \.self) { issue in
                    if issue.contains("전체 디스크 접근") {
                        Banner(kind: .warning, text: issue, buttonTitle: "설정 열기") {
                            NSWorkspace.shared.open(Permissions.fullDiskAccessSettings)
                        }
                    } else {
                        Banner(kind: .warning, text: issue)
                    }
                }
                ReportBanner()
            }
            .padding(.horizontal, 28)
            .padding(.top, 44)
            .padding(.bottom, 14)

            Group {
                if store.scanning.contains(category) && items.isEmpty {
                    EmptyState(symbol: category.symbol, title: "스캔 중…", loading: true)
                } else if items.isEmpty {
                    EmptyState(symbol: "checkmark.seal", title: "정리할 항목이 없습니다")
                } else {
                    ItemList(items: items, selection: store.selectionBinding(category))
                }
            }
            .padding(.horizontal, 28)

            ActionFooter(count: store.selectedItems(category).count, size: store.selectedSize(category),
                         title: category == .trash ? "비우기" : "정리",
                         gradient: category == .trash ? Theme.dangerGradient : Theme.actionGradient,
                         hint: hint) { confirming = true }
        }
        .confirmationDialog(confirmTitle, isPresented: $confirming, titleVisibility: .visible) {
            Button(category == .trash ? "영구 삭제" : (store.moveToTrash ? "휴지통으로 이동" : "삭제"), role: .destructive) {
                Task { await store.clean([category]) }
            }
        } message: {
            Text(category == .trash ? "휴지통 항목은 복구할 수 없습니다." : category == .simulators ? "xcrun simctl delete 로 삭제합니다." : "앱과 빌드 도구가 필요할 때 다시 만듭니다.")
        }
    }

    private var hint: String {
        switch category {
        case .trash: "영구 삭제되어 복구할 수 없습니다"
        case .simulators: "xcrun simctl delete 로 삭제"
        default: store.moveToTrash ? "휴지통으로 이동" : "영구 삭제 · 필요 시 재생성"
        }
    }

    private var confirmTitle: String {
        "\(store.selectedItems(category).count)개 항목 (\(DiskUsage.format(store.selectedSize(category))))을 정리할까요?"
    }
}
