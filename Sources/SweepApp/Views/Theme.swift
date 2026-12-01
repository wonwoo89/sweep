import SweepCore
import SwiftUI

/// Visual language: full-window gradient, glass panels, colored icon tiles, no dividers.
enum Theme {
    static let bgTop = Color(red: 0.05, green: 0.08, blue: 0.20)
    static let bgMid = Color(red: 0.08, green: 0.15, blue: 0.38)
    static let bgBottom = Color(red: 0.02, green: 0.30, blue: 0.40)

    static let accent = Color(red: 0.38, green: 0.93, blue: 0.84)
    static let accent2 = Color(red: 0.38, green: 0.56, blue: 1.0)

    static let secondary = Color.white.opacity(0.66)
    static let tertiary = Color.white.opacity(0.42)
    static let panel = Color.white.opacity(0.06)
    static let panelStroke = Color.white.opacity(0.09)

    static let actionGradient = LinearGradient(colors: [Color(red: 0.30, green: 0.86, blue: 0.80), Color(red: 0.26, green: 0.48, blue: 1.0)],
                                               startPoint: .topLeading, endPoint: .bottomTrailing)
    static let dangerGradient = LinearGradient(colors: [Color(red: 1.0, green: 0.50, blue: 0.45), Color(red: 0.86, green: 0.22, blue: 0.42)],
                                               startPoint: .topLeading, endPoint: .bottomTrailing)

    static var background: some View {
        ZStack {
            LinearGradient(colors: [bgTop, bgMid, bgBottom], startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [accent2.opacity(0.32), .clear], center: UnitPoint(x: 0.35, y: 0.3), startRadius: 10, endRadius: 560)
            RadialGradient(colors: [accent.opacity(0.16), .clear], center: UnitPoint(x: 0.9, y: 0.95), startRadius: 10, endRadius: 460)
        }
        .ignoresSafeArea()
    }
}

extension JunkCategory {
    /// Sidebar label (fits one line).
    var shortTitle: String {
        switch self {
        case .simulators: "시뮬레이터"
        case .projects: "빌드 산출물"
        case .mailDownloads: "메일 첨부"
        default: title
        }
    }

    var tint: Color {
        switch self {
        case .userCaches: .orange
        case .userLogs: .teal
        case .devCaches: .blue
        case .simulators: .indigo
        case .projects: .green
        case .mailDownloads: .pink
        case .trash: .gray
        }
    }
}

struct IconTile: View {
    let symbol: String
    let tint: Color
    var size: CGFloat = 30

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.48, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(LinearGradient(colors: [tint, tint.opacity(0.62)], startPoint: .top, endPoint: .bottom),
                        in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
            .shadow(color: tint.opacity(0.35), radius: size * 0.2, y: 2)
    }
}

extension View {
    func glass(_ radius: CGFloat = 16) -> some View {
        background(Theme.panel, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Theme.panelStroke))
    }
}

struct GlassButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .medium))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Capsule().fill(Color.white.opacity(configuration.isPressed ? 0.2 : 0.1)))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.12)))
            .contentShape(Capsule())
    }
}

struct CheckCircle: View {
    let isOn: Bool

    var body: some View {
        ZStack {
            if isOn {
                Circle().fill(Theme.accent)
                Image(systemName: "checkmark").font(.system(size: 9, weight: .heavy)).foregroundStyle(Color.black.opacity(0.75))
            } else {
                Circle().strokeBorder(Color.white.opacity(0.35), lineWidth: 1.5)
            }
        }
        .frame(width: 18, height: 18)
    }
}

/// Large circular primary action. While busy, the outer ring shows progress
/// (determinate when `progress` is set, a spinning arc otherwise).
struct RoundActionButton: View {
    let title: String
    var busy = false
    var progress: Double? = nil
    var busyLabel = "스캔 중"
    var disabled = false
    var gradient = Theme.actionGradient
    let action: () -> Void
    @State private var hover = false

    private let ringWidth: CGFloat = 6
    private var ringGradient: AngularGradient {
        AngularGradient(colors: [Theme.accent, Theme.accent2, Theme.accent], center: .center)
    }

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().fill(gradient).opacity(disabled && !busy ? 0.35 : 1)
                Circle().strokeBorder(Color.white.opacity(0.35), lineWidth: 1)
                if busy {
                    VStack(spacing: 1) {
                        if let progress {
                            Text("\(Int((progress * 100).rounded()))%")
                                .font(.system(size: 18, weight: .bold, design: .rounded)).monospacedDigit()
                                .contentTransition(.numericText())
                            Text("정리 중").font(.system(size: 10.5, weight: .medium)).opacity(0.85)
                        } else {
                            Text(busyLabel).font(.system(size: 13, weight: .semibold))
                        }
                    }
                    .foregroundStyle(.white)
                } else {
                    Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white.opacity(disabled ? 0.6 : 1))
                }
            }
            .frame(width: 80, height: 80)
            .background(ring.padding(-(ringWidth + 1)))
            .shadow(color: Theme.accent.opacity(disabled && !busy ? 0 : hover || busy ? 0.55 : 0.35), radius: hover || busy ? 22 : 14)
            .scaleEffect(hover && !disabled && !busy ? 1.04 : 1)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(disabled && !busy)
        .allowsHitTesting(!busy)
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.15), value: hover)
        .animation(.easeOut(duration: 0.3), value: progress)
    }

    @ViewBuilder
    private var ring: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(busy ? 0.14 : 0.08), lineWidth: ringWidth)
            if busy {
                if let progress {
                    Circle()
                        .trim(from: 0, to: max(0.015, min(1, progress)))
                        .stroke(ringGradient, style: StrokeStyle(lineWidth: ringWidth, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .shadow(color: Theme.accent.opacity(0.7), radius: 6)
                } else {
                    TimelineView(.animation) { context in
                        let t = context.date.timeIntervalSinceReferenceDate
                        Circle()
                            .trim(from: 0, to: 0.28)
                            .stroke(ringGradient, style: StrokeStyle(lineWidth: ringWidth, lineCap: .round))
                            .rotationEffect(.degrees(t.truncatingRemainder(dividingBy: 1.1) / 1.1 * 360 - 90))
                            .shadow(color: Theme.accent.opacity(0.7), radius: 6)
                    }
                }
            }
        }
    }
}

/// Bottom area: selection summary on the left, round action button centered.
struct ActionFooter: View {
    let count: Int
    let size: Int64
    let title: String
    var gradient = Theme.actionGradient
    var disabled = false
    var busy = false
    var hint: String? = nil
    var busyLabel = "스캔 중"
    let action: () -> Void
    @Environment(Store.self) private var store

    var body: some View {
        ZStack {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(count)개 선택").font(.system(size: 12)).foregroundStyle(Theme.secondary)
                    Text(DiskUsage.format(size)).font(.system(size: 20, weight: .bold, design: .rounded)).monospacedDigit()
                        .contentTransition(.numericText())
                }
                Spacer()
                Group {
                    if let p = store.cleanProgress {
                        Text(p)
                    } else if let hint {
                        Text(hint)
                    }
                }
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.tertiary)
                .lineLimit(2)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 240, alignment: .trailing)
            }
            RoundActionButton(title: title, busy: busy || store.cleaning,
                              progress: store.cleaning ? store.cleanFraction : nil,
                              busyLabel: busyLabel,
                              disabled: disabled || count == 0, gradient: gradient, action: action)
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 14)
    }
}

struct PageHeader<Trailing: View>: View {
    let symbol: String
    let tint: Color
    let title: String
    let subtitle: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            IconTile(symbol: symbol, tint: tint, size: 46)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 28, weight: .bold))
                Text(subtitle).font(.system(size: 13.5)).foregroundStyle(Theme.secondary).lineLimit(2)
            }
            Spacer(minLength: 12)
            trailing
        }
    }
}

extension PageHeader where Trailing == EmptyView {
    init(symbol: String, tint: Color, title: String, subtitle: String) {
        self.init(symbol: symbol, tint: tint, title: title, subtitle: subtitle) { EmptyView() }
    }
}
