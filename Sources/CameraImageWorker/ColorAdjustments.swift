import Foundation

struct HSLAdjustment: Hashable, Codable, Sendable {
    var hue = 0.0
    var saturation = 0.0
    var luminance = 0.0

    var isNeutral: Bool { self == HSLAdjustment() }
}

enum MixerColor: String, CaseIterable, Identifiable, Codable, CodingKeyRepresentable, Sendable {
    case red, orange, yellow, green, aqua, blue, purple, magenta

    var id: Self { self }

    var title: String {
        switch self {
        case .red: localized("빨강")
        case .orange: localized("주황")
        case .yellow: localized("노랑")
        case .green: localized("초록")
        case .aqua: localized("청록")
        case .blue: localized("파랑")
        case .purple: localized("보라")
        case .magenta: localized("자홍")
        }
    }

    /// 색상환에서의 중심 각도. `allCases` 순서대로 커져야 합니다.
    var hueDegrees: Double {
        switch self {
        case .red: 0
        case .orange: 30
        case .yellow: 60
        case .green: 120
        case .aqua: 180
        case .blue: 220
        case .purple: 275
        case .magenta: 315
        }
    }
}

struct ColorMixer: Hashable, Codable, Sendable {
    private var adjustments: [MixerColor: HSLAdjustment] = [:]

    var isNeutral: Bool { adjustments.isEmpty }

    subscript(color: MixerColor) -> HSLAdjustment {
        get { adjustments[color] ?? HSLAdjustment() }
        set { adjustments[color] = newValue.isNeutral ? nil : newValue }
    }
}

struct PointColor: Hashable, Codable, Sendable, Identifiable {
    static let maximumCount = 8

    var id = UUID()
    /// 사진에서 고른 색 (0...1 sRGB)
    let red: Double
    let green: Double
    let blue: Double
    var adjustment = HSLAdjustment()
    var range = 0.5
}

struct ColorGrade: Hashable, Codable, Sendable {
    /// 0...1 (색상환 한 바퀴)
    var hue = 0.0
    var saturation = 0.0
    var luminance = 0.0

    var isNeutral: Bool { abs(saturation) < 0.0001 && abs(luminance) < 0.0001 }
}

struct ColorGrading: Hashable, Codable, Sendable {
    var shadows = ColorGrade()
    var midtones = ColorGrade()
    var highlights = ColorGrade()
    var global = ColorGrade()
    var blending = 0.5
    var balance = 0.0

    var isNeutral: Bool {
        shadows.isNeutral && midtones.isNeutral && highlights.isNeutral && global.isNeutral
    }
}

/// 색상 혼합, 포인트 색상, 색 보정을 하나의 3D 색상표로 계산합니다.
struct ColorTransform: Hashable, Sendable {
    let mixer: ColorMixer
    let pointColors: [PointColor]
    let grading: ColorGrading

    static let cubeDimension = 64

    init(mixer: ColorMixer, pointColors: [PointColor], grading: ColorGrading) {
        self.mixer = mixer
        self.pointColors = pointColors.filter { !$0.adjustment.isNeutral }
        self.grading = grading
    }

    var isNeutral: Bool { mixer.isNeutral && pointColors.isEmpty && grading.isNeutral }

    /// `CIColorCube` 형식(빨강이 가장 빨리 변하는 RGBA Float)의 색상표
    func cubeData(dimension: Int = cubeDimension) -> Data {
        let evaluator = Evaluator(self)
        let step = 1 / Double(dimension - 1)
        var values = [Float](repeating: 1, count: dimension * dimension * dimension * 4)
        values.withUnsafeMutableBufferPointer { buffer in
            var offset = 0
            for blue in 0..<dimension {
                for green in 0..<dimension {
                    for red in 0..<dimension {
                        let color = evaluator.apply(
                            SIMD3(Double(red) * step, Double(green) * step, Double(blue) * step)
                        )
                        buffer[offset] = Float(color.x)
                        buffer[offset + 1] = Float(color.y)
                        buffer[offset + 2] = Float(color.z)
                        offset += 4
                    }
                }
            }
        }
        return values.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    func apply(_ color: SIMD3<Double>) -> SIMD3<Double> {
        Evaluator(self).apply(color)
    }
}

private struct Evaluator {
    private struct Point {
        let hsl: SIMD3<Double>
        let adjustment: HSLAdjustment
        let hueTolerance: Double
        let tolerance: Double
    }

    private struct Tone {
        let tint: SIMD3<Double>
        let luminance: Double

        init(_ grade: ColorGrade) {
            let color = rgb(fromHSL: SIMD3(grade.hue * 360, 1, 0.5))
            // 밝기는 그대로 두고 색만 더하도록 휘도 성분을 뺍니다.
            tint = (color - SIMD3(repeating: luma(color))) * (grade.saturation * 0.3)
            luminance = grade.luminance * 0.2
        }
    }

    private let hasMixer: Bool
    private let centers: [Double]
    private let mixer: [HSLAdjustment]
    private let points: [Point]
    private let hasGrading: Bool
    private let shadows: Tone
    private let midtones: Tone
    private let highlights: Tone
    private let global: Tone
    private let blending: Double
    private let gamma: Double

    init(_ transform: ColorTransform) {
        hasMixer = !transform.mixer.isNeutral
        centers = MixerColor.allCases.map(\.hueDegrees)
        mixer = MixerColor.allCases.map { transform.mixer[$0] }
        points = transform.pointColors.map {
            Point(
                hsl: hsl(fromRGB: SIMD3($0.red, $0.green, $0.blue)),
                adjustment: $0.adjustment,
                hueTolerance: 8 + 52 * $0.range,
                tolerance: 0.15 + 0.7 * $0.range
            )
        }
        let grading = transform.grading
        hasGrading = !grading.isNeutral
        shadows = Tone(grading.shadows)
        midtones = Tone(grading.midtones)
        highlights = Tone(grading.highlights)
        global = Tone(grading.global)
        blending = grading.blending
        gamma = pow(2, -grading.balance)
    }

    func apply(_ input: SIMD3<Double>) -> SIMD3<Double> {
        var color = input
        for point in points { color = apply(point, to: color, original: input) }
        if hasMixer { color = mix(color) }
        if hasGrading { color = grade(color) }
        return color.clamped(lowerBound: .zero, upperBound: .one)
    }

    private func apply(_ point: Point, to color: SIMD3<Double>, original: SIMD3<Double>) -> SIMD3<Double> {
        let source = hsl(fromRGB: original)
        let hueDistance = abs(remainder(source.x - point.hsl.x, 360))
        // 회색에 가까운 색은 색조가 의미 없으므로 색조 차이를 덜 따집니다.
        let hueRelevance = min(1, min(source.y, point.hsl.y) / 0.15)
        let weight = falloff(hueDistance / point.hueTolerance * hueRelevance)
            * falloff(abs(source.y - point.hsl.y) / point.tolerance)
            * falloff(abs(source.z - point.hsl.z) / point.tolerance)
        guard weight > 0 else { return color }
        return adjust(color, hue: point.adjustment.hue * 60 * weight,
                      saturation: point.adjustment.saturation * weight,
                      luminance: point.adjustment.luminance * weight)
    }

    private func mix(_ color: SIMD3<Double>) -> SIMD3<Double> {
        let chroma = color.max() - color.min()
        guard chroma > 0 else { return color }
        let hue = hsl(fromRGB: color).x
        let lower = centers.lastIndex { $0 <= hue } ?? 0
        let upper = (lower + 1) % centers.count
        let end = upper == 0 ? 360 : centers[upper]
        let fraction = smoothstep(0, 1, (hue - centers[lower]) / (end - centers[lower]))
        let a = mixer[lower]
        let b = mixer[upper]
        // 무채색에 가까울수록 효과를 줄여 회색 노이즈가 얼룩지지 않게 합니다.
        let strength = smoothstep(0, 0.15, chroma)
        return adjust(
            color,
            hue: (a.hue + (b.hue - a.hue) * fraction) * 30 * strength,
            saturation: (a.saturation + (b.saturation - a.saturation) * fraction) * strength,
            luminance: (a.luminance + (b.luminance - a.luminance) * fraction) * strength
        )
    }

    private func adjust(
        _ color: SIMD3<Double>, hue: Double, saturation: Double, luminance: Double
    ) -> SIMD3<Double> {
        var value = hsl(fromRGB: color)
        value.x += hue
        value.y *= saturation >= 0 ? 1 + (1 - value.y) * saturation : 1 + saturation
        value.z = luminance >= 0
            ? value.z + (1 - value.z) * luminance * 0.5
            : value.z * (1 + luminance * 0.6)
        return rgb(fromHSL: value)
    }

    private func grade(_ color: SIMD3<Double>) -> SIMD3<Double> {
        let y = luma(color)
        let tone = pow(y, gamma)
        let shadow = 1 - smoothstep(0.25 * (1 - blending), 0.4 + 0.3 * blending, tone)
        let highlight = smoothstep(0.6 - 0.3 * blending, 0.75 + 0.25 * blending, tone)
        let middle = max(0, 1 - shadow - highlight)
        // 완전한 검정과 흰색에는 색이 끼지 않게 합니다.
        let fade = min(1, y / 0.1) * min(1, (1 - y) / 0.05)
        let tint = shadows.tint * shadow + midtones.tint * middle + highlights.tint * highlight + global.tint
        let luminance = shadows.luminance * shadow + midtones.luminance * middle
            + highlights.luminance * highlight + global.luminance
        return color + tint * fade + SIMD3(repeating: luminance)
    }
}

private func falloff(_ distance: Double) -> Double {
    1 - smoothstep(0.4, 1, distance)
}

private func smoothstep(_ lower: Double, _ upper: Double, _ value: Double) -> Double {
    let t = min(1, max(0, (value - lower) / (upper - lower)))
    return t * t * (3 - 2 * t)
}

private func luma(_ color: SIMD3<Double>) -> Double {
    color.x * 0.2126 + color.y * 0.7152 + color.z * 0.0722
}

/// 색조는 도(0..<360), 채도와 밝기는 0...1
private func hsl(fromRGB color: SIMD3<Double>) -> SIMD3<Double> {
    let maximum = color.max()
    let minimum = color.min()
    let chroma = maximum - minimum
    let lightness = (maximum + minimum) / 2
    guard chroma > 1e-9 else { return SIMD3(0, 0, lightness) }
    var hue: Double
    if maximum == color.x {
        hue = (color.y - color.z) / chroma
        if hue < 0 { hue += 6 }
    } else if maximum == color.y {
        hue = (color.z - color.x) / chroma + 2
    } else {
        hue = (color.x - color.y) / chroma + 4
    }
    return SIMD3(hue * 60, chroma / max(1e-9, 1 - abs(2 * lightness - 1)), lightness)
}

private func rgb(fromHSL value: SIMD3<Double>) -> SIMD3<Double> {
    let lightness = min(1, max(0, value.z))
    let chroma = (1 - abs(2 * lightness - 1)) * min(1, max(0, value.y))
    var hue = value.x.truncatingRemainder(dividingBy: 360)
    if hue < 0 { hue += 360 }
    let sector = hue / 60
    let x = chroma * (1 - abs(sector.truncatingRemainder(dividingBy: 2) - 1))
    let base: SIMD3<Double>
    switch sector {
    case ..<1: base = SIMD3(chroma, x, 0)
    case ..<2: base = SIMD3(x, chroma, 0)
    case ..<3: base = SIMD3(0, chroma, x)
    case ..<4: base = SIMD3(0, x, chroma)
    case ..<5: base = SIMD3(x, 0, chroma)
    default: base = SIMD3(chroma, 0, x)
    }
    return base + SIMD3(repeating: lightness - chroma / 2)
}
