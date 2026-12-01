import SweepCore
import SwiftUI

enum ItemSort: String, CaseIterable {
    case size = "크기순", name = "이름순", date = "오래된 순"
}

/// Card-style checklist of clean items (no table chrome).
struct ItemList: View {
    let items: [CleanItem]
    @Binding var selection: Set<String>
    var showDate = true

    @State private var sort: ItemSort = .size

    private var sorted: [CleanItem] {
        switch sort {
        case .size: items.sorted { $0.size > $1.size }
        case .name: items.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .date: items.sorted { $0.sortDate < $1.sortDate }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("\(items.count)개 항목").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.secondary)
                Spacer()
                Menu {
                    Picker("정렬", selection: $sort) {
                        ForEach(ItemSort.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    .pickerStyle(.inline)
                    Divider()
                    Button("추천 항목만 선택") { selection = Set(items.filter(\.recommended).map(\.id)) }
                    Button("모두 선택") { selection = Set(items.map(\.id)) }
                    Button("선택 해제") { selection = [] }
                } label: {
                    Label(sort.rawValue, systemImage: "line.3.horizontal.decrease").font(.system(size: 12))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)
            .padding(.bottom, 6)

            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(sorted) { item in
                        ItemRow(item: item, isOn: selection.contains(item.id), showDate: showDate) {
                            if selection.contains(item.id) { selection.remove(item.id) } else { selection.insert(item.id) }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
        }
        .glass()
    }
}

struct ItemRow: View {
    let item: CleanItem
    let isOn: Bool
    var showDate = true
    let toggle: () -> Void
    @State private var hover = false

    var body: some View {
        HStack(spacing: 12) {
            CheckCircle(isOn: isOn)
            Image(nsImage: Icons.icon(for: item)).resizable().frame(width: 26, height: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(.system(size: 13.5, weight: .medium)).lineLimit(1)
                HStack(spacing: 6) {
                    if let d = item.detail { Text(d).lineLimit(1).truncationMode(.middle) }
                    if let n = item.note {
                        Text(n).foregroundStyle(item.recommended ? Theme.tertiary : Color.orange.opacity(0.9)).lineLimit(1)
                    }
                }
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.tertiary)
            }
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 2) {
                Text(DiskUsage.format(item.size)).font(.system(size: 13.5, weight: .semibold)).monospacedDigit()
                if showDate {
                    Text(formatDate(item.lastUsed)).font(.system(size: 11)).foregroundStyle(Theme.tertiary)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(hover ? 0.07 : 0)))
        .contentShape(Rectangle())
        .onTapGesture(perform: toggle)
        .onHover { hover = $0 }
        .help(item.url.path)
        .contextMenu {
            Button(isOn ? "선택 해제" : "선택", action: toggle)
            Divider()
            Button("Finder에서 보기") { reveal(item.url) }
            Button("경로 복사") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(item.url.path, forType: .string)
            }
        }
    }
}

struct Banner: View {
    enum Kind { case warning, info, success }
    let kind: Kind
    let text: String
    var buttonTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: icon).foregroundStyle(color).font(.system(size: 14))
            Text(text).font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.85))
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let buttonTitle, let action {
                Button(buttonTitle, action: action).buttonStyle(GlassButtonStyle())
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(color.opacity(0.13), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(color.opacity(0.25)))
    }

    private var icon: String {
        switch kind {
        case .warning: "exclamationmark.triangle.fill"
        case .info: "info.circle.fill"
        case .success: "checkmark.circle.fill"
        }
    }

    private var color: Color {
        switch kind {
        case .warning: .orange
        case .info: Theme.accent2
        case .success: Theme.accent
        }
    }
}

/// Result of the last clean, dismissible.
struct ReportBanner: View {
    @Environment(Store.self) private var store
    @State private var showFailures = false

    var body: some View {
        if let r = store.lastReport {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    Image(systemName: r.failures.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(r.failures.isEmpty ? Theme.accent : .orange)
                    Text(summary(r)).font(.system(size: 12.5))
                    Spacer()
                    if !r.failures.isEmpty {
                        Button(showFailures ? "숨기기" : "실패 항목 보기") { showFailures.toggle() }.buttonStyle(GlassButtonStyle())
                    }
                    Button { store.lastReport = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).foregroundStyle(Theme.tertiary)
                }
                if showFailures {
                    ForEach(r.failures.prefix(50), id: \.item.id) { f in
                        Text("• \(f.item.name) — \(f.reason)").font(.system(size: 11.5)).foregroundStyle(Theme.secondary)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .glass(12)
        }
    }

    private func summary(_ r: CleanReport) -> String {
        var parts: [String] = []
        if r.freed > 0 { parts.append("\(DiskUsage.format(r.freed)) 확보") }
        if r.trashed > 0 { parts.append("\(DiskUsage.format(r.trashed)) 휴지통으로 이동 (휴지통을 비워야 확보)") }
        if !r.failures.isEmpty { parts.append("\(r.failures.count)개 실패") }
        return parts.isEmpty ? "정리할 항목이 없었습니다." : parts.joined(separator: " · ")
    }
}

struct FullDiskAccessBanner: View {
    @Environment(Store.self) private var store

    var body: some View {
        if !store.hasFullDiskAccess {
            Banner(kind: .warning,
                   text: "전체 디스크 접근 권한이 없어 휴지통·메일 첨부·일부 캐시가 보이지 않습니다. 권한을 준 뒤 앱을 다시 실행하세요.",
                   buttonTitle: "설정 열기") { NSWorkspace.shared.open(Permissions.fullDiskAccessSettings) }
        }
    }
}

/// Centered placeholder for empty/loading states.
struct EmptyState: View {
    let symbol: String
    let title: String
    var loading = false

    var body: some View {
        VStack(spacing: 12) {
            if loading {
                ProgressView().controlSize(.large)
            } else {
                Image(systemName: symbol).font(.system(size: 40, weight: .light)).foregroundStyle(Theme.tertiary)
            }
            Text(title).font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
