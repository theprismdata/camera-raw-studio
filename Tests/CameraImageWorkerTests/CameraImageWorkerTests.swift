import CoreImage
import Foundation
import Testing
@testable import CameraImageWorker

@Test("JPEG 출력 이름은 원본 파일명을 유지한다")
func outputNamePreservesSourceStem() {
    // Given
    let source = URL(fileURLWithPath: "/input/DSC00042.ARW")
    let destination = URL(fileURLWithPath: "/output")

    // When
    let output = RawProcessor.outputURL(for: source, in: destination)

    // Then
    #expect(output.path == "/output/DSC00042.jpg")
}

@Test("사용자 렌즈는 입력한 광학 값을 보존한다")
func customLensPreservesOpticalValues() {
    // Given
    let focalLength = 23.0
    let aperture = 1.4
    let correction = 0.08

    // When
    let lens = LensProfile.custom(
        focalLength: focalLength,
        aperture: aperture,
        correction: correction
    )

    // Then
    #expect(lens.focalLength == focalLength)
    #expect(lens.aperture == aperture)
    #expect(lens.distortionCorrection == correction)
}

@Test("사진 폴더는 지원 파일을 하위 폴더까지 찾는다")
func photoFolderFindsSupportedFilesRecursively() throws {
    // Given
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    let nested = root.appendingPathComponent("nested", isDirectory: true)
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try Data().write(to: root.appendingPathComponent("first.ARW"))
    try Data().write(to: nested.appendingPathComponent("second.jpg"))
    try Data().write(to: root.appendingPathComponent("ignore.mp4"))

    // When
    let files = try PhotoDiscovery.files(in: root)

    // Then
    #expect(files.map(\.lastPathComponent).sorted() == ["first.ARW", "second.jpg"])
}

@Test("화이트밸런스 조정 대상은 RAW 파일뿐이다")
func whiteBalanceOnlySupportsRawFiles() {
    // Given
    let raw = URL(fileURLWithPath: "/input/photo.ARW")
    let jpeg = URL(fileURLWithPath: "/input/photo.jpg")

    // When
    let rawSupportsWhiteBalance = PhotoDiscovery.isRaw(raw)
    let jpegSupportsWhiteBalance = PhotoDiscovery.isRaw(jpeg)

    // Then
    #expect(rawSupportsWhiteBalance)
    #expect(!jpegSupportsWhiteBalance)
}

@Test("수평 회전은 검은 모서리를 피하도록 이미지를 확대한다")
func straighteningScaleCoversRotatedCorners() {
    // Given
    let width = 6_000.0
    let height = 4_000.0

    // When
    let unchanged = RawProcessor.straighteningScale(width: width, height: height, radians: 0)
    let rotated = RawProcessor.straighteningScale(width: width, height: height, radians: 5 * .pi / 180)

    // Then
    #expect(unchanged == 1)
    #expect(rotated > 1)
}

@Test("크롭 비율과 위치를 이미지 범위 안에서 계산한다")
func cropRectUsesAspectZoomAndPosition() {
    let extent = CGRect(x: 0, y: 0, width: 6_000, height: 4_000)

    let centered = RawProcessor.cropRect(
        in: extent,
        aspect: .square,
        zoom: 1,
        offsetX: 0,
        offsetY: 0
    )
    let moved = RawProcessor.cropRect(
        in: extent,
        aspect: .square,
        zoom: 2,
        offsetX: 1,
        offsetY: 1
    )

    #expect(centered.width == centered.height)
    #expect(centered == CGRect(x: 1_000, y: 0, width: 4_000, height: 4_000))
    #expect(moved.width == 2_000)
    #expect(moved.maxX == extent.maxX)
    #expect(moved.minY == extent.minY)
}

@Test("기존 편집 파일에는 기본 크롭 값이 적용된다")
func oldSettingsDecodeWithDefaultCrop() throws {
    let json = """
    {
      "exposure": 0,
      "contrast": 1.05,
      "saturation": 1,
      "whiteBalanceTemperatureShift": 0,
      "whiteBalanceTint": 0,
      "aiDenoiseStrength": "off",
      "rotationDegrees": 0,
      "jpegQuality": 0.92,
      "lens": {
        "id": "sony-e-11-f1.8",
        "name": "Sony E 11mm F1.8",
        "focalLength": 11,
        "aperture": 1.8,
        "distortionCorrection": 0.1
      }
    }
    """

    let settings = try JSONDecoder().decode(DevelopSettings.self, from: Data(json.utf8))

    #expect(settings.cropAspect == .original)
    #expect(!settings.cinematicPortrait)
    #expect(settings.cropCustomRatio == 1)
    #expect(settings.cropZoom == 1)
    #expect(settings.cropOffsetX == 0)
    #expect(settings.cropOffsetY == 0)
    #expect(settings.shakeCorrectionStrength == .off)
    #expect(settings.faceRestorationStrength == .off)
    #expect(settings.faceRegion == nil)
    #expect(settings.highlights == 0)
    #expect(settings.shadows == 0)
    #expect(settings.whites == 0)
    #expect(settings.blacks == 0)
    #expect(settings.vignetteAmount == 0)
    #expect(settings.grainAmount == 0)
    #expect(settings.perspectiveVertical == 0)
    #expect(settings.perspectiveHorizontal == 0)
}

@Test("편집 내용은 사진 폴더에서 다시 복원된다")
func savedEditsRoundTripInPhotoFolder() throws {
    // Given
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let document = SavedEditDocument(
        editMode: .individual,
        globalSettings: .defaultSettings,
        settingsByRelativePath: ["photo.ARW": .defaultSettings],
        selectedRelativePaths: ["photo.ARW"],
        previewedRelativePath: "photo.ARW"
    )

    // When
    try EditStore.save(document, in: folder)
    let restored = try EditStore.load(from: folder)

    // Then
    #expect(restored == document)
}

@Test("현재 사진 저장은 기존 편집본을 덮어쓰지 않는다")
func editedOutputChoosesANewNameWhenFileExists() throws {
    // Given
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try Data().write(to: folder.appendingPathComponent("photo_edit.jpg"))
    let source = folder.appendingPathComponent("photo.ARW")

    // When
    let output = RawProcessor.availableEditedOutputURL(for: source, in: folder)

    // Then
    #expect(output.lastPathComponent == "photo_edit_2.jpg")
}

@Test("일괄 변환은 같은 이름의 원본 JPEG를 덮어쓰지 않는다")
func batchOutputNeverOverwritesExistingFile() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = folder.appendingPathComponent("DSC1.jpg")

    #expect(RawProcessor.availableOutputURL(for: source, in: folder).lastPathComponent == "DSC1.jpg")
    try Data("original".utf8).write(to: source)
    #expect(RawProcessor.availableOutputURL(for: source, in: folder).lastPathComponent == "DSC1_edit.jpg")
}

@Test("실행 취소와 다시 실행은 사진별로 동작한다")
func editHistoryIsIndependentPerPhoto() {
    let first = EditHistory.Key(folder: nil, source: URL(fileURLWithPath: "/a.arw"))
    let second = EditHistory.Key(folder: nil, source: URL(fileURLWithPath: "/b.arw"))
    let original = DevelopSettings.defaultSettings
    var edited = original
    edited.exposure = 1
    var history = EditHistory()
    history.record(original, for: first)
    history.record(original, for: second)

    // 아직 기록되지 않은 편집도 취소할 수 있어야 합니다.
    #expect(history.canUndo(first, current: edited))
    #expect(!history.canUndo(second, current: original))
    #expect(history.undo(first, current: edited) == original)
    #expect(history.redo(first, current: original) == edited)
    #expect(history.redo(first, current: edited) == nil)
}

@Test("편집 설정 붙여넣기는 구도와 저장 품질을 유지한다")
func pastingKeepsComposition() {
    var copied = DevelopSettings.defaultSettings
    copied.exposure = 0.7
    copied.cropZoom = 3
    copied.rotationDegrees = 5
    var target = DevelopSettings.defaultSettings
    target.cropAspect = .square
    target.jpegQuality = 0.8

    let result = target.pastingAdjustments(from: copied)
    #expect(result.exposure == 0.7)
    #expect(result.cropZoom == 1)
    #expect(result.rotationDegrees == 0)
    #expect(result.cropAspect == .square)
    #expect(result.jpegQuality == 0.8)
}

@Test("필터는 구도를 유지하며 다시 적용해도 결과가 같다")
func filtersAreIdempotentAndKeepComposition() {
    var settings = DevelopSettings.defaultSettings
    settings.cropZoom = 2
    for filter in AutomaticFilter.allCases {
        let once = settings.applying(filter)
        #expect(once.applying(filter) == once)
        #expect(once.cropZoom == 2)
    }
}

@Test("Cinematic Portrait는 피부색보다 다른 색을 더 차분하게 만들고 저장된다")
func cinematicPortraitMutesNonSkinColors() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cinematic-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let extent = CGRect(x: 0, y: 0, width: 64, height: 64)
    var settings = DevelopSettings.defaultSettings
    settings.cinematicPortrait = true
    let restored = try JSONDecoder().decode(DevelopSettings.self, from: JSONEncoder().encode(settings))
    #expect(restored.cinematicPortrait)

    func saturationRatio(_ color: CIColor, name: String) async throws -> Double {
        let url = folder.appendingPathComponent(name)
        try CIContext().writeJPEGRepresentation(
            of: CIImage(color: color).cropped(to: extent), to: url,
            colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!
        )
        let processor = RawProcessor()
        func chroma(_ settings: DevelopSettings) async throws -> Double {
            let pixel = try await processor.sampleColor(
                source: url, settings: settings, at: CGPoint(x: 0.5, y: 0.5)
            )
            return max(pixel.red, pixel.green, pixel.blue) - min(pixel.red, pixel.green, pixel.blue)
        }
        return try await chroma(settings) / chroma(.defaultSettings)
    }
    let skin = try await saturationRatio(CIColor(red: 0.8, green: 0.6, blue: 0.48), name: "skin.jpg")
    let blue = try await saturationRatio(CIColor(red: 0.3, green: 0.45, blue: 0.8), name: "blue.jpg")
    #expect(skin > 1)
    #expect(blue < 0.9)
}

@Test("파일 목록은 형식과 이름으로 걸러진다")
func photoListFiltersByFormatAndName() {
    let items = ["DSC1.ARW", "DSC1.JPG", "DSC2.JPG"].map {
        let url = URL(fileURLWithPath: "/photos/\($0)")
        return BatchItem(id: url, source: url)
    }
    #expect(PhotoListFilter.visibleItems(items, filter: .raw, search: "").map(\.displayName) == ["DSC1.ARW"])
    #expect(PhotoListFilter.visibleItems(items, filter: .jpeg, search: "dsc2").map(\.displayName) == ["DSC2.JPG"])
}

@Test("얼굴 영역은 크롭한 사진의 좌표로 변환된다")
func faceRegionFollowsCrop() throws {
    let extent = CGRect(x: 0, y: 0, width: 1_000, height: 1_000)
    // 왼쪽 위 사분면만 남기는 크롭 (Core Image 좌표는 아래가 원점)
    let crop = CGRect(x: 0, y: 500, width: 500, height: 500)
    let face = NormalizedRegion(x: 0.1, y: 0.2, width: 0.2, height: 0.1)

    let converted = try #require(RawProcessor.region(face, afterCropping: crop, from: extent))
    #expect(abs(converted.x - 0.2) < 0.0001)
    #expect(abs(converted.y - 0.4) < 0.0001)
    #expect(abs(converted.width - 0.4) < 0.0001)
    #expect(abs(converted.height - 0.2) < 0.0001)

    let outside = NormalizedRegion(x: 0.7, y: 0.7, width: 0.1, height: 0.1)
    #expect(RawProcessor.region(outside, afterCropping: crop, from: extent) == nil)
}

@Test("렌즈 왜곡 보정은 사진 바깥 픽셀을 늘려 채우지 않는다", arguments: [
    CGSize(width: 600, height: 400), CGSize(width: 400, height: 600), CGSize(width: 400, height: 400)
])
func lensCorrectionDoesNotSmearEdges(size: CGSize) {
    // 바깥쪽 1픽셀만 흰색이고 안쪽은 검은 사진: 끝줄을 늘려 채우면 흰 띠가 두꺼워집니다.
    let extent = CGRect(origin: .zero, size: size)
    let image = CIImage(color: .black).cropped(to: extent.insetBy(dx: 1, dy: 1))
        .composited(over: CIImage(color: .white).cropped(to: extent))
    let width = Int(size.width)
    let height = Int(size.height)

    for strength in [0.07, 0.11, 0.2] {
        let corrected = RawProcessor.applyLensCorrection(to: image, strength: strength)
        #expect(corrected.extent == extent)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        CIContext().render(
            corrected, toBitmap: &pixels, rowBytes: width * 4, bounds: extent,
            format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB()
        )
        let smeared = (4..<(height - 4)).contains { y in
            (4..<(width - 4)).contains { x in pixels[(y * width + x) * 4] > 64 }
        }
        #expect(!smeared)
    }
}

private func transformed(
    _ color: SIMD3<Double>,
    mixer: ColorMixer = ColorMixer(),
    points: [PointColor] = [],
    grading: ColorGrading = ColorGrading()
) -> SIMD3<Double> {
    ColorTransform(mixer: mixer, pointColors: points, grading: grading).apply(color)
}

private func distance(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
    let d = a - b
    return (d * d).sum().squareRoot()
}

@Test("색상 혼합은 고른 색만 바꾸고 회색은 건드리지 않는다")
func colorMixerTargetsOneColor() {
    var mixer = ColorMixer()
    #expect(mixer.isNeutral)
    mixer[.blue].saturation = -1
    let blue = SIMD3(0.2, 0.4, 0.8)
    let red = SIMD3(0.8, 0.2, 0.2)
    let gray = SIMD3(0.5, 0.5, 0.5)

    let changed = transformed(blue, mixer: mixer)
    #expect(changed.max() - changed.min() < 0.05)
    #expect(distance(transformed(red, mixer: mixer), red) < 0.001)
    #expect(distance(transformed(gray, mixer: mixer), gray) < 0.001)

    mixer[.blue].saturation = 0
    #expect(mixer.isNeutral)
}

@Test("포인트 색상은 고른 색과 비슷한 색에만 적용된다")
func pointColorAffectsOnlySimilarColors() {
    var point = PointColor(red: 0.8, green: 0.2, blue: 0.2)
    point.adjustment.hue = 1
    let similar = SIMD3(0.78, 0.22, 0.2)
    let other = SIMD3(0.2, 0.7, 0.3)
    #expect(distance(transformed(similar, points: [point]), similar) > 0.2)
    #expect(distance(transformed(other, points: [point]), other) < 0.001)
}

@Test("색 보정은 지정한 밝기 영역에만 색을 더한다")
func colorGradingTargetsTonalZone() {
    var grading = ColorGrading()
    grading.shadows = ColorGrade(hue: 220.0 / 360, saturation: 1)
    let dark = transformed(SIMD3(0.15, 0.15, 0.15), grading: grading)
    let bright = SIMD3(0.9, 0.9, 0.9)
    #expect(dark.z > dark.x + 0.1)
    #expect(distance(transformed(bright, grading: grading), bright) < 0.001)
    #expect(distance(transformed(.zero, grading: grading), .zero) < 0.001)
}

@Test("색상표는 조절값이 작을 때 원래 색을 유지한다")
func colorCubeStaysNearIdentity() {
    var mixer = ColorMixer()
    mixer[.red].hue = 1e-9
    let dimension = 5
    let data = ColorTransform(mixer: mixer, pointColors: [], grading: ColorGrading()).cubeData(dimension: dimension)
    let values = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    #expect(values.count == dimension * dimension * dimension * 4)
    for index in 0..<(dimension * dimension * dimension) {
        let expected = [index % 5, index / 5 % 5, index / 25].map { Float($0) / 4 }
        for channel in 0..<3 { #expect(abs(values[index * 4 + channel] - expected[channel]) < 0.0001) }
        #expect(values[index * 4 + 3] == 1)
    }
}

@Test("JPEG 색온도를 올리면 따뜻해지고 색조를 올리면 자홍색이 된다")
func whiteBalanceDirectionForJPEG() {
    func render(_ settings: DevelopSettings) -> SIMD3<Double> {
        let extent = CGRect(x: 0, y: 0, width: 4, height: 4)
        let gray = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)).cropped(to: extent)
        var pixel = [UInt8](repeating: 0, count: 4)
        CIContext().render(
            RawProcessor.applyWhiteBalance(to: gray, settings: settings), toBitmap: &pixel, rowBytes: 4,
            bounds: CGRect(x: 1, y: 1, width: 1, height: 1), format: .RGBA8,
            colorSpace: CGColorSpace(name: CGColorSpace.sRGB)
        )
        return SIMD3(Double(pixel[0]), Double(pixel[1]), Double(pixel[2]))
    }
    var warm = DevelopSettings.defaultSettings
    warm.whiteBalanceTemperatureShift = 2_000
    var cool = DevelopSettings.defaultSettings
    cool.whiteBalanceTemperatureShift = -2_000
    var magenta = DevelopSettings.defaultSettings
    magenta.whiteBalanceTint = 60
    let warmed = render(warm), cooled = render(cool), tinted = render(magenta)
    #expect(warmed.x > warmed.z + 10, "\(warmed)")
    #expect(cooled.z > cooled.x + 10, "\(cooled)")
    #expect(tinted.y + 5 < min(tinted.x, tinted.z), "\(tinted)")
}

@Test("새 색상 설정은 저장 후 그대로 복원된다")
func colorSettingsRoundTrip() throws {
    var settings = DevelopSettings.defaultSettings
    settings.vibrance = 0.4
    settings.colorMixer[.aqua].hue = -0.3
    var point = PointColor(red: 0.1, green: 0.2, blue: 0.3)
    point.adjustment.luminance = 0.5
    settings.pointColors = [point]
    settings.colorGrading.highlights = ColorGrade(hue: 0.1, saturation: 0.2, luminance: 0.3)
    let data = try JSONEncoder().encode(settings)
    #expect(try JSONDecoder().decode(DevelopSettings.self, from: data) == settings)
}

@Test("스포이트는 사진의 실제 색을 읽는다")
func sampledColorMatchesPhoto() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("sample-\(UUID()).jpg")
    defer { try? FileManager.default.removeItem(at: url) }
    let sRGB = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let color = try #require(CIColor(red: 0.7, green: 0.3, blue: 0.2, colorSpace: sRGB))
    try CIContext().writeJPEGRepresentation(
        of: CIImage(color: color).cropped(to: CGRect(x: 0, y: 0, width: 400, height: 300)), to: url, colorSpace: sRGB)
    var settings = DevelopSettings.defaultSettings
    settings.contrast = 1
    let p = try await RawProcessor().sampleColor(source: url, settings: settings, at: CGPoint(x: 0.5, y: 0.5))
    #expect(abs(p.red - 0.7) < 0.03 && abs(p.green - 0.3) < 0.03 && abs(p.blue - 0.2) < 0.03, "\(p)")
}

@Test("공통 편집을 쓴 적 없는 폴더는 개별 설정으로 열린다")
func restoredEditModeKeepsOnlyUsedSharedEdits() {
    func mode(_ saved: EditApplicationMode, exposure: Double) -> EditApplicationMode {
        var settings = DevelopSettings.defaultSettings
        settings.exposure = exposure
        return SavedEditDocument(
            editMode: saved, globalSettings: settings, settingsByRelativePath: [:],
            selectedRelativePaths: [], previewedRelativePath: nil
        ).restoredEditMode
    }
    #expect(EditApplicationMode.defaultMode == .individual)
    #expect(mode(.allFiles, exposure: 0) == .individual)
    #expect(mode(.allFiles, exposure: 0.5) == .allFiles)
    #expect(mode(.individual, exposure: 0.5) == .individual)
}
