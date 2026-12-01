import AppKit
import SweepCore
import SwiftUI

/// Compact status panel shown from the menu bar.
struct MenuBarPanel: View {
    @Environment(Store.self) private var store
    @Environment(SystemMonitor.self) private var monitor
    @Environment(Updater.self) private var updater
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                diskCard
                memoryCard
                if let b = monitor.battery { batteryCard(b) }
                cpuCard
                networkCard
                devicesCard
            }
            Text("추천 작업").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.secondary)
                .padding(.top, 2)
            VStack(spacing: 8) {
                ForEach(recommendations) { RecommendationCard(rec: $0) }
            }
            footer
        }
        .padding(14)
        .frame(width: 360)
        .foregroundStyle(.white)
        .background(Theme.background)
        .preferredColorScheme(.dark)
        .tint(Theme.accent)
        .onAppear { monitor.start() }
        .onDisappear { monitor.stop() }
    }

    // MARK: Header

    private var header: some View {
        let issues = monitor.issues
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 0) {
                    Text("Mac 상태: ")
                    Text(issues.isEmpty ? "좋음" : "주의").foregroundStyle(issues.isEmpty ? Theme.accent : .orange)
                }
                .font(.system(size: 18, weight: .bold))
                Text(monitor.modelDetail.isEmpty ? monitor.modelName : "\(monitor.modelName) · \(monitor.modelDetail)")
                    .font(.system(size: 11.5)).foregroundStyle(Theme.secondary).lineLimit(1)
                if let first = issues.first {
                    Text(first).font(.system(size: 11.5)).foregroundStyle(.orange)
                }
            }
            Spacer()
            Image(nsImage: NSImage(named: NSImage.computerName) ?? NSImage())
                .resizable().aspectRatio(contentMode: .fit).frame(width: 54, height: 54)
                .shadow(color: Theme.accent2.opacity(0.5), radius: 10)
        }
        .padding(.horizontal, 4)
    }

    // MARK: Cards

    private var diskCard: some View {
        let used = 1 - monitor.diskFreeRatio
        return StatCard(symbol: "internaldrive", title: monitor.volumeName,
                        detail: "여유 \(DiskUsage.format(monitor.diskFree))", meter: used,
                        meterTint: used > 0.9 ? .red : used > 0.8 ? .orange : Theme.accent,
                        actionTitle: "정리") { openMain(.overview) }
    }

    private var memoryCard: some View {
        StatCard(symbol: "memorychip", title: "메모리",
                 trailing: monitor.memTotal > 0 ? "\(Int(Double(monitor.memUsed) / Double(monitor.memTotal) * 100))%" : nil,
                 detail: "압력 \(monitor.memPressure)% · \(DiskUsage.format(monitor.memUsed)) 사용",
                 meter: Double(monitor.memPressure) / 100,
                 meterTint: monitor.memPressure >= 80 ? .red : monitor.memPressure >= 50 ? .orange : Theme.accent)
    }

    private func batteryCard(_ b: BatteryInfo) -> some View {
        StatCard(symbol: b.symbol, title: "배터리", trailing: "\(b.percent)%", detail: b.state,
                 meter: Double(b.percent) / 100, meterTint: b.percent <= 20 ? .red : Theme.accent,
                 footnote: monitor.batteryHealth.map(\.summary))
    }

    private var cpuCard: some View {
        let load = monitor.cpuLoad
        return StatCard(symbol: "cpu", title: "CPU", trailing: load.map { "\(Int($0 * 100))%" } ?? "—",
                        detail: "부하", meter: load ?? 0,
                        meterTint: (load ?? 0) > 0.8 ? .orange : Theme.accent)
    }

    private var networkCard: some View {
        CardShell {
            VStack(alignment: .leading, spacing: 6) {
                CardTitle(symbol: monitor.network?.name.lowercased().contains("wi-fi") == true ? "wifi" : "network",
                          title: monitor.network?.name ?? "네트워크")
                if let n = monitor.network {
                    Label(formatRate(n.up), systemImage: "arrow.up").font(.system(size: 11.5)).foregroundStyle(Theme.secondary)
                    Label(formatRate(n.down), systemImage: "arrow.down").font(.system(size: 11.5)).foregroundStyle(Theme.secondary)
                } else {
                    Text("연결 없음").font(.system(size: 11.5)).foregroundStyle(Theme.tertiary)
                }
            }
        }
    }

    private var devicesCard: some View {
        CardShell {
            VStack(alignment: .leading, spacing: 6) {
                CardTitle(symbol: "dot.radiowaves.left.and.right", title: "연결된 장치")
                if monitor.devices.isEmpty {
                    Text("없음").font(.system(size: 11.5)).foregroundStyle(Theme.tertiary)
                } else {
                    ForEach(monitor.devices.prefix(3)) { d in
                        HStack(spacing: 5) {
                            Image(systemName: d.symbol).frame(width: 14)
                            Text(d.name).lineLimit(1)
                            if let b = d.battery { Text(b).foregroundStyle(Theme.tertiary) }
                        }
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.secondary)
                    }
                    if monitor.devices.count > 3 {
                        Text("외 \(monitor.devices.count - 3)개").font(.system(size: 11)).foregroundStyle(Theme.tertiary)
                    }
                }
            }
        }
    }

    // MARK: Recommendations

    private var recommendations: [Recommendation] {
        var head: [Recommendation] = []
        if updater.isAvailable, let v = updater.latest?.version {
            head.append(Recommendation(id: "update", symbol: "arrow.down.circle", tint: Theme.accent2,
                                       title: "새 버전 \(v)", detail: "업데이트를 설치할 수 있습니다.",
                                       actionTitle: "업데이트") {
                openMain(nil)
                updater.showSheet = true
            })
        }
        return Array((head + junkRecommendations).prefix(2))
    }

    private var junkRecommendations: [Recommendation] {
        if store.results.isEmpty {
            if store.isScanning {
                return [Recommendation(id: "scanning", symbol: "sparkles", tint: Theme.accent2, title: "스캔 중…",
                                       detail: "정리할 수 있는 공간을 찾고 있습니다.", busy: true)]
            }
            return [Recommendation(id: "scan", symbol: "sparkles", tint: Theme.accent2, title: "정리할 공간을 찾아볼까요?",
                                   detail: "캐시·로그·빌드 산출물을 스캔합니다.", actionTitle: "스캔") {
                Task { await store.scanAll() }
            }]
        }
        var recs: [Recommendation] = []
        if store.isScanning {
            recs.append(Recommendation(id: "scanning", symbol: "sparkles", tint: Theme.accent2, title: "다시 스캔하는 중…",
                                       detail: "\(store.scanning.count)개 카테고리 남음", busy: true))
        } else if store.overviewSelectedSize > 500_000_000 {
            recs.append(Recommendation(id: "clean", symbol: "sparkles", tint: Theme.accent2,
                                       title: "\(DiskUsage.format(store.overviewSelectedSize)) 정리 가능",
                                       detail: "\(store.overviewSelectedCount)개 항목 · 캐시·로그·빌드 산출물",
                                       actionTitle: "정리 화면 열기") { openMain(.overview) })
        }
        if let t = store.results[.trash], t.totalSize > 500_000_000 {
            recs.append(Recommendation(id: "trash", symbol: "trash", tint: .gray, title: "휴지통 \(DiskUsage.format(t.totalSize))",
                                       detail: "비우면 바로 공간이 확보됩니다.", actionTitle: "휴지통 보기") { openMain(.category(.trash)) })
        }
        if monitor.diskFreeRatio < 0.15 {
            recs.append(Recommendation(id: "large", symbol: "doc.badge.ellipsis", tint: .purple, title: "디스크 여유 공간이 부족합니다",
                                       detail: "큰 파일을 찾아 정리해 보세요.", actionTitle: "대용량 파일") { openMain(.large) })
        }
        if recs.isEmpty {
            recs.append(Recommendation(id: "ok", symbol: "checkmark.seal", tint: Theme.accent, title: "정리할 항목이 거의 없습니다",
                                       detail: "깨끗한 상태입니다.", actionTitle: "다시 스캔") { Task { await store.scanAll() } })
        }
        return Array(recs.prefix(2))
    }

    // MARK: Footer

    private var footer: some View {
        HStack {
            SettingsLink {
                Image(systemName: "gearshape").font(.system(size: 13))
            }
            .buttonStyle(GlassButtonStyle())
            .help("설정")
            Spacer()
            Button("Sweep 열기") { openMain(nil) }
                .buttonStyle(GlassButtonStyle())
            Spacer()
            Button {
                NSApp.terminate(nil)
            } label: {
                Image(systemName: "power").font(.system(size: 13))
            }
            .buttonStyle(GlassButtonStyle())
            .help("종료")
        }
        .padding(.top, 2)
    }

    private func openMain(_ route: Route?) {
        if let route { store.route = route }
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}

// MARK: - Building blocks

struct Recommendation: Identifiable {
    let id: String
    let symbol: String
    let tint: Color
    let title: String
    let detail: String
    var busy = false
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
}

private struct RecommendationCard: View {
    let rec: Recommendation

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            IconTile(symbol: rec.symbol, tint: rec.tint, size: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(rec.title).font(.system(size: 13, weight: .semibold))
                Text(rec.detail).font(.system(size: 11.5)).foregroundStyle(Theme.secondary).lineLimit(2)
            }
            Spacer(minLength: 6)
            if rec.busy {
                ProgressView().controlSize(.small)
            } else if let t = rec.actionTitle, let a = rec.action {
                Button(t, action: a).buttonStyle(GlassButtonStyle())
            }
        }
        .padding(12)
        .glass(14)
    }
}

private struct CardShell<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .frame(maxWidth: .infinity, minHeight: 74, alignment: .topLeading)
            .padding(12)
            .glass(14)
    }
}

private struct CardTitle: View {
    let symbol: String
    let title: String
    var trailing: String? = nil

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.accent).frame(width: 18)
            Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            Spacer(minLength: 4)
            if let trailing {
                Text(trailing).font(.system(size: 13, weight: .semibold)).monospacedDigit()
            }
        }
    }
}

/// Title + detail + thin meter, optional action link.
private struct StatCard: View {
    let symbol: String
    let title: String
    var trailing: String? = nil
    let detail: String
    var meter: Double? = nil
    var meterTint: Color = Theme.accent
    var footnote: String? = nil
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        CardShell {
            VStack(alignment: .leading, spacing: 7) {
                CardTitle(symbol: symbol, title: title, trailing: trailing)
                Text(detail).font(.system(size: 11.5)).foregroundStyle(Theme.secondary).lineLimit(1)
                if let meter {
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.1))
                            Capsule().fill(meterTint).frame(width: max(3, g.size.width * min(1, max(0, meter))))
                        }
                    }
                    .frame(height: 4)
                }
                if let footnote, !footnote.isEmpty {
                    Text(footnote).font(.system(size: 11)).foregroundStyle(Theme.tertiary).lineLimit(1)
                }
                if let actionTitle, let action {
                    HStack {
                        Spacer()
                        Button(actionTitle, action: action)
                            .buttonStyle(.plain)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.accent)
                    }
                }
            }
        }
    }
}
