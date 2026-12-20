import Foundation

enum AutomaticFilter: String, CaseIterable, Identifiable {
    case original
    case natural
    case vividTravel
    case warmFilm
    case night
    case portrait
    case cinematicPortrait

    var id: Self { self }

    var title: String {
        switch self {
        case .original: localized("원본")
        case .natural: localized("자연스럽게")
        case .vividTravel: localized("선명한 여행")
        case .warmFilm: localized("따뜻한 필름")
        case .night: localized("야간 개선")
        case .portrait: localized("인물 보정")
        case .cinematicPortrait: "Cinematic Portrait"
        }
    }

    var subtitle: String {
        switch self {
        case .original: localized("효과를 초기화합니다")
        case .natural: localized("밝기와 암부를 자연스럽게")
        case .vividTravel: localized("색과 풍경을 또렷하게")
        case .warmFilm: localized("따뜻한 색과 필름 입자")
        case .night: localized("어두운 사진과 노이즈 개선")
        case .portrait: localized("피부와 얼굴 디테일 보정")
        case .cinematicPortrait: localized("따뜻한 피부톤과 차분한 영화 색감")
        }
    }

    var symbol: String {
        switch self {
        case .original: "arrow.counterclockwise"
        case .natural: "leaf"
        case .vividTravel: "sun.max"
        case .warmFilm: "film"
        case .night: "moon.stars"
        case .portrait: "person.crop.circle"
        case .cinematicPortrait: "camera.aperture"
        }
    }
}

extension DevelopSettings {
    /// 색감·효과만 복사하고 사진마다 다른 구도(크롭·회전·원근·얼굴 영역)와 저장 품질은 유지합니다.
    func pastingAdjustments(from other: DevelopSettings) -> DevelopSettings {
        var result = other
        result.faceRegion = faceRegion
        result.rotationDegrees = rotationDegrees
        result.perspectiveVertical = perspectiveVertical
        result.perspectiveHorizontal = perspectiveHorizontal
        result.cropAspect = cropAspect
        result.cropCustomRatio = cropCustomRatio
        result.cropZoom = cropZoom
        result.cropOffsetX = cropOffsetX
        result.cropOffsetY = cropOffsetY
        result.jpegQuality = jpegQuality
        return result
    }

    func applying(_ filter: AutomaticFilter) -> DevelopSettings {
        var result = pastingAdjustments(from: .defaultSettings)
        result.lens = lens
        result.faceRegion = nil

        switch filter {
        case .original:
            break
        case .natural:
            result.shadows = 0.16
            result.highlights = -0.1
            result.whites = 0.04
            result.blacks = -0.04
        case .vividTravel:
            result.contrast = 1.12
            result.saturation = 1.18
            result.highlights = -0.16
            result.shadows = 0.2
            result.whites = 0.12
            result.blacks = -0.12
            result.vignetteAmount = 0.08
        case .warmFilm:
            result.contrast = 1.08
            result.saturation = 0.96
            result.whiteBalanceTemperatureShift = 350
            result.whiteBalanceTint = 4
            result.highlights = -0.12
            result.shadows = 0.12
            result.blacks = 0.1
            result.vignetteAmount = 0.2
            result.grainAmount = 0.24
            result.grainSize = 1.2
            result.grainRoughness = 0.55
        case .night:
            result.exposure = 0.22
            result.contrast = 1.08
            result.saturation = 0.95
            result.highlights = -0.34
            result.shadows = 0.26
            result.whites = -0.08
            result.blacks = -0.08
            result.aiDenoiseStrength = .medium
        case .portrait:
            result.contrast = 0.98
            result.saturation = 1.02
            result.whiteBalanceTemperatureShift = 150
            result.highlights = -0.2
            result.shadows = 0.18
            result.blacks = 0.04
            result.faceRestorationStrength = .medium
        case .cinematicPortrait:
            result.cinematicPortrait = true
            result.contrast = 1.10
            result.highlights = -0.22
            result.shadows = 0.08
            result.blacks = -0.16
            result.vignetteAmount = 0.10
        }
        return result
    }

    var isCropAdjusted: Bool {
        cropAspect != .original
            || abs(cropZoom - 1) > 0.001
            || abs(cropOffsetX) > 0.001
            || abs(cropOffsetY) > 0.001
    }

    var hasActiveAIEnhancement: Bool {
        aiDenoiseStrength != .off
            || shakeCorrectionStrength != .off
            || faceRestorationStrength != .off
    }
}
