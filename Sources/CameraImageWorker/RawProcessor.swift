import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import UniformTypeIdentifiers

enum RawProcessorError: LocalizedError {
    case unreadableImage(URL)
    case jpegEncodingFailed(URL)
    case previewEncodingFailed(URL)

    var errorDescription: String? {
        switch self {
        case .unreadableImage(let url):
            localizedFormat("이미지를 읽을 수 없습니다: %@", url.lastPathComponent)
        case .jpegEncodingFailed(let url):
            localizedFormat("JPEG 변환에 실패했습니다: %@", url.lastPathComponent)
        case .previewEncodingFailed(let url):
            localizedFormat("미리보기를 만들 수 없습니다: %@", url.lastPathComponent)
        }
    }
}

actor RawProcessor {
    private let context = CIContext(options: [
        .cacheIntermediates: false,
        .useSoftwareRenderer: false
    ])
    private let denoiser = RestormerDenoiser()
    private let faceRestorer = FaceRestorer()
    /// 슬라이더를 움직일 때마다 색상표를 다시 만들지 않도록 마지막 결과를 보관합니다.
    private var cachedColorCube: (transform: ColorTransform, data: Data)?

    func develop(source: URL, destinationFolder: URL, settings: DevelopSettings) throws -> URL {
        try writeDeveloped(
            source: source,
            destinationURL: Self.availableOutputURL(for: source, in: destinationFolder),
            settings: settings
        )
    }

    func saveEdited(source: URL, destinationFolder: URL, settings: DevelopSettings) throws -> URL {
        try writeDeveloped(
            source: source,
            destinationURL: Self.availableEditedOutputURL(for: source, in: destinationFolder),
            settings: settings
        )
    }

    private func writeDeveloped(
        source: URL,
        destinationURL: URL,
        settings: DevelopSettings
    ) throws -> URL {
        let image = try developedImage(source: source, settings: settings)
        let denoised = try denoiser.enhance(
            image,
            strength: settings.aiDenoiseStrength,
            context: context
        )
        let stabilized = applyShakeCorrection(
            to: denoised,
            strength: settings.shakeCorrectionStrength
        )
        let enhanced = try restoreFacesAfterCrop(in: stabilized, source: source, settings: settings)

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let options: [CIImageRepresentationOption: Any] = [
            kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: settings.jpegQuality
        ]

        do {
            try context.writeJPEGRepresentation(
                of: enhanced,
                to: destinationURL,
                colorSpace: colorSpace,
                options: options
            )
        } catch {
            throw RawProcessorError.jpegEncodingFailed(source)
        }
        return destinationURL
    }

    /// 얼굴 영역은 크롭 전 사진을 기준으로 저장되므로 잘린 사진의 좌표로 바꿔 적용합니다.
    private func restoreFacesAfterCrop(
        in image: CIImage,
        source: URL,
        settings: DevelopSettings
    ) throws -> CIImage {
        guard settings.faceRestorationStrength != .off else { return image }
        var manualRegion: NormalizedRegion?
        if let region = settings.faceRegion {
            guard let extent = sourceImage(source: source, settings: settings)?.extent else {
                throw RawProcessorError.unreadableImage(source)
            }
            manualRegion = Self.region(region, afterCropping: Self.cropRect(in: extent, settings: settings), from: extent)
            // 지정한 얼굴이 크롭으로 잘려 나갔으면 보정할 대상이 없습니다.
            guard manualRegion != nil else { return image }
        }
        return faceRestorer.restore(
            image,
            strength: settings.faceRestorationStrength,
            manualRegion: manualRegion,
            context: context
        )
    }

    func previewJPEGData(source: URL, settings: DevelopSettings, maxDimension: CGFloat = 1_600) throws -> Data {
        let image = try developedImage(source: source, settings: settings, applyingCrop: false)
        let longestEdge = max(image.extent.width, image.extent.height)
        let previewLimit = settings.aiDenoiseStrength == .off ? maxDimension : min(maxDimension, 640)
        let scale = min(1, previewLimit / longestEdge)
        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let denoised = try denoiser.enhance(
            scaled,
            strength: settings.aiDenoiseStrength,
            context: context
        )
        let stabilized = applyShakeCorrection(
            to: denoised,
            strength: settings.shakeCorrectionStrength
        )
        let preview = faceRestorer.restore(
            stabilized,
            strength: settings.faceRestorationStrength,
            manualRegion: settings.faceRegion,
            context: context
        )
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

        guard let data = context.jpegRepresentation(
            of: preview,
            colorSpace: colorSpace,
            options: [
                kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.82
            ]
        ) else {
            throw RawProcessorError.previewEncodingFailed(source)
        }
        return data
    }

    /// AI에게 보낼 축소본. 크롭으로 잘라 낸 부분과 위치 같은 촬영 정보는 포함하지 않습니다.
    func analysisJPEGData(source: URL, settings: DevelopSettings, maxDimension: CGFloat = 1_024) throws -> Data {
        let image = try developedImage(source: source, settings: settings)
        let scale = min(1, maxDimension / max(image.extent.width, image.extent.height))
        let scaled = image
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            .settingProperties([:])
        guard let data = context.jpegRepresentation(
            of: scaled,
            colorSpace: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.85]
        ) else {
            throw RawProcessorError.previewEncodingFailed(source)
        }
        return data
    }

    func originalPreviewJPEGData(source: URL, maxDimension: CGFloat = 1_600) throws -> Data {
        guard let image = sourceImage(source: source, settings: .defaultSettings) else {
            throw RawProcessorError.unreadableImage(source)
        }
        let longestEdge = max(image.extent.width, image.extent.height)
        let scale = min(1, maxDimension / longestEdge)
        let preview = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

        guard let data = context.jpegRepresentation(
            of: preview,
            colorSpace: colorSpace,
            options: [
                kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.82
            ]
        ) else {
            throw RawProcessorError.previewEncodingFailed(source)
        }
        return data
    }

    static func outputURL(for source: URL, in destinationFolder: URL) -> URL {
        destinationFolder
            .appendingPathComponent(source.deletingPathExtension().lastPathComponent)
            .appendingPathExtension("jpg")
    }

    /// 같은 이름의 파일(원본 JPEG 포함)이 이미 있으면 덮어쓰지 않고 `_edit` 이름을 사용합니다.
    static func availableOutputURL(for source: URL, in destinationFolder: URL) -> URL {
        let preferred = outputURL(for: source, in: destinationFolder)
        guard FileManager.default.fileExists(atPath: preferred.path) else { return preferred }
        return availableEditedOutputURL(for: source, in: destinationFolder)
    }

    static func availableEditedOutputURL(for source: URL, in destinationFolder: URL) -> URL {
        let stem = source.deletingPathExtension().lastPathComponent
        let firstChoice = destinationFolder
            .appendingPathComponent("\(stem)_edit")
            .appendingPathExtension("jpg")
        guard FileManager.default.fileExists(atPath: firstChoice.path) else { return firstChoice }

        var sequence = 2
        while true {
            let candidate = destinationFolder
                .appendingPathComponent("\(stem)_edit_\(sequence)")
                .appendingPathExtension("jpg")
            if !FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
            sequence += 1
        }
    }

    private func developedImage(
        source: URL,
        settings: DevelopSettings,
        applyingCrop: Bool = true
    ) throws -> CIImage {
        guard var image = sourceImage(source: source, settings: settings) else {
            throw RawProcessorError.unreadableImage(source)
        }

        image = Self.applyLensCorrection(to: image, strength: settings.lens.distortionCorrection)
        image = applyStraightening(to: image, degrees: settings.rotationDegrees)
        image = applyPerspective(to: image, settings: settings)
        if applyingCrop {
            image = Self.applyCrop(
                to: image,
                aspect: settings.cropAspect,
                customRatio: settings.cropCustomRatio,
                zoom: settings.cropZoom,
                offsetX: settings.cropOffsetX,
                offsetY: settings.cropOffsetY
            )
        }
        image = applyTone(to: image, settings: settings)
        if settings.cinematicPortrait {
            image = applyCinematicPortrait(to: image)
        }
        image = applyColorTransform(to: image, settings: settings)
        if applyingCrop {
            image = applyVignette(to: image, settings: settings)
        } else {
            // 저장본과 똑같이 크롭 영역을 기준으로 비네팅을 그립니다.
            let crop = Self.cropRect(in: image.extent, settings: settings)
            // 축소할 때 경계에 원본 픽셀이 비치지 않도록 가장자리를 조금 늘려 덮습니다.
            let margin = max(crop.width, crop.height) * 0.005
            image = applyVignette(to: image.cropped(to: crop), settings: settings)
                .clampedToExtent()
                .cropped(to: crop.insetBy(dx: -margin, dy: -margin).intersection(image.extent))
                .composited(over: image)
        }
        return applyGrain(to: image, settings: settings)
    }

    private func sourceImage(source: URL, settings: DevelopSettings) -> CIImage? {
        guard PhotoDiscovery.isRaw(source) else {
            guard let image = CIImage(contentsOf: source, options: [.applyOrientationProperty: true]) else {
                return nil
            }
            return Self.applyWhiteBalance(to: image, settings: settings)
        }

        guard let rawFilter = CIRAWFilter(imageURL: source) else { return nil }
        rawFilter.neutralTemperature = Float(
            min(50_000, max(2_000, Double(rawFilter.neutralTemperature) + settings.whiteBalanceTemperatureShift))
        )
        rawFilter.neutralTint = Float(
            min(150, max(-150, Double(rawFilter.neutralTint) + settings.whiteBalanceTint))
        )
        return rawFilter.outputImage?.oriented(rawFilter.orientation)
    }

    /// RAW가 아닌 사진은 이미 현상된 색을 기준(6500K)으로 상대적으로 조절합니다.
    static func applyWhiteBalance(to image: CIImage, settings: DevelopSettings) -> CIImage {
        guard abs(settings.whiteBalanceTemperatureShift) >= 1 || abs(settings.whiteBalanceTint) >= 0.01 else {
            return image
        }
        let filter = CIFilter.temperatureAndTint()
        filter.inputImage = image
        filter.neutral = CIVector(
            x: 6_500 + settings.whiteBalanceTemperatureShift,
            y: settings.whiteBalanceTint
        )
        filter.targetNeutral = CIVector(x: 6_500, y: 0)
        return (filter.outputImage ?? image).cropped(to: image.extent)
    }

    private static let cinematicCubeDimension = 32
    private static let cinematicCubeData: Data = {
        let side = cinematicCubeDimension
        var values: [Float] = []
        values.reserveCapacity(side * side * side * 4)
        for b in 0..<side {
            for g in 0..<side {
                for r in 0..<side {
                    let red = Float(r) / Float(side - 1)
                    let green = Float(g) / Float(side - 1)
                    let blue = Float(b) / Float(side - 1)
                    let luminance = 0.2126 * red + 0.7152 * green + 0.0722 * blue
                    let chroma = max(red, green, blue) - min(red, green, blue)
                    let hueRatio = (green - blue) / max(chroma, 0.001)
                    let warmHue = max(0, 1 - abs(hueRatio - 0.42) / 0.55)
                    let skin = red > green && green >= blue ? warmHue * min(1, chroma * 5) : 0
                    let saturation = 0.76 + 0.30 * skin
                    let shadow = max(0, 1 - luminance * 3) * (1 - skin)
                    let warmth = skin * min(1, luminance * 3) * 0.045
                    let neutralCool = (1 - skin) * (1 - min(1, chroma * 3)) * luminance * 0.018
                    let gradedRed = luminance + (red - luminance) * saturation + warmth - neutralCool - shadow * luminance * 0.08
                    let gradedGreen = luminance + (green - luminance) * saturation + warmth * 0.35
                    let gradedBlue = luminance + (blue - luminance) * saturation - warmth * 0.65 + neutralCool + shadow * luminance * 0.10
                    values.append(contentsOf: [gradedRed, gradedGreen, gradedBlue].map { min(1, max(0, $0)) })
                    values.append(1)
                }
            }
        }
        return values.withUnsafeBytes { Data($0) }
    }()

    /// 피부색은 따뜻하게 살리고 나머지 색은 차분하게 낮춥니다.
    private func applyCinematicPortrait(to image: CIImage) -> CIImage {
        let filter = CIFilter.colorCubeWithColorSpace()
        filter.inputImage = image
        filter.cubeDimension = Float(Self.cinematicCubeDimension)
        filter.cubeData = Self.cinematicCubeData
        filter.colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        return (filter.outputImage ?? image).cropped(to: image.extent)
    }

    private func applyColorTransform(to image: CIImage, settings: DevelopSettings) -> CIImage {
        let transform = ColorTransform(
            mixer: settings.colorMixer,
            pointColors: settings.pointColors,
            grading: settings.colorGrading
        )
        guard !transform.isNeutral else { return image }
        let data: Data
        if let cachedColorCube, cachedColorCube.transform == transform {
            data = cachedColorCube.data
        } else {
            data = transform.cubeData()
            cachedColorCube = (transform, data)
        }
        let filter = CIFilter.colorCubeWithColorSpace()
        filter.inputImage = image
        filter.cubeDimension = Float(ColorTransform.cubeDimension)
        filter.cubeData = data
        filter.colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        return (filter.outputImage ?? image).cropped(to: image.extent)
    }

    /// 포인트 색상이 적용되기 직전 단계의 색을 읽습니다. `location`은 크롭 전 사진 기준이며 왼쪽 위가 원점입니다.
    func sampleColor(source: URL, settings: DevelopSettings, at location: CGPoint) throws -> PointColor {
        var baseSettings = settings
        baseSettings.colorMixer = ColorMixer()
        baseSettings.pointColors = []
        baseSettings.colorGrading = ColorGrading()
        baseSettings.vignetteAmount = 0
        baseSettings.grainAmount = 0
        let image = try developedImage(source: source, settings: baseSettings, applyingCrop: false)
        let extent = image.extent
        let side = max(3, max(extent.width, extent.height) * 0.003)
        let area = CGRect(
            x: extent.minX + location.x * extent.width - side / 2,
            y: extent.minY + (1 - location.y) * extent.height - side / 2,
            width: side,
            height: side
        ).intersection(extent)

        let average = CIFilter.areaAverage()
        average.inputImage = image
        average.extent = area
        guard !area.isEmpty, let output = average.outputImage else {
            throw RawProcessorError.unreadableImage(source)
        }
        var pixel = [UInt8](repeating: 0, count: 4)
        context.render(
            output, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
            format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)
        )
        return PointColor(
            red: Double(pixel[0]) / 255,
            green: Double(pixel[1]) / 255,
            blue: Double(pixel[2]) / 255
        )
    }

    private func applyTone(to image: CIImage, settings: DevelopSettings) -> CIImage {
        let exposure = CIFilter.exposureAdjust()
        exposure.inputImage = image
        exposure.ev = Float(settings.exposure)

        let controls = CIFilter.colorControls()
        controls.inputImage = exposure.outputImage
        controls.contrast = Float(settings.contrast)
        controls.saturation = Float(settings.saturation)

        var colored = controls.outputImage
        if abs(settings.vibrance) > 0.001 {
            let vibrance = CIFilter.vibrance()
            vibrance.inputImage = colored
            vibrance.amount = Float(settings.vibrance)
            colored = vibrance.outputImage
        }

        let highlightShadow = CIFilter.highlightShadowAdjust()
        highlightShadow.inputImage = colored
        highlightShadow.highlightAmount = Float(min(2, max(0, 1 + settings.highlights)))
        highlightShadow.shadowAmount = Float(min(1, max(-1, settings.shadows)))

        let curve = CIFilter.toneCurve()
        curve.inputImage = highlightShadow.outputImage
        curve.point0 = CGPoint(x: 0, y: min(0.18, max(0, settings.blacks * 0.15)))
        curve.point1 = CGPoint(x: 0.25, y: min(0.45, max(0.05, 0.25 + settings.blacks * 0.12)))
        curve.point2 = CGPoint(x: 0.5, y: 0.5)
        curve.point3 = CGPoint(x: 0.75, y: min(0.95, max(0.55, 0.75 + settings.whites * 0.12)))
        curve.point4 = CGPoint(x: 1, y: min(1, max(0.82, 1 + min(0, settings.whites) * 0.15)))

        return curve.outputImage ?? highlightShadow.outputImage ?? controls.outputImage ?? image
    }

    private func applyShakeCorrection(
        to image: CIImage,
        strength: ShakeCorrectionStrength
    ) -> CIImage {
        guard strength != .off else { return image }

        let parameters: (radius: Float, intensity: Float, sharpness: Float)
        switch strength {
        case .off:
            return image
        case .low:
            parameters = (1.2, 0.35, 0.25)
        case .medium:
            parameters = (1.8, 0.55, 0.4)
        case .high:
            parameters = (2.4, 0.75, 0.55)
        }

        let unsharp = CIFilter.unsharpMask()
        unsharp.inputImage = image
        unsharp.radius = parameters.radius
        unsharp.intensity = parameters.intensity

        let sharpen = CIFilter.sharpenLuminance()
        sharpen.inputImage = unsharp.outputImage
        sharpen.sharpness = parameters.sharpness
        return (sharpen.outputImage ?? unsharp.outputImage ?? image).cropped(to: image.extent)
    }

    static func applyLensCorrection(to image: CIImage, strength: Double) -> CIImage {
        guard abs(strength) > 0.001 else { return image }

        let filter = CIFilter.bumpDistortion()
        filter.inputImage = image.clampedToExtent()
        filter.center = CGPoint(x: image.extent.midX, y: image.extent.midY)
        filter.radius = Float(max(image.extent.width, image.extent.height) * lensCorrectionRadius)
        filter.scale = Float(-strength)
        guard let corrected = filter.outputImage else { return image }

        let scale = lensCorrectionScale(
            width: image.extent.width,
            height: image.extent.height,
            strength: strength
        )
        let transform = CGAffineTransform(translationX: image.extent.midX, y: image.extent.midY)
            .scaledBy(x: scale, y: scale)
            .translatedBy(x: -image.extent.midX, y: -image.extent.midY)
        return corrected.transformed(by: transform).cropped(to: image.extent)
    }

    private static let lensCorrectionRadius = 0.72

    /// 왜곡 보정이 사진 바깥의 픽셀을 끌어와 가장자리에 줄무늬를 만들지 않도록 하는 최소 확대 배율입니다.
    ///
    /// `bumpDistortion`은 중심에서 `r`만큼 떨어진 점을 `r × (1 + strength × (1 - smoothstep(r / radius)))`
    /// 위치에서 가져옵니다. 중심에 가장 가까운 짧은 변의 한가운데가 가장 많이 벗어나므로 그 점을 기준으로 계산합니다.
    static func lensCorrectionScale(width: CGFloat, height: CGFloat, strength: Double) -> CGFloat {
        guard strength > 0 else { return 1 }
        let edge = min(width, height) / 2 / (max(width, height) * lensCorrectionRadius)
        var scale: CGFloat = 1
        for _ in 0..<20 {
            let t = min(1, edge / scale)
            scale = 1 + CGFloat(strength) * (1 - t * t * (3 - 2 * t))
        }
        return scale
    }

    private func applyPerspective(to image: CIImage, settings: DevelopSettings) -> CIImage {
        let vertical = settings.perspectiveVertical
        let horizontal = settings.perspectiveHorizontal
        guard abs(vertical) > 0.001 || abs(horizontal) > 0.001 else { return image }

        let extent = image.extent
        let verticalInset = extent.width * CGFloat(vertical) * 0.18
        let horizontalInset = extent.height * CGFloat(horizontal) * 0.18
        let filter = CIFilter.perspectiveTransform()
        filter.inputImage = image.clampedToExtent()
        filter.topLeft = CGPoint(
            x: extent.minX + verticalInset,
            y: extent.maxY - horizontalInset
        )
        filter.topRight = CGPoint(
            x: extent.maxX - verticalInset,
            y: extent.maxY + horizontalInset
        )
        filter.bottomLeft = CGPoint(
            x: extent.minX - verticalInset,
            y: extent.minY + horizontalInset
        )
        filter.bottomRight = CGPoint(
            x: extent.maxX + verticalInset,
            y: extent.minY - horizontalInset
        )
        return (filter.outputImage ?? image).cropped(to: extent)
    }

    private func applyVignette(to image: CIImage, settings: DevelopSettings) -> CIImage {
        guard abs(settings.vignetteAmount) > 0.001 else { return image }
        let filter = CIFilter.vignette()
        filter.inputImage = image
        filter.intensity = Float(settings.vignetteAmount * 2)
        let baseRadius = min(image.extent.width, image.extent.height)
        filter.radius = Float(baseRadius * (0.18 + settings.vignetteMidpoint * 0.58 + settings.vignetteFeather * 0.18))
        return (filter.outputImage ?? image).cropped(to: image.extent)
    }

    private func applyGrain(to image: CIImage, settings: DevelopSettings) -> CIImage {
        guard settings.grainAmount > 0.001 else { return image }
        guard let random = CIFilter.randomGenerator().outputImage else { return image }
        let scale = CGFloat(max(0.35, settings.grainSize))
        let noise = random.transformed(by: CGAffineTransform(scaleX: scale, y: scale))

        let monochrome = CIFilter.colorControls()
        monochrome.inputImage = noise
        monochrome.saturation = 0
        monochrome.contrast = Float(0.8 + settings.grainRoughness * 1.8)

        let amount = Float(settings.grainAmount * 0.12)
        let matrix = CIFilter.colorMatrix()
        matrix.inputImage = monochrome.outputImage
        matrix.rVector = CIVector(x: CGFloat(amount), y: 0, z: 0, w: 0)
        matrix.gVector = CIVector(x: 0, y: CGFloat(amount), z: 0, w: 0)
        matrix.bVector = CIVector(x: 0, y: 0, z: CGFloat(amount), w: 0)
        matrix.biasVector = CIVector(x: -CGFloat(amount) / 2, y: -CGFloat(amount) / 2, z: -CGFloat(amount) / 2, w: 0)

        let composite = CIFilter.additionCompositing()
        composite.inputImage = matrix.outputImage?.cropped(to: image.extent)
        composite.backgroundImage = image
        return (composite.outputImage ?? image).cropped(to: image.extent)
    }

    private func applyStraightening(to image: CIImage, degrees: Double) -> CIImage {
        guard abs(degrees) > 0.001 else { return image }

        let radians = degrees * .pi / 180
        let scale = Self.straighteningScale(
            width: image.extent.width,
            height: image.extent.height,
            radians: radians
        )
        let center = CGPoint(x: image.extent.midX, y: image.extent.midY)
        let transform = CGAffineTransform(translationX: center.x, y: center.y)
            .rotated(by: radians)
            .scaledBy(x: scale, y: scale)
            .translatedBy(x: -center.x, y: -center.y)
        return image.transformed(by: transform).cropped(to: image.extent)
    }

    static func straighteningScale(width: CGFloat, height: CGFloat, radians: Double) -> CGFloat {
        let sine = abs(sin(radians))
        let cosine = abs(cos(radians))
        let horizontalCoverage = cosine + (height / width) * sine
        let verticalCoverage = cosine + (width / height) * sine
        return max(horizontalCoverage, verticalCoverage)
    }

    static func cropRect(
        in extent: CGRect,
        aspect: CropAspect,
        customRatio: Double = 1,
        zoom: Double,
        offsetX: Double,
        offsetY: Double
    ) -> CGRect {
        let sourceRatio = extent.width / extent.height
        let targetRatio: CGFloat
        switch aspect {
        case .original:
            targetRatio = sourceRatio
        case .freeform:
            targetRatio = CGFloat(max(0.05, customRatio))
        default:
            targetRatio = CGFloat(aspect.ratio ?? Double(sourceRatio))
        }
        var width = extent.width
        var height = extent.height

        if sourceRatio > targetRatio {
            width = height * targetRatio
        } else {
            height = width / targetRatio
        }

        let safeZoom = CGFloat(min(10, max(1, zoom)))
        width /= safeZoom
        height /= safeZoom
        let horizontalTravel = max(0, extent.width - width) / 2
        let verticalTravel = max(0, extent.height - height) / 2
        let centerX = extent.midX + horizontalTravel * CGFloat(min(1, max(-1, offsetX)))
        let centerY = extent.midY - verticalTravel * CGFloat(min(1, max(-1, offsetY)))

        return CGRect(
            x: centerX - width / 2,
            y: centerY - height / 2,
            width: width,
            height: height
        ).integral
    }

    static func cropRect(in extent: CGRect, settings: DevelopSettings) -> CGRect {
        cropRect(
            in: extent,
            aspect: settings.cropAspect,
            customRatio: settings.cropCustomRatio,
            zoom: settings.cropZoom,
            offsetX: settings.cropOffsetX,
            offsetY: settings.cropOffsetY
        )
    }

    /// `region`은 왼쪽 위가 원점이고 `crop`과 `extent`는 왼쪽 아래가 원점입니다.
    static func region(
        _ region: NormalizedRegion,
        afterCropping crop: CGRect,
        from extent: CGRect
    ) -> NormalizedRegion? {
        let visible = CGRect(
            x: extent.minX + region.x * extent.width,
            y: extent.minY + (1 - region.y - region.height) * extent.height,
            width: region.width * extent.width,
            height: region.height * extent.height
        ).intersection(crop)
        guard !visible.isEmpty else { return nil }
        return NormalizedRegion(
            x: (visible.minX - crop.minX) / crop.width,
            y: (crop.maxY - visible.maxY) / crop.height,
            width: visible.width / crop.width,
            height: visible.height / crop.height
        )
    }

    private static func applyCrop(
        to image: CIImage,
        aspect: CropAspect,
        customRatio: Double,
        zoom: Double,
        offsetX: Double,
        offsetY: Double
    ) -> CIImage {
        let rect = cropRect(
            in: image.extent,
            aspect: aspect,
            customRatio: customRatio,
            zoom: zoom,
            offsetX: offsetX,
            offsetY: offsetY
        )
        return image.cropped(to: rect).transformed(
            by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY)
        )
    }
}
