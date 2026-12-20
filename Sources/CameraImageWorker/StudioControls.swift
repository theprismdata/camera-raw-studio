import SwiftUI

enum StudioTheme {
    static let canvas = Color(white: 0.055)
    static let panel = Color(white: 0.115)
    static let separator = Color(white: 0.22)
    static let selection = Color(white: 0.24)
}

struct StudioDivider: View {
    var vertical = false

    var body: some View {
        StudioTheme.separator
            .frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
    }
}

/// 가는 트랙과 고리 모양 손잡이의 슬라이더. 더블클릭하면 기본값으로 돌아갑니다.
struct AdjustmentSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var defaultValue = 0.0
    var step: Double?
    var display: (Double) -> String = AdjustmentSlider.signedPercent
    var trackColors: [Color]?

    nonisolated static func signedPercent(_ value: Double) -> String {
        signedInteger(value * 100)
    }

    nonisolated static func signedInteger(_ value: Double) -> String {
        let rounded = Int(value.rounded())
        return rounded > 0 ? "+\(rounded)" : "\(rounded)"
    }

    nonisolated static func decimal(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(2)))
    }

    private let thumbSize: CGFloat = 13

    var body: some View {
        VStack(spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(display(value))
                    .monospacedDigit()
                    .foregroundStyle(isModified ? .primary : .secondary)
            }
            .font(.callout)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { value = defaultValue }

            GeometryReader { geometry in
                let travel = max(1, geometry.size.width - thumbSize)
                let position = fraction(of: value) * travel
                let origin = fraction(of: defaultValue) * travel
                ZStack(alignment: .leading) {
                    if let trackColors {
                        Capsule()
                            .fill(LinearGradient(colors: trackColors, startPoint: .leading, endPoint: .trailing))
                            .frame(height: 4)
                    } else {
                        Capsule()
                            .fill(Color(white: 0.36))
                            .frame(height: 3)
                        Capsule()
                            .fill(Color(white: 0.75))
                            .frame(width: abs(position - origin), height: 3)
                            .offset(x: min(position, origin) + thumbSize / 2)
                    }
                    Circle()
                        .fill(StudioTheme.panel)
                        .overlay { Circle().strokeBorder(.white, lineWidth: 2) }
                        .frame(width: thumbSize, height: thumbSize)
                        .offset(x: position)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { drag in
                            setValue(fraction: (drag.location.x - thumbSize / 2) / travel)
                        }
                )
                .simultaneousGesture(
                    TapGesture(count: 2).onEnded { value = defaultValue }
                )
            }
            .frame(height: 18)
        }
        .help(localized("더블클릭하면 기본값으로 돌아갑니다"))
        .accessibilityRepresentation {
            Slider(value: $value, in: range) { Text(title) }
        }
    }

    private var isModified: Bool { abs(value - defaultValue) > 0.0001 }

    private func fraction(of value: Double) -> CGFloat {
        let span = range.upperBound - range.lowerBound
        return CGFloat(min(1, max(0, (value - range.lowerBound) / span)))
    }

    private func setValue(fraction: CGFloat) {
        let clamped = Double(min(1, max(0, fraction)))
        var proposed = range.lowerBound + clamped * (range.upperBound - range.lowerBound)
        if let step { proposed = (proposed / step).rounded() * step }
        value = min(range.upperBound, max(range.lowerBound, proposed))
    }
}

struct PanelSection<Content: View>: View {
    let title: String
    var isActive = false
    @State private var isExpanded: Bool
    private let content: Content

    init(
        _ title: String,
        isActive: Bool = false,
        initiallyExpanded: Bool = false,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.isActive = isActive
        _isExpanded = State(initialValue: initiallyExpanded)
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeOut(duration: 0.15)) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "chevron.right")
                        .font(.caption.bold())
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    Text(title).fontWeight(.semibold)
                    Spacer()
                    if isActive {
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 6, height: 6)
                            .accessibilityLabel(localized("사용 중"))
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 15)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(alignment: .leading, spacing: 13) { content }
                    .padding(.horizontal, 18)
                    .padding(.bottom, 18)
            }
            StudioDivider()
        }
    }
}

/// 섹션 안에서 한 번 더 접고 펼치는 묶음
struct PanelSubsection<Content: View>: View {
    let title: String
    let symbol: String
    let isActive: Bool
    @State private var isExpanded = false
    private let content: Content

    init(_ title: String, symbol: String, isActive: Bool, @ViewBuilder content: () -> Content) {
        self.title = title
        self.symbol = symbol
        self.isActive = isActive
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeOut(duration: 0.15)) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: symbol).frame(width: 18)
                    Text(title)
                    Spacer()
                    if isActive {
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 6, height: 6)
                            .accessibilityLabel(localized("사용 중"))
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption.bold())
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .font(.callout)
                .padding(.horizontal, 10)
                .padding(.vertical, 9)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if isExpanded {
                VStack(alignment: .leading, spacing: 13) { content }
                    .padding(.horizontal, 10)
                    .padding(.top, 4)
                    .padding(.bottom, 12)
            }
        }
        .background(StudioTheme.canvas.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
    }
}

struct PanelGroupLabel: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.caption.bold())
            .foregroundStyle(.secondary)
            .padding(.top, 4)
    }
}
