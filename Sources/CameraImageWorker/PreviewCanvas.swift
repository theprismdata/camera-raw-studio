import AppKit
import SwiftUI

/// 편집본과 나란히 또는 번갈아 보는 기준 사진
enum PhotoComparison: Equatable {
    case original
    case beforeAI(turn: UUID, settings: DevelopSettings, sideBySide: Bool)

    /// 기준 사진에 쓸 설정. 원본은 크롭하지 않고 보여줍니다.
    var referenceSettings: DevelopSettings? {
        if case .beforeAI(_, let settings, _) = self { settings } else { nil }
    }

    var isSideBySide: Bool {
        if case .beforeAI(_, _, false) = self { false } else { true }
    }
}

struct PreviewCanvas: View {
    let image: NSImage?
    let originalImage: NSImage?
    let comparison: PhotoComparison?
    let isLoadingOriginal: Bool
    let error: String?
    let hasSelection: Bool
    let isCropping: Bool
    let zoom: Double
    let showsThirds: Bool
    @Binding var settings: DevelopSettings
    @Binding var isSelectingFaceRegion: Bool
    let isPickingColor: Bool
    /// 크롭 전 사진 기준 0...1 좌표(왼쪽 위 원점)를 전달합니다.
    let onPickColor: (CGPoint) -> Void

    @State private var pan = CGSize.zero
    @State private var panInitialOffset: CGSize?
    @State private var dragStart: CGPoint?
    @State private var cropDraftRect: CGRect?
    @State private var cropMoveInitialRect: CGRect?
    @State private var faceDraftRect: CGRect?

    var body: some View {
        ZStack {
            StudioTheme.canvas
            if let image {
                if let comparison, comparison.isSideBySide {
                    let isOriginal = comparison == .original
                    HStack(spacing: 1) {
                        comparisonPane(
                            image: originalImage, title: localized(isOriginal ? "원본" : "AI 수정 전"),
                            crop: comparison.referenceSettings
                        )
                        comparisonPane(
                            image: image, title: localized(isOriginal ? "편집본" : "AI 수정 후"), crop: settings
                        )
                    }
                } else if let before = comparison?.referenceSettings {
                    // 준비되는 동안에는 편집본을 그대로 보여줍니다.
                    interactivePreview(originalImage ?? image, crop: originalImage == nil ? settings : before)
                        .overlay(alignment: .topLeading) {
                            if originalImage != nil {
                                badge(localized("AI 수정 전"))
                            } else if isLoadingOriginal {
                                ProgressView().controlSize(.small).padding(14)
                            }
                        }
                } else {
                    interactivePreview(image, crop: isCropping ? nil : settings)
                }
            } else if let error {
                ContentUnavailableView(
                    localized("미리보기를 표시할 수 없습니다"),
                    systemImage: "exclamationmark.triangle",
                    description: Text(error)
                )
            } else if hasSelection {
                VStack(spacing: 12) {
                    ProgressView()
                    Text(localized("RAW 미리보기를 만드는 중…"))
                }
            } else {
                ContentUnavailableView(
                    localized("사진을 선택하세요"),
                    systemImage: "photo",
                    description: Text(localized("왼쪽 갤러리에서 RAW 사진을 선택하면 보정 결과가 표시됩니다."))
                )
            }
        }
        .clipped()
        .onChange(of: zoom) {
            if zoom <= 1.001 { pan = .zero }
        }
    }

    private func comparisonPane(image: NSImage?, title: String, crop: DevelopSettings?) -> some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                Color.black
                if let image {
                    let layout = layout(for: image.size, in: geometry.size, crop: crop, zoom: 1, pan: .zero)
                    photo(image, layout: layout)
                    thirdsOverlay(in: layout.visible)
                } else if isLoadingOriginal {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                badge(title)
            }
        }
    }

    private func badge(_ title: String) -> some View {
        Text(title)
            .font(.caption.bold())
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.black.opacity(0.72), in: Capsule())
            .padding(14)
    }

    private func interactivePreview(_ image: NSImage, crop: DevelopSettings?) -> some View {
        GeometryReader { geometry in
            let layout = layout(for: image.size, in: geometry.size, crop: crop, zoom: zoom, pan: pan)
            ZStack(alignment: .topLeading) {
                photo(image, layout: layout)
                if isCropping {
                    cropOverlay(in: layout.image, imageSize: image.size)
                        .help(localized("박스 안을 드래그하면 이동하고, 바깥을 드래그하면 새 영역을 지정합니다"))
                } else {
                    thirdsOverlay(in: layout.visible)
                }
                faceRegionOverlay(in: layout.image)
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .contentShape(Rectangle())
            .pointerStyle(isPickingColor ? .rectSelection : .default)
            .onTapGesture { location in
                guard isPickingColor, layout.visible.contains(location) else { return }
                onPickColor(CGPoint(
                    x: (location.x - layout.image.minX) / layout.image.width,
                    y: (location.y - layout.image.minY) / layout.image.height
                ))
            }
            .gesture(dragGesture(layout: layout, imageSize: image.size, viewport: geometry.size))
        }
    }

    // MARK: - Layout

    /// `image`는 사진 전체가 놓이는 위치, `visible`은 크롭 후 실제로 보이는 영역입니다.
    private struct PhotoLayout {
        let image: CGRect
        let visible: CGRect
    }

    private func layout(
        for imageSize: CGSize,
        in available: CGSize,
        crop cropSettings: DevelopSettings?,
        zoom: Double,
        pan: CGSize
    ) -> PhotoLayout {
        let full = CGRect(origin: .zero, size: imageSize)
        let crop = cropSettings.map { displayedCropRect($0, in: full, imageSize: imageSize) } ?? full
        let padding: CGFloat = 20
        let scale = min(
            max(1, available.width - padding * 2) / crop.width,
            max(1, available.height - padding * 2) / crop.height
        ) * CGFloat(zoom)
        let size = CGSize(width: crop.width * scale, height: crop.height * scale)
        let visible = CGRect(
            x: (available.width - size.width) / 2 + pan.width,
            y: (available.height - size.height) / 2 + pan.height,
            width: size.width,
            height: size.height
        )
        return PhotoLayout(
            image: CGRect(
                x: visible.minX - crop.minX * scale,
                y: visible.minY - crop.minY * scale,
                width: imageSize.width * scale,
                height: imageSize.height * scale
            ),
            visible: visible
        )
    }

    private func photo(_ image: NSImage, layout: PhotoLayout) -> some View {
        Image(nsImage: image)
            .resizable()
            .frame(width: layout.image.width, height: layout.image.height)
            .position(x: layout.image.midX, y: layout.image.midY)
            .mask {
                Rectangle()
                    .frame(width: layout.visible.width, height: layout.visible.height)
                    .position(x: layout.visible.midX, y: layout.visible.midY)
            }
    }

    // MARK: - Overlays

    private func thirdsPath(in rect: CGRect) -> Path {
        Path { path in
            for step in 1...2 {
                let x = rect.minX + rect.width * CGFloat(step) / 3
                let y = rect.minY + rect.height * CGFloat(step) / 3
                path.move(to: CGPoint(x: x, y: rect.minY))
                path.addLine(to: CGPoint(x: x, y: rect.maxY))
                path.move(to: CGPoint(x: rect.minX, y: y))
                path.addLine(to: CGPoint(x: rect.maxX, y: y))
            }
        }
    }

    /// 구도 확인용 선. 저장되는 사진에는 들어가지 않습니다.
    @ViewBuilder
    private func thirdsOverlay(in rect: CGRect) -> some View {
        if showsThirds {
            thirdsPath(in: rect)
                .stroke(.white.opacity(0.85), lineWidth: 1)
                .shadow(color: .black.opacity(0.75), radius: 1)
                .allowsHitTesting(false)
        }
    }

    private func cropOverlay(in imageRect: CGRect, imageSize: CGSize) -> some View {
        let bounds = CGRect(origin: .zero, size: imageRect.size)
        let selection = cropDraftRect ?? displayedCropRect(settings, in: bounds, imageSize: imageSize)
        return ZStack(alignment: .topLeading) {
            Path { path in
                path.addRect(bounds)
                path.addRect(selection)
            }
            .fill(.black.opacity(0.55), style: FillStyle(eoFill: true))

            thirdsPath(in: selection)
                .stroke(.white.opacity(0.35), lineWidth: 1)

            Path(selection)
                .stroke(.white, lineWidth: 2)
        }
        .frame(width: imageRect.width, height: imageRect.height)
        .position(x: imageRect.midX, y: imageRect.midY)
    }

    @ViewBuilder
    private func faceRegionOverlay(in imageRect: CGRect) -> some View {
        let region = faceDraftRect ?? settings.faceRegion.map {
            CGRect(
                x: $0.x * imageRect.width,
                y: $0.y * imageRect.height,
                width: $0.width * imageRect.width,
                height: $0.height * imageRect.height
            )
        }
        if let region, settings.faceRestorationStrength != .off {
            ZStack(alignment: .topLeading) {
                Rectangle()
                    .stroke(.yellow, style: StrokeStyle(lineWidth: 2, dash: [6, 3]))
                    .background(.yellow.opacity(0.08))
                    .frame(width: region.width, height: region.height)
                    .offset(x: region.minX, y: region.minY)
                Text(localized("얼굴"))
                    .font(.caption2.bold())
                    .foregroundStyle(.black)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(.yellow)
                    .offset(x: region.minX, y: max(0, region.minY - 18))
            }
            .frame(width: imageRect.width, height: imageRect.height, alignment: .topLeading)
            .position(x: imageRect.midX, y: imageRect.midY)
            .allowsHitTesting(false)
        }
    }

    // MARK: - Gestures

    private func dragGesture(layout: PhotoLayout, imageSize: CGSize, viewport: CGSize) -> some Gesture {
        let imageRect = layout.image
        let bounds = CGRect(origin: .zero, size: imageRect.size)
        return DragGesture(minimumDistance: 3, coordinateSpace: .local)
            .onChanged { value in
                let start = localPoint(value.startLocation, in: imageRect)
                let point = localPoint(value.location, in: imageRect)
                if isSelectingFaceRegion {
                    faceDraftRect = standardizedRect(from: start, to: point)
                } else if isCropping {
                    updateCropDraft(from: start, to: point, bounds: bounds, imageSize: imageSize)
                } else if zoom > 1 {
                    let initial = panInitialOffset ?? pan
                    panInitialOffset = initial
                    let limitX = max(0, (layout.visible.width - viewport.width) / 2 + 24)
                    let limitY = max(0, (layout.visible.height - viewport.height) / 2 + 24)
                    pan = CGSize(
                        width: min(limitX, max(-limitX, initial.width + value.translation.width)),
                        height: min(limitY, max(-limitY, initial.height + value.translation.height))
                    )
                }
            }
            .onEnded { _ in
                if let rect = faceDraftRect, rect.width >= 20, rect.height >= 20 {
                    settings.faceRegion = NormalizedRegion(
                        x: rect.minX / bounds.width,
                        y: rect.minY / bounds.height,
                        width: rect.width / bounds.width,
                        height: rect.height / bounds.height
                    )
                    isSelectingFaceRegion = false
                }
                if let rect = cropDraftRect, rect.width >= 20, rect.height >= 20 {
                    applyDraggedCrop(rect, imageRect: bounds, imageSize: imageSize)
                }
                panInitialOffset = nil
                dragStart = nil
                faceDraftRect = nil
                cropDraftRect = nil
                cropMoveInitialRect = nil
            }
    }

    private func updateCropDraft(from start: CGPoint, to point: CGPoint, bounds: CGRect, imageSize: CGSize) {
        if dragStart == nil {
            dragStart = start
            let current = displayedCropRect(settings, in: bounds, imageSize: imageSize)
            if settings.isCropAdjusted, current.contains(start) {
                cropMoveInitialRect = current
            }
        }
        if let initial = cropMoveInitialRect {
            cropDraftRect = CGRect(
                x: min(bounds.maxX - initial.width, max(bounds.minX, initial.minX + point.x - start.x)),
                y: min(bounds.maxY - initial.height, max(bounds.minY, initial.minY + point.y - start.y)),
                width: initial.width,
                height: initial.height
            )
        } else {
            cropDraftRect = standardizedRect(from: start, to: point)
        }
    }

    // MARK: - Geometry

    private func displayedCropRect(_ settings: DevelopSettings, in imageRect: CGRect, imageSize: CGSize) -> CGRect {
        let crop = settings.normalizedCrop(imageSize: imageSize)
        return CGRect(
            x: imageRect.minX + crop.minX * imageRect.width, y: imageRect.minY + crop.minY * imageRect.height,
            width: crop.width * imageRect.width, height: crop.height * imageRect.height
        )
    }

    private func applyDraggedCrop(_ rect: CGRect, imageRect: CGRect, imageSize: CGSize) {
        settings.setCrop(
            CGRect(
                x: rect.minX / imageRect.width, y: rect.minY / imageRect.height,
                width: rect.width / imageRect.width, height: rect.height / imageRect.height
            ),
            imageSize: imageSize
        )
    }

    private func localPoint(_ point: CGPoint, in rect: CGRect) -> CGPoint {
        CGPoint(
            x: min(rect.maxX, max(rect.minX, point.x)) - rect.minX,
            y: min(rect.maxY, max(rect.minY, point.y)) - rect.minY
        )
    }

    private func standardizedRect(from start: CGPoint, to end: CGPoint) -> CGRect {
        CGRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: abs(end.x - start.x),
            height: abs(end.y - start.y)
        )
    }
}
