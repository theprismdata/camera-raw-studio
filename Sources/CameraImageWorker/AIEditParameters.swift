import Foundation

/// AI가 바꿀 수 있는 슬라이더 하나. AI에게는 화면에 보이는 것과 같은 단위로 값을 주고받습니다.
struct AIEditParameter: Sendable {
    let name: String
    let title: String
    let range: ClosedRange<Double>
    let hint: String
    let keyPath: WritableKeyPath<DevelopSettings, Double> & Sendable
    /// 저장값 = base + 화면값 × scale
    var base = 0.0
    var scale = 0.01

    func value(in settings: DevelopSettings) -> Double {
        (settings[keyPath: keyPath] - base) / scale
    }

    func set(_ value: Double, in settings: inout DevelopSettings) {
        settings[keyPath: keyPath] = base + clamped(value) * scale
    }

    func clamped(_ value: Double) -> Double {
        min(range.upperBound, max(range.lowerBound, value))
    }

    static var all: [AIEditParameter] {
        let signed = -100.0...100.0
        let unsigned = 0.0...100.0
        var result = [
            AIEditParameter(name: "exposure", title: localized("노출"), range: -2...2,
                            hint: "EV stops, + brightens", keyPath: \.exposure, scale: 1),
            AIEditParameter(name: "contrast", title: localized("대비"), range: signed,
                            hint: "", keyPath: \.contrast, base: 1.05, scale: 0.0035),
            AIEditParameter(name: "highlights", title: localized("하이라이트"), range: signed,
                            hint: "- recovers bright areas", keyPath: \.highlights),
            AIEditParameter(name: "shadows", title: localized("섀도"), range: signed,
                            hint: "+ opens dark areas", keyPath: \.shadows),
            AIEditParameter(name: "whites", title: localized("화이트"), range: signed,
                            hint: "+ brightens the brightest tones", keyPath: \.whites),
            AIEditParameter(name: "blacks", title: localized("블랙"), range: signed,
                            hint: "+ lifts (fades) the darkest tones", keyPath: \.blacks),
            AIEditParameter(name: "temperature", title: localized("색온도"), range: -3_000...3_000,
                            hint: "kelvin shift, + warmer/yellow, - cooler/blue",
                            keyPath: \.whiteBalanceTemperatureShift, scale: 1),
            AIEditParameter(name: "tint", title: localized("색조"), range: signed,
                            hint: "+ magenta, - green", keyPath: \.whiteBalanceTint, scale: 1),
            AIEditParameter(name: "vibrance", title: localized("생동감"), range: signed,
                            hint: "saturation that protects skin and already vivid colors", keyPath: \.vibrance),
            AIEditParameter(name: "saturation", title: localized("채도"), range: -100...80,
                            hint: "-100 is black and white", keyPath: \.saturation, base: 1),
            AIEditParameter(name: "vignette_amount", title: localized("비네팅"), range: signed,
                            hint: "+ darkens the corners, - brightens them", keyPath: \.vignetteAmount),
            AIEditParameter(name: "vignette_midpoint", title: localized("비네팅 중심점"), range: unsigned,
                            hint: "default 50", keyPath: \.vignetteMidpoint),
            AIEditParameter(name: "vignette_feather", title: localized("비네팅 부드러움"), range: unsigned,
                            hint: "default 50", keyPath: \.vignetteFeather),
            AIEditParameter(name: "grain_amount", title: localized("필름 그레인"), range: unsigned,
                            hint: "", keyPath: \.grainAmount),
            AIEditParameter(name: "grain_size", title: localized("그레인 크기"), range: 0.5...3,
                            hint: "default 1", keyPath: \.grainSize, scale: 1),
            AIEditParameter(name: "grain_roughness", title: localized("그레인 거칠기"), range: unsigned,
                            hint: "default 50", keyPath: \.grainRoughness),
            AIEditParameter(name: "rotation", title: localized("수평 회전"), range: -10...10,
                            hint: "degrees, + counterclockwise, for leveling the horizon",
                            keyPath: \.rotationDegrees, scale: 1),
        ]
        for color in MixerColor.allCases {
            func add(
                _ suffix: String, _ title: String, _ hint: String,
                _ keyPath: WritableKeyPath<DevelopSettings, Double> & Sendable
            ) {
                result.append(AIEditParameter(
                    name: "mixer_\(color.rawValue)_\(suffix)", title: "\(color.title) \(title)",
                    range: signed, hint: hint, keyPath: keyPath
                ))
            }
            add("hue", localized("색조"), "rotates this color up to 30 degrees, + toward the next color",
                \.colorMixer[color].hue)
            add("saturation", localized("채도"), "", \.colorMixer[color].saturation)
            add("luminance", localized("광도"), "", \.colorMixer[color].luminance)
        }
        let zones: [(String, String, WritableKeyPath<ColorGrading, ColorGrade> & Sendable)] = [
            ("shadows", localized("섀도"), \.shadows),
            ("midtones", localized("중간톤"), \.midtones),
            ("highlights", localized("하이라이트"), \.highlights),
            ("global", localized("전체"), \.global),
        ]
        for (name, title, zone) in zones {
            let label = "\(localized("색 보정")) \(title)"
            result.append(AIEditParameter(
                name: "grading_\(name)_hue", title: "\(label) \(localized("색조"))", range: 0...360,
                hint: "degrees: 0 red, 30 orange, 60 yellow, 120 green, 180 cyan, 240 blue, 300 magenta; "
                    + "has no effect while this zone's saturation is 0",
                keyPath: \.colorGrading[dynamicMember: zone].hue, scale: 1.0 / 360
            ))
            result.append(AIEditParameter(
                name: "grading_\(name)_saturation", title: "\(label) \(localized("채도"))", range: unsigned,
                hint: "tint strength, 10-30 is already visible", keyPath: \.colorGrading[dynamicMember: zone].saturation
            ))
            result.append(AIEditParameter(
                name: "grading_\(name)_luminance", title: "\(label) \(localized("광도"))", range: signed,
                hint: "", keyPath: \.colorGrading[dynamicMember: zone].luminance
            ))
        }
        result.append(AIEditParameter(
            name: "grading_blending", title: "\(localized("색 보정")) \(localized("혼합"))", range: unsigned,
            hint: "default 50", keyPath: \.colorGrading.blending
        ))
        result.append(AIEditParameter(
            name: "grading_balance", title: "\(localized("색 보정")) \(localized("균형"))", range: signed,
            hint: "default 0", keyPath: \.colorGrading.balance
        ))
        return result
    }
}

private extension ColorGrading {
    subscript(dynamicMember zone: WritableKeyPath<ColorGrading, ColorGrade> & Sendable) -> ColorGrade {
        get { self[keyPath: zone] }
        set { self[keyPath: zone] = newValue }
    }
}

/// AI가 돌려주는 편집안
struct AIEditPlan: Codable, Equatable, Sendable {
    struct Change: Codable, Equatable, Sendable {
        let setting: String
        let value: Double
    }

    let message: String
    let reset: Bool
    let changes: [Change]
    var crop: AICrop?

    struct AppliedChange: Hashable, Sendable {
        let title: String
        let value: String
    }

    /// 모르는 항목은 무시하고 범위를 벗어난 값은 잘라냅니다. 실제로 달라진 항목만 돌려줍니다.
    /// `cropFrame`이 없으면 크롭은 바꾸지 않습니다.
    func apply(
        to settings: DevelopSettings, cropFrame: AICropFrame? = nil
    ) -> (settings: DevelopSettings, applied: [AppliedChange]) {
        let parameters = AIEditParameter.all
        var result = settings
        if reset {
            result = settings.pastingAdjustments(from: .defaultSettings)
            // 렌즈 왜곡 보정은 색감 편집이 아니므로 그대로 둡니다.
            result.lens = settings.lens
        }
        for change in changes where change.value.isFinite {
            parameters.first { $0.name == change.setting }?.set(change.value, in: &result)
        }
        var applied = parameters.compactMap { parameter -> AppliedChange? in
            let before = parameter.value(in: settings)
            let after = parameter.value(in: result)
            guard abs(after - before) > 0.001 else { return nil }
            return AppliedChange(title: parameter.title, value: Self.format(after, signed: parameter.range.lowerBound < 0))
        }
        if let crop, let cropFrame, let title = crop.apply(to: &result, frame: cropFrame) {
            applied.insert(AppliedChange(title: localized("크롭"), value: title), at: 0)
        }
        return (result, applied)
    }

    static func format(_ value: Double, signed: Bool) -> String {
        let number = value.formatted(
            .number.precision(.fractionLength(0...2)).grouping(.never).locale(Locale(identifier: "en_US_POSIX"))
        )
        return signed && value > 0 ? "+\(number)" : number
    }
}
