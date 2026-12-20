import SwiftUI

enum PanelTool: String, CaseIterable, Identifiable {
    case edit
    case ai
    case filters
    case crop
    case info
    case preferences

    var id: Self { self }

    var title: String {
        switch self {
        case .edit: localized("편집")
        case .ai: localized("AI 편집")
        case .filters: localized("사진 스타일")
        case .crop: localized("크롭 및 회전")
        case .info: localized("사진 정보")
        case .preferences: localized("환경설정")
        }
    }

    /// 아이콘 아래에 붙는 짧은 이름
    var shortTitle: String {
        self == .crop ? localized("크롭") : title
    }

    var symbol: String {
        switch self {
        case .edit: "slider.horizontal.3"
        case .ai: "sparkles"
        case .filters: "camera.filters"
        case .crop: "crop.rotate"
        case .info: "info.circle"
        case .preferences: "gearshape"
        }
    }
}

struct ToolRail: View {
    @Binding var tool: PanelTool?

    var body: some View {
        VStack(spacing: 12) {
            ForEach([PanelTool.edit, .ai, .filters, .crop]) { button($0) }
            Spacer()
            ForEach([PanelTool.info, .preferences]) { button($0) }
        }
        .padding(.vertical, 12)
        .frame(width: 68)
        .background(StudioTheme.panel)
    }

    private func button(_ item: PanelTool) -> some View {
        let isActive = tool == item
        return Button {
            tool = isActive ? nil : item
        } label: {
            VStack(spacing: 4) {
                Image(systemName: item.symbol).font(.system(size: 17)).frame(height: 20)
                Text(item.shortTitle)
                    .font(.system(size: 10))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .padding(.horizontal, 3)
            .frame(width: 60, height: 48)
            .foregroundStyle(isActive ? Color.black : Color.white)
            .background(isActive ? Color(white: 0.9) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(item.title)
        .accessibilityLabel(item.title)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

struct EditPanel<AIContent: View>: View {
    let tool: PanelTool
    @Binding var settings: DevelopSettings
    @Binding var editMode: EditApplicationMode
    @Binding var appLanguage: AppLanguage
    @Binding var isSelectingFaceRegion: Bool
    @Binding var isPickingColor: Bool
    let histogram: HistogramData
    let metadata: PhotoMetadata?
    let outputFolder: URL?
    let canChooseOutputFolder: Bool
    let onChooseOutputFolder: () -> Void
    let onReset: () -> Void
    let onOpenAI: () -> Void
    let canSave: Bool
    let isSaving: Bool
    let savedFile: URL?
    let onSave: () -> Void
    @ViewBuilder let aiContent: () -> AIContent

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(tool.title).font(.headline)
                Spacer()
                if tool == .edit || tool == .filters || tool == .ai {
                    Button(action: onReset) { Image(systemName: "arrow.counterclockwise") }
                        .buttonStyle(.borderless)
                        .help(localized("설정 초기화"))
                        .accessibilityLabel(localized("설정 초기화"))
                }
            }
            .padding(.horizontal, 18)
            .frame(height: 44)
            StudioDivider()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    switch tool {
                    case .edit: editContent
                    case .ai: aiContent()
                    case .filters: filterContent
                    case .crop: cropContent
                    case .info: infoContent
                    case .preferences: preferencesContent
                    }
                }
            }
            StudioDivider()
            if let savedFile { savedNotice(savedFile) }
            saveButton
        }
        .frame(width: 290)
        .background(StudioTheme.panel)
    }

    private func savedNotice(_ file: URL) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            Text(localizedFormat("%@ 저장 완료", file.lastPathComponent))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            Button(localized("Finder에서 보기")) {
                NSWorkspace.shared.activateFileViewerSelecting([file])
            }
            .buttonStyle(.link)
            .fixedSize()
        }
        .font(.caption)
        .padding(.horizontal, 14)
        .padding(.top, 10)
    }

    /// 어느 메뉴에서든 보이도록 패널 아래에 고정합니다. 창이 비활성일 때도 색이 남도록 직접 그립니다.
    private var saveButton: some View {
        Button(action: onSave) {
            Label(
                localized(isSaving ? "저장 중…" : "현재 사진 저장"), systemImage: "square.and.arrow.down"
            )
            .font(.body.weight(.semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .frame(height: 36)
            .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!canSave)
        .opacity(canSave ? 1 : 0.4)
        .padding(12)
    }

    // MARK: - Edit

    /// 기본 화면에서 프롬프트 입력란으로 바로 가는 칸
    private var aiShortcut: some View {
        Button(action: onOpenAI) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                Text(localized("말로 편집하기"))
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var editContent: some View {
        VStack(spacing: 14) {
            aiShortcut
            HistogramView(data: histogram)
            editModePicker
        }
        .padding(18)
        StudioDivider()

        PanelSection(localized("빛"), initiallyExpanded: true) {
            AdjustmentSlider(
                title: localized("노출"), value: $settings.exposure, range: -2...2,
                display: AdjustmentSlider.decimal
            )
            AdjustmentSlider(
                title: localized("대비"), value: $settings.contrast, range: 0.7...1.4, defaultValue: 1.05,
                display: { AdjustmentSlider.signedInteger(($0 - 1.05) / 0.35 * 100) }
            )
            signed("하이라이트", $settings.highlights)
            signed("섀도", $settings.shadows)
            signed("화이트", $settings.whites)
            signed("블랙", $settings.blacks)
        }

        PanelSection(localized("색상")) {
            ColorControls(settings: $settings, isPickingColor: $isPickingColor)
        }

        PanelSection(
            localized("효과"),
            isActive: abs(settings.vignetteAmount) > 0.001 || settings.grainAmount > 0.001
                || settings.cinematicPortrait
        ) {
            Toggle("Cinematic Portrait", isOn: $settings.cinematicPortrait)
                .help(localized("따뜻한 피부톤과 차분한 영화 색감"))
            PanelGroupLabel(title: localized("비네팅"))
            signed("양", $settings.vignetteAmount)
            unsigned("중심점", $settings.vignetteMidpoint, defaultValue: 0.5)
            unsigned("부드러움", $settings.vignetteFeather, defaultValue: 0.5)
            PanelGroupLabel(title: localized("필름 그레인"))
            unsigned("양", $settings.grainAmount)
            AdjustmentSlider(
                title: localized("크기"), value: $settings.grainSize, range: 0.5...3, defaultValue: 1,
                display: AdjustmentSlider.decimal
            )
            unsigned("거칠기", $settings.grainRoughness, defaultValue: 0.5)
        }

        PanelSection(localized("AI 품질 향상"), isActive: settings.hasActiveAIEnhancement) {
            strengthPicker("로컬 AI 노이즈 제거", selection: $settings.aiDenoiseStrength, title: \.title)
            if settings.aiDenoiseStrength != .off {
                caption("Restormer · 미리보기는 빠른 해상도로 처리하고 JPEG 저장은 원본 크기로 처리합니다.")
            }
            strengthPicker("흔들림 보정", selection: $settings.shakeCorrectionStrength, title: \.title)
            if settings.shakeCorrectionStrength != .off {
                caption("가벼운 손떨림과 미세한 흐림을 로컬에서 복원합니다.")
            }
            strengthPicker("얼굴 복원", selection: $settings.faceRestorationStrength, title: \.title)
            if settings.faceRestorationStrength != .off {
                caption("얼굴을 자동으로 찾아 피부 노이즈와 눈·윤곽 디테일을 보정합니다.")
                HStack {
                    Button(localized(isSelectingFaceRegion ? "얼굴 영역 지정 중" : "얼굴 영역 지정")) {
                        isSelectingFaceRegion.toggle()
                    }
                    .tint(isSelectingFaceRegion ? .accentColor : nil)
                    if settings.faceRegion != nil {
                        Button(localized("자동 찾기")) {
                            settings.faceRegion = nil
                            isSelectingFaceRegion = false
                        }
                    }
                }
            }
        }

        PanelSection(
            localized("광학"),
            isActive: abs(settings.perspectiveVertical) > 0.001 || abs(settings.perspectiveHorizontal) > 0.001
        ) {
            lensControls
            PanelGroupLabel(title: localized("원근 교정"))
            signed("수직", $settings.perspectiveVertical)
            signed("수평", $settings.perspectiveHorizontal)
        }
    }

    private var editModePicker: some View {
        HStack {
            Text(localized("적용 방식"))
            Spacer()
            Picker(localized("적용 방식"), selection: $editMode) {
                ForEach(EditApplicationMode.allCases) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
        }
        .font(.callout)
    }

    @ViewBuilder
    private var lensControls: some View {
        PanelGroupLabel(title: localized("렌즈 프로필"))
        Picker(localized("렌즈"), selection: lensID) {
            ForEach(LensProfile.presets) { Text($0.name).tag($0.id) }
            Text(localized("사용자 지정")).tag("custom")
        }
        .labelsHidden()
        if lensID.wrappedValue == "custom" {
            LabeledContent(localized("초점거리")) {
                TextField("mm", value: customLens(\.focalLength), format: .number).frame(width: 80)
            }
            LabeledContent(localized("최대 조리개")) {
                TextField("F", value: customLens(\.aperture), format: .number).frame(width: 80)
            }
            AdjustmentSlider(
                title: localized("왜곡 보정"), value: customLens(\.distortionCorrection), range: -0.2...0.2,
                display: AdjustmentSlider.decimal
            )
        }
    }

    private var lensID: Binding<String> {
        Binding(
            get: { LensProfile.presets.contains { $0.id == settings.lens.id } ? settings.lens.id : "custom" },
            set: { id in
                settings.lens = LensProfile.presets.first { $0.id == id } ?? .custom(
                    focalLength: settings.lens.focalLength,
                    aperture: settings.lens.aperture,
                    correction: settings.lens.distortionCorrection
                )
            }
        )
    }

    private func customLens(_ keyPath: KeyPath<LensProfile, Double>) -> Binding<Double> {
        Binding(
            get: { settings.lens[keyPath: keyPath] },
            set: { value in
                let lens = settings.lens
                settings.lens = .custom(
                    focalLength: keyPath == \.focalLength ? value : lens.focalLength,
                    aperture: keyPath == \.aperture ? value : lens.aperture,
                    correction: keyPath == \.distortionCorrection ? value : lens.distortionCorrection
                )
            }
        )
    }

    // MARK: - Filters

    @ViewBuilder
    private var filterContent: some View {
        editModePicker.padding(18)
        StudioDivider()
        ForEach(AutomaticFilter.allCases) { filter in
            let isSelected = settings.applying(filter) == settings
            Button {
                settings = settings.applying(filter)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: filter.symbol)
                        .font(.title3)
                        .frame(width: 26)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(filter.title)
                        Text(filter.subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if isSelected { Image(systemName: "checkmark") }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .background(isSelected ? StudioTheme.selection : .clear)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
    }

    // MARK: - Crop

    private var cropContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            LabeledContent(localized("비율")) {
                Picker(localized("비율"), selection: $settings.cropAspect) {
                    ForEach(CropAspect.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
            AdjustmentSlider(
                title: localized("확대"), value: $settings.cropZoom, range: 1...10, defaultValue: 1,
                display: { AdjustmentSlider.decimal($0) + "×" }
            )
            signed("가로 위치", $settings.cropOffsetX)
            signed("세로 위치", $settings.cropOffsetY)
            AdjustmentSlider(
                title: localized("수평 회전"), value: $settings.rotationDegrees, range: -10...10, step: 0.1,
                display: { $0.formatted(.number.precision(.fractionLength(1))) + "°" }
            )
            caption("박스 안을 드래그하면 이동하고, 바깥을 드래그하면 새 영역을 지정합니다")
            Button(localized("초기화")) {
                let defaults = DevelopSettings.defaultSettings
                settings.cropAspect = defaults.cropAspect
                settings.cropCustomRatio = defaults.cropCustomRatio
                settings.cropZoom = defaults.cropZoom
                settings.cropOffsetX = defaults.cropOffsetX
                settings.cropOffsetY = defaults.cropOffsetY
                settings.rotationDegrees = defaults.rotationDegrees
            }
            .disabled(!settings.isCropAdjusted && abs(settings.rotationDegrees) < 0.01)
        }
        .padding(18)
    }

    // MARK: - Info & preferences

    private var infoContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let metadata, !metadata.summaryItems.isEmpty {
                infoRow("카메라", metadata.camera)
                infoRow("렌즈", metadata.lens)
                infoRow("초점거리", metadata.focalLength)
                infoRow("조리개", metadata.aperture)
                infoRow("셔터 속도", metadata.shutterSpeed)
                infoRow("감도", metadata.iso)
                infoRow("크기", metadata.dimensions)
                infoRow("촬영 일시", metadata.capturedAt)
            } else {
                Text(localized("표시할 촬영 정보가 없습니다")).foregroundStyle(.secondary)
            }
        }
        .padding(18)
    }

    @ViewBuilder
    private func infoRow(_ key: String, _ value: String?) -> some View {
        if let value {
            VStack(alignment: .leading, spacing: 2) {
                Text(localized(key)).font(.caption).foregroundStyle(.secondary)
                Text(value).textSelection(.enabled)
            }
        }
    }

    private var preferencesContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            LabeledContent(localized("언어")) {
                Picker(localized("언어"), selection: $appLanguage) {
                    ForEach(AppLanguage.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
            AdjustmentSlider(
                title: localized("JPEG 품질"), value: $settings.jpegQuality, range: 0.6...1, defaultValue: 0.92,
                display: { "\(Int(($0 * 100).rounded()))" }
            )
            PanelGroupLabel(title: localized("저장 폴더"))
            Text(outputFolder?.path(percentEncoded: false) ?? localized("저장 폴더를 선택하지 않았습니다"))
                .font(.callout)
                .textSelection(.enabled)
            Button(localized("저장 폴더 선택"), action: onChooseOutputFolder)
                .disabled(!canChooseOutputFolder)
        }
        .padding(18)
    }

    // MARK: - Helpers

    private func signed(_ key: String, _ value: Binding<Double>) -> some View {
        AdjustmentSlider(title: localized(key), value: value, range: -1...1)
    }

    private func unsigned(_ key: String, _ value: Binding<Double>, defaultValue: Double = 0) -> some View {
        AdjustmentSlider(
            title: localized(key), value: value, range: 0...1, defaultValue: defaultValue,
            display: { "\(Int(($0 * 100).rounded()))" }
        )
    }

    private func strengthPicker<Strength: CaseIterable & Identifiable & Hashable>(
        _ key: String,
        selection: Binding<Strength>,
        title: KeyPath<Strength, String>
    ) -> some View where Strength.AllCases: RandomAccessCollection {
        HStack {
            Text(localized(key))
            Spacer()
            Picker(localized(key), selection: selection) {
                ForEach(Strength.allCases) { Text($0[keyPath: title]).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
        }
        .font(.callout)
    }

    private func caption(_ key: String) -> some View {
        Text(localized(key))
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
