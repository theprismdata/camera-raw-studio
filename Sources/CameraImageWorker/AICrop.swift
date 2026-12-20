import CoreGraphics
import Foundation

extension DevelopSettings {
    /// 크롭된 영역. 사진 전체를 0...1로 본 왼쪽 위 원점 좌표입니다.
    func normalizedCrop(imageSize: CGSize) -> CGRect {
        guard isCropAdjusted else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        let rect = RawProcessor.cropRect(in: CGRect(origin: .zero, size: imageSize), settings: self)
        return CGRect(
            x: rect.minX / imageSize.width, y: (imageSize.height - rect.maxY) / imageSize.height,
            width: rect.width / imageSize.width, height: rect.height / imageSize.height
        )
    }

    /// `rect`는 `normalizedCrop`과 같은 좌표이고, `aspect`가 자유가 아니면 이미 그 비율이어야 합니다.
    mutating func setCrop(_ rect: CGRect, imageSize: CGSize, aspect: CropAspect = .freeform) {
        let width = rect.width * imageSize.width, height = rect.height * imageSize.height
        let ratio = width / height
        let baseWidth = min(imageSize.width, imageSize.height * ratio)
        let baseHeight = baseWidth / ratio
        let zoom = min(10, max(1, baseWidth / width))
        let horizontalTravel = max(0, imageSize.width - baseWidth / zoom) / 2
        let verticalTravel = max(0, imageSize.height - baseHeight / zoom) / 2

        cropAspect = aspect
        cropCustomRatio = aspect == .freeform ? Double(ratio) : Self.defaultSettings.cropCustomRatio
        cropZoom = Double(zoom)
        cropOffsetX = horizontalTravel > 0.01 ? Double((rect.midX - 0.5) * imageSize.width / horizontalTravel) : 0
        cropOffsetY = verticalTravel > 0.01 ? Double((rect.midY - 0.5) * imageSize.height / verticalTravel) : 0
    }

    mutating func removeCrop() {
        let defaults = Self.defaultSettings
        cropAspect = defaults.cropAspect
        cropCustomRatio = defaults.cropCustomRatio
        cropZoom = defaults.cropZoom
        cropOffsetX = defaults.cropOffsetX
        cropOffsetY = defaults.cropOffsetY
    }
}

/// AI에게 보낸 사진이 원본의 어느 부분인지 나타냅니다. AI의 크롭 좌표를 원본 좌표로 바꿀 때 씁니다.
struct AICropFrame: Equatable, Sendable {
    let imageSize: CGSize
    let visible: CGRect

    init(imageSize: CGSize, settings: DevelopSettings) {
        self.imageSize = imageSize
        visible = settings.normalizedCrop(imageSize: imageSize)
    }

    /// 이미 잘라 낸 부분은 보내지 않고 얼마나 넓힐 수 있는지만 알려줍니다.
    var hint: String {
        guard visible.width < 0.999 || visible.height < 0.999 else { return "Crop: none, you see the whole frame." }
        func number(_ value: CGFloat) -> String { AIEditPlan.format(max(0, Double(value)), signed: false) }
        return """
        Crop: the photo you see is already cropped. Hidden area available beyond its edges, as fractions of what \
        you see: left \(number(visible.minX / visible.width)), top \(number(visible.minY / visible.height)), \
        right \(number((1 - visible.maxX) / visible.width)), bottom \(number((1 - visible.maxY) / visible.height)).
        """
    }
}

/// AI가 제안한 크롭. 좌표는 AI가 본 사진 기준이고, 0보다 작거나 1보다 크면 이미 잘라 낸 쪽으로 넓힙니다.
struct AICrop: Codable, Equatable, Sendable {
    enum Action: String, Codable, CaseIterable, Sendable { case keep, set, full }
    enum Aspect: String, Codable, CaseIterable, Sendable {
        case free, original
        case square = "1:1", portrait4x5 = "4:5", landscape5x4 = "5:4", portrait3x4 = "3:4", landscape4x3 = "4:3"
        case portrait2x3 = "2:3", landscape3x2 = "3:2", portrait9x16 = "9:16", landscape16x9 = "16:9"

        /// 크롭 메뉴에 있는 비율이면 그 항목이 선택되게 합니다.
        var preset: CropAspect {
            switch self {
            case .original: .original
            case .square: .square
            case .landscape4x3: .fourByThree
            case .landscape3x2: .threeByTwo
            case .landscape16x9: .sixteenByNine
            default: .freeform
            }
        }

        func ratio(in imageSize: CGSize) -> CGFloat? {
            switch self {
            case .free: return nil
            case .original: return imageSize.width / imageSize.height
            default:
                let sides = rawValue.split(separator: ":").compactMap { Double($0) }
                return CGFloat(sides[0] / sides[1])
            }
        }

        var title: String {
            switch self {
            case .free: localized("자유")
            case .original: localized("원본")
            default: rawValue
            }
        }
    }

    let action: Action
    let aspect: Aspect
    let left: Double
    let top: Double
    let right: Double
    let bottom: Double

    /// 실제로 구도가 달라졌을 때만 화면에 보일 이름을 돌려줍니다.
    func apply(to settings: inout DevelopSettings, frame: AICropFrame) -> String? {
        let before = settings.normalizedCrop(imageSize: frame.imageSize)
        switch action {
        case .keep: return nil
        case .full: settings.removeCrop()
        case .set:
            guard let rect = region(in: frame) else { return nil }
            settings.setCrop(rect, imageSize: frame.imageSize, aspect: aspect.preset)
        }
        let after = settings.normalizedCrop(imageSize: frame.imageSize)
        let difference = max(
            abs(after.minX - before.minX), abs(after.minY - before.minY),
            abs(after.maxX - before.maxX), abs(after.maxY - before.maxY)
        )
        guard difference > 0.003 else { return nil }
        return action == .full ? localized("해제") : aspect.title
    }

    /// 고른 부분이 잘리지 않게 비율에 맞춰 넓히고, 사진 밖으로 나가면 안쪽으로 밀어 넣습니다.
    func region(in frame: AICropFrame) -> CGRect? {
        guard [left, top, right, bottom].allSatisfy({ $0.isFinite && abs($0) <= 100 }), right > left, bottom > top
        else { return nil }
        let visible = frame.visible
        let box = CGRect(
            x: visible.minX + left * visible.width, y: visible.minY + top * visible.height,
            width: (right - left) * visible.width, height: (bottom - top) * visible.height
        ).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !box.isNull, box.width >= 0.05, box.height >= 0.05 else { return nil }

        var width = box.width, height = box.height
        if let ratio = aspect.ratio(in: frame.imageSize) {
            // 0...1 좌표에서의 비율
            let target = ratio * frame.imageSize.height / frame.imageSize.width
            if width / height > target { height = width / target } else { width = height * target }
            let scale = min(1, 1 / width, 1 / height)
            width *= scale
            height *= scale
        }
        return CGRect(
            x: min(1 - width, max(0, box.midX - width / 2)), y: min(1 - height, max(0, box.midY - height / 2)),
            width: width, height: height
        )
    }
}
