import SweepCore
import SwiftUI

/// Sheet listing the new version's notes with an install button.
struct UpdateSheet: View {
    @Environment(Updater.self) private var updater
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                IconTile(symbol: "arrow.down.circle", tint: Theme.accent2, size: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 18, weight: .bold))
                    Text("현재 버전 \(updater.currentText)").font(.system(size: 12.5)).foregroundStyle(Theme.secondary)
                }
                Spacer()
            }

            if let latest = updater.latest {
                ScrollView {
                    Text(Self.render(latest.notes))
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                }
                .frame(minHeight: 180, maxHeight: 320)
                .glass(12)
            }

            status

            HStack {
                if updater.latest != nil {
                    Button("릴리스 페이지") { updater.openReleasePage() }.buttonStyle(GlassButtonStyle())
                }
                Spacer()
                Button(updater.isAvailable ? "나중에" : "닫기") { dismiss() }
                    .buttonStyle(GlassButtonStyle())
                    .keyboardShortcut(.cancelAction)
                    .disabled(updater.phase == .installing)
                if updater.isAvailable {
                    Button {
                        Task { await updater.install() }
                    } label: {
                        Text("설치 후 다시 시작").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.black.opacity(0.8))
                            .padding(.horizontal, 14).padding(.vertical, 6)
                            .background(Capsule().fill(Theme.actionGradient))
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.defaultAction)
                    .disabled(updater.isBusy || store.cleaning)
                }
            }
        }
        .padding(22)
        .frame(width: 500)
        .foregroundStyle(.white)
        .background(Theme.background)
        .preferredColorScheme(.dark)
    }

    private var title: String {
        if let latest = updater.latest, updater.isAvailable { return "Sweep \(latest.version) 업데이트" }
        return "업데이트 확인"
    }

    @ViewBuilder
    private var status: some View {
        switch updater.phase {
        case .checking:
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("확인하는 중…") }.font(.system(size: 12.5))
        case .downloading:
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("내려받고 서명을 확인하는 중…") }.font(.system(size: 12.5))
        case .installing:
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("설치하는 중… 곧 다시 시작합니다.") }.font(.system(size: 12.5))
        case .upToDate:
            Label("최신 버전을 사용 중입니다.", systemImage: "checkmark.seal").font(.system(size: 12.5)).foregroundStyle(Theme.accent)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle").font(.system(size: 12.5)).foregroundStyle(.orange)
        case .available:
            if store.cleaning {
                Text("정리·제거가 끝난 뒤 설치할 수 있습니다.").font(.system(size: 12)).foregroundStyle(Theme.tertiary)
            } else {
                Text(updater.isAdHocSigned
                     ? "서명을 확인한 뒤 앱을 교체하고 다시 시작합니다. 이 버전은 로컬 서명이라 설치 후 전체 디스크 접근 권한을 다시 켜야 할 수 있습니다."
                     : "서명을 확인한 뒤 앱을 교체하고 다시 시작합니다.")
                    .font(.system(size: 12)).foregroundStyle(Theme.tertiary)
            }
        case .idle:
            if !updater.isConfigured {
                Text("이 빌드는 업데이트 서명 키 없이 만들어져 자동 업데이트를 쓸 수 없습니다.")
                    .font(.system(size: 12)).foregroundStyle(Theme.tertiary)
            }
        }
    }

    /// Release notes are Markdown; keep line breaks and render inline styles only.
    static func render(_ markdown: String) -> AttributedString {
        let cleaned = markdown
            .split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.hasPrefix("```") }
            .map { line -> String in
                guard line.hasPrefix("#") else { return String(line) }
                return "**" + line.drop(while: { $0 == "#" }).drop(while: { $0 == " " }) + "**"
            }
            .joined(separator: "\n")
        return (try? AttributedString(markdown: cleaned,
                                      options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(cleaned)
    }
}

/// Small card at the bottom of the sidebar when a newer version is out.
struct UpdateSidebarCard: View {
    @Environment(Updater.self) private var updater

    var body: some View {
        if updater.isAvailable, let latest = updater.latest {
            Button {
                updater.showSheet = true
            } label: {
                HStack(spacing: 10) {
                    IconTile(symbol: "arrow.down.circle", tint: Theme.accent2, size: 26)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("새 버전 \(latest.version.description)").font(.system(size: 12.5, weight: .semibold))
                        Text("눌러서 업데이트").font(.system(size: 11)).foregroundStyle(Theme.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(10)
                .glass(12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.bottom, 10)
        }
    }
}

/// "업데이트" section of the settings window.
struct UpdateSettingsSection: View {
    @Environment(Updater.self) private var updater

    var body: some View {
        @Bindable var updater = updater
        Section("업데이트") {
            HStack {
                Text("현재 버전")
                Spacer()
                Text(updater.currentText).foregroundStyle(.secondary).monospacedDigit()
            }
            if updater.isConfigured {
                Toggle("새 버전 자동 확인", isOn: $updater.autoCheck)
                HStack {
                    Text(statusText).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(updater.isAvailable ? "업데이트…" : "지금 확인") { updater.checkFromUser() }
                        .disabled(updater.isBusy)
                }
            } else {
                Text("이 빌드는 업데이트 서명 키 없이 만들어져 자동 업데이트를 쓸 수 없습니다.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var statusText: String {
        switch updater.phase {
        case .checking: return "확인하는 중…"
        case .downloading, .installing: return "설치하는 중…"
        case .failed(let m): return m
        default:
            if updater.isAvailable, let v = updater.latest?.version { return "새 버전 \(v)이 있습니다." }
            if let d = updater.lastChecked { return "마지막 확인: \(d.formatted(date: .omitted, time: .shortened))" }
            return "앱을 열 때와 6시간마다 확인합니다."
        }
    }
}
