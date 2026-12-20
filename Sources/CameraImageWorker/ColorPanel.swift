import SwiftUI

/// 편집 패널의 "색상" 항목
struct ColorControls: View {
    @Binding var settings: DevelopSettings
    @Binding var isPickingColor: Bool

    private static let rainbow = stride(from: 0.0, through: 1, by: 1.0 / 12).map {
        Color(hue: $0, saturation: 0.75, brightness: 0.9)
    }

    var body: some View {
        AdjustmentSlider(
            title: localized("색온도"), value: $settings.whiteBalanceTemperatureShift,
            range: -3_000...3_000, step: 50,
            display: { AdjustmentSlider.signedInteger($0) + " K" },
            trackColors: [.blue, Color(white: 0.6), .yellow]
        )
        AdjustmentSlider(
            title: localized("색조"), value: $settings.whiteBalanceTint, range: -100...100,
            display: AdjustmentSlider.signedInteger,
            trackColors: [.green, Color(white: 0.6), Color(red: 0.9, green: 0.2, blue: 0.8)]
        )
        AdjustmentSlider(
            title: localized("생동감"), value: $settings.vibrance, range: -1...1,
            trackColors: [Color(white: 0.4)] + Self.rainbow
        )
        AdjustmentSlider(
            title: localized("채도"), value: $settings.saturation, range: 0...1.8, defaultValue: 1,
            display: { AdjustmentSlider.signedPercent($0 - 1) },
            trackColors: [Color(white: 0.4)] + Self.rainbow
        )
        Button(localized("화이트밸런스 촬영값으로 복원")) {
            settings.whiteBalanceTemperatureShift = 0
            settings.whiteBalanceTint = 0
        }
        .disabled(abs(settings.whiteBalanceTemperatureShift) < 1 && abs(settings.whiteBalanceTint) < 0.01)

        PanelSubsection(localized("색상 혼합"), symbol: "circle.hexagongrid", isActive: !settings.colorMixer.isNeutral) {
            ColorMixerControls(mixer: $settings.colorMixer)
        }
        PanelSubsection(
            localized("포인트 색상"), symbol: "eyedropper",
            isActive: settings.pointColors.contains { !$0.adjustment.isNeutral }
        ) {
            PointColorControls(points: $settings.pointColors, isPicking: $isPickingColor)
        }
        PanelSubsection(localized("색 보정"), symbol: "circle.grid.cross", isActive: !settings.colorGrading.isNeutral) {
            ColorGradingControls(grading: $settings.colorGrading)
        }
    }
}

// MARK: - Mixer

private struct ColorMixerControls: View {
    @Binding var mixer: ColorMixer
    @State private var selection = MixerColor.red

    var body: some View {
        HStack(spacing: 0) {
            ForEach(MixerColor.allCases) { color in
                SwatchButton(
                    color: color.swatch(),
                    title: color.title,
                    isSelected: selection == color,
                    isModified: !mixer[color].isNeutral
                ) { selection = color }
                .frame(maxWidth: .infinity)
            }
        }
        Text(selection.title)
            .font(.caption.bold())
            .foregroundStyle(.secondary)
        HSLSliders(
            adjustment: $mixer[selection],
            hue: selection.hueDegrees / 360,
            hueSpread: 30.0 / 360
        )
        Button(localized("색상 혼합 초기화")) { mixer = ColorMixer() }
            .disabled(mixer.isNeutral)
    }
}

private extension MixerColor {
    func swatch() -> Color { Color(hue: hueDegrees / 360, saturation: 0.8, brightness: 0.9) }
}

private struct HSLSliders: View {
    @Binding var adjustment: HSLAdjustment
    let hue: Double
    let hueSpread: Double

    var body: some View {
        AdjustmentSlider(
            title: localized("색조"), value: $adjustment.hue, range: -1...1,
            trackColors: [-1.0, -0.5, 0, 0.5, 1].map { color(hue + $0 * hueSpread, 0.8, 0.9) }
        )
        AdjustmentSlider(
            title: localized("채도"), value: $adjustment.saturation, range: -1...1,
            trackColors: [color(hue, 0, 0.6), color(hue, 1, 0.95)]
        )
        AdjustmentSlider(
            title: localized("광도"), value: $adjustment.luminance, range: -1...1,
            trackColors: [color(hue, 0.8, 0.15), color(hue, 0.8, 0.8), color(hue, 0.2, 1)]
        )
    }

    private func color(_ hue: Double, _ saturation: Double, _ brightness: Double) -> Color {
        Color(hue: hue - hue.rounded(.down), saturation: saturation, brightness: brightness)
    }
}

private struct SwatchButton: View {
    let color: Color
    let title: String
    let isSelected: Bool
    let isModified: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Circle()
                    .fill(color)
                    .frame(width: 18, height: 18)
                    .padding(3)
                    .overlay { Circle().strokeBorder(isSelected ? .white : .clear, lineWidth: 2) }
                Circle()
                    .fill(isModified ? Color.white : .clear)
                    .frame(width: 4, height: 4)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Point color

private struct PointColorControls: View {
    @Binding var points: [PointColor]
    @Binding var isPicking: Bool
    @State private var selection: PointColor.ID?

    var body: some View {
        HStack(spacing: 4) {
            Button {
                isPicking.toggle()
            } label: {
                Image(systemName: "eyedropper")
                    .frame(width: 26, height: 26)
                    .foregroundStyle(isPicking ? Color.black : Color.white)
                    .background(isPicking ? Color(white: 0.9) : StudioTheme.selection, in: RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .disabled(points.count >= PointColor.maximumCount)
            .help(localized("사진에서 색 고르기"))
            .accessibilityLabel(localized("사진에서 색 고르기"))

            ForEach(Array(points.enumerated()), id: \.element.id) { index, point in
                SwatchButton(
                    color: Color(.sRGB, red: point.red, green: point.green, blue: point.blue),
                    title: localizedFormat("포인트 색상 %d", index + 1),
                    isSelected: selectedIndex == index,
                    isModified: !point.adjustment.isNeutral
                ) { selection = point.id }
            }
            Spacer(minLength: 0)
        }
        .onChange(of: points.map(\.id)) { old, new in
            if let added = new.first(where: { !old.contains($0) }) { selection = added }
        }

        if isPicking {
            caption("사진에서 바꾸고 싶은 색을 클릭하세요")
        } else if points.isEmpty {
            caption("스포이트를 누르고 사진에서 색을 고르면 그 색만 조절할 수 있습니다")
        }

        if let index = selectedIndex {
            let point = points[index]
            HSLSliders(adjustment: binding(point.id).adjustment, hue: hue(of: point), hueSpread: 60.0 / 360)
            AdjustmentSlider(
                title: localized("범위"), value: binding(point.id).range, range: 0...1, defaultValue: 0.5,
                display: { "\(Int(($0 * 100).rounded()))" }
            )
            Button(localized("이 색상 삭제")) { points.removeAll { $0.id == point.id } }
        }
    }

    private var selectedIndex: Int? {
        points.firstIndex { $0.id == selection } ?? points.indices.last
    }

    /// 실행 취소나 삭제로 항목이 사라져도 안전하도록 위치가 아닌 id로 찾습니다.
    private func binding(_ id: PointColor.ID) -> Binding<PointColor> {
        Binding(
            get: { points.first { $0.id == id } ?? PointColor(red: 0, green: 0, blue: 0) },
            set: { value in
                if let index = points.firstIndex(where: { $0.id == id }) { points[index] = value }
            }
        )
    }

    private func hue(of point: PointColor) -> Double {
        Double(NSColor(srgbRed: point.red, green: point.green, blue: point.blue, alpha: 1).hueComponent)
    }

    private func caption(_ key: String) -> some View {
        Text(localized(key))
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Grading

private struct ColorGradingControls: View {
    private enum Zone: CaseIterable, Identifiable {
        case shadows, midtones, highlights, global

        var id: Self { self }

        var title: String {
            switch self {
            case .shadows: localized("섀도")
            case .midtones: localized("중간톤")
            case .highlights: localized("하이라이트")
            case .global: localized("전체")
            }
        }

        var keyPath: WritableKeyPath<ColorGrading, ColorGrade> {
            switch self {
            case .shadows: \.shadows
            case .midtones: \.midtones
            case .highlights: \.highlights
            case .global: \.global
            }
        }
    }

    @Binding var grading: ColorGrading
    @State private var zone = Zone.shadows

    var body: some View {
        let grade = $grading[dynamicMember: zone.keyPath]
        Picker(localized("색 보정"), selection: $zone) {
            ForEach(Zone.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.small)

        ColorWheel(grade: grade)
            .frame(width: 150, height: 150)
            .frame(maxWidth: .infinity)

        AdjustmentSlider(
            title: localized("색조"), value: grade.hue, range: 0...1,
            display: { "\(Int(($0 * 360).rounded()))°" },
            trackColors: stride(from: 0.0, through: 1, by: 1.0 / 12).map {
                Color(hue: $0, saturation: 0.75, brightness: 0.9)
            }
        )
        percent("채도", grade.saturation, defaultValue: 0)
        AdjustmentSlider(title: localized("광도"), value: grade.luminance, range: -1...1)
        StudioDivider()
        percent("혼합", $grading.blending, defaultValue: 0.5)
        AdjustmentSlider(title: localized("균형"), value: $grading.balance, range: -1...1)
        Button(localized("색 보정 초기화")) { grading = ColorGrading() }
            .disabled(grading == ColorGrading())
    }

    private func percent(_ key: String, _ value: Binding<Double>, defaultValue: Double) -> some View {
        AdjustmentSlider(
            title: localized(key), value: value, range: 0...1, defaultValue: defaultValue,
            display: { "\(Int(($0 * 100).rounded()))" }
        )
    }
}

private struct ColorWheel: View {
    @Binding var grade: ColorGrade

    var body: some View {
        GeometryReader { geometry in
            let radius = min(geometry.size.width, geometry.size.height) / 2
            let center = CGPoint(x: geometry.size.width / 2, y: geometry.size.height / 2)
            let angle = grade.hue * 2 * .pi
            ZStack {
                Circle()
                    .fill(AngularGradient(
                        colors: stride(from: 0.0, through: 1, by: 1.0 / 12).map {
                            Color(hue: $0, saturation: 0.85, brightness: 0.85)
                        },
                        center: .center
                    ))
                Circle()
                    .fill(RadialGradient(
                        colors: [Color(white: 0.5), Color(white: 0.5).opacity(0)],
                        center: .center, startRadius: 0, endRadius: radius
                    ))
                Circle()
                    .strokeBorder(.white, lineWidth: 2)
                    .background(Circle().fill(.black.opacity(0.25)))
                    .frame(width: 14, height: 14)
                    .position(
                        x: center.x + cos(angle) * grade.saturation * radius,
                        y: center.y + sin(angle) * grade.saturation * radius
                    )
            }
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 0).onChanged { drag in
                    let x = drag.location.x - center.x
                    let y = drag.location.y - center.y
                    var hue = atan2(y, x) / (2 * .pi)
                    if hue < 0 { hue += 1 }
                    var updated = grade
                    updated.hue = hue
                    updated.saturation = min(1, hypot(x, y) / radius)
                    grade = updated
                }
            )
            .simultaneousGesture(TapGesture(count: 2).onEnded {
                grade.hue = 0
                grade.saturation = 0
            })
        }
        .help(localized("가운데에서 멀수록 색이 진해집니다. 더블클릭하면 초기화됩니다"))
        // 같은 값을 아래 색조·채도 슬라이더로 조절할 수 있습니다.
        .accessibilityHidden(true)
    }
}
