import AppKit
import SwiftUI
import UniformTypeIdentifiers

private struct PreviewRequest: Hashable {
    let revision: Int
    let source: URL
    let settings: DevelopSettings
}

private struct ReferencePreviewRequest: Hashable {
    let source: URL
    /// nil이면 보정하지 않은 원본
    let settings: DevelopSettings?
}

private struct HistoryRequest: Hashable {
    let key: EditHistory.Key
    let settings: DevelopSettings
}

struct ContentView: View {
    @AppStorage("appLanguage") private var appLanguage = AppLanguage.system
    @State private var items: [BatchItem] = []
    @State private var selectedSource: URL?
    @State private var selectedForExport: Set<URL> = []
    @State private var editMode = EditApplicationMode.defaultMode
    @State private var settings = DevelopSettings.defaultSettings
    @State private var globalSettings = DevelopSettings.defaultSettings
    @State private var settingsBySource: [URL: DevelopSettings] = [:]
    /// 저장 파일에는 있지만 지금 목록에 없는 사진의 편집값. 자동 저장 때 지워지지 않도록 보관합니다.
    @State private var unlistedSettings: [String: DevelopSettings] = [:]
    /// 목록에 없는 사진의 변환 대상 표시도 같은 이유로 보관합니다.
    @State private var unlistedSelection: Set<String> = []
    @State private var copiedSettings: DevelopSettings?
    @State private var history = EditHistory()
    @State private var inputFolder: URL?
    @State private var outputFolder: URL?
    @State private var isImporting = false
    @State private var isChoosingInputFolder = false
    @State private var isScanningFolder = false
    @State private var importError: String?
    @State private var isProcessing = false
    @State private var processingCompletedCount = 0
    @State private var processingTotalCount = 0
    @State private var isSavingCurrent = false
    @State private var editSaveMessage = localized("편집 내용은 사진 폴더에 자동 저장됩니다")
    @State private var previewImage: NSImage?
    @State private var originalPreviewImage: NSImage?
    @State private var comparison: PhotoComparison?
    @State private var showsThirds = false
    @State private var loadedReference: ReferencePreviewRequest?
    @State private var isLoadingOriginalPreview = false
    @State private var histogramData = HistogramData.empty
    @State private var previewZoom = 1.0
    @State private var previewRevision = 0
    @State private var previewError: String?
    @State private var isLoadingPreview = false
    @State private var selectedMetadata: PhotoMetadata?
    @State private var tool: PanelTool? = .edit
    @State private var isSelectingFaceRegion = false
    @State private var isPickingColor = false
    @State private var aiSession = AIEditSession()
    @State private var photoSearch = PhotoSearchSession()
    @State private var isSidebarVisible = true
    @State private var isShowingResetConfirmation = false
    @State private var savedFile: URL?

    private let processor = RawProcessor()

    private func editPanel(for tool: PanelTool) -> some View {
        EditPanel(
            tool: tool,
            settings: $settings,
            editMode: editModeBinding,
            appLanguage: $appLanguage,
            isSelectingFaceRegion: $isSelectingFaceRegion,
            isPickingColor: $isPickingColor,
            histogram: histogramData,
            metadata: selectedMetadata,
            outputFolder: outputFolder,
            canChooseOutputFolder: inputFolder != nil && !isProcessing,
            onChooseOutputFolder: { chooseOutputFolder() },
            onReset: { isShowingResetConfirmation = true },
            onOpenAI: { self.tool = .ai },
            canSave: canSaveCurrentPhoto,
            isSaving: isSavingCurrent,
            savedFile: savedFile,
            onSave: saveCurrentPhoto
        ) {
            AIEditPanel(
                session: aiSession,
                search: photoSearch,
                source: selectedSource,
                historyKey: historyKey,
                canEdit: selectedSource != nil && !isProcessing,
                canBrowse: !isProcessing && !isScanningFolder,
                appliesToAllFiles: editMode == .allFiles,
                comparison: $comparison,
                onSend: requestAIEdit,
                loadAttachment: attachmentJPEG,
                onSearch: requestPhotoSearch
            )
        }
    }

    var body: some View {
        stateTracking
            .confirmationDialog(
                editMode == .allFiles ? localized("모든 파일의 설정을 초기화할까요?") : localized("현재 사진의 설정을 초기화할까요?"),
                isPresented: $isShowingResetConfirmation,
                titleVisibility: .visible
            ) {
                Button(localized("설정 초기화"), role: .destructive, action: resetCurrentSettings)
                Button(localized("취소"), role: .cancel) {}
            } message: {
                Text(localized("원본 사진과 저장된 JPEG 파일은 변경되지 않습니다."))
            }
            .environment(\.locale, appLanguage.locale)
            .onChange(of: appLanguage) {
                editSaveMessage = localized("편집 내용은 사진 폴더에 자동 저장됩니다")
            }
    }

    private var windowContent: some View {
        HStack(spacing: 0) {
            HSplitView {
                if isSidebarVisible, !items.isEmpty {
                    PhotoListSidebar(
                        items: items,
                        selectedSource: selectedSource,
                        isProcessing: isProcessing,
                        savedFile: savedFile,
                        includedSources: $selectedForExport,
                        onSelect: selectSource
                    )
                    .frame(minWidth: 260, idealWidth: 280, maxWidth: 420)
                }
                workspace
                    .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
                    .layoutPriority(1)
            }
            if let tool {
                StudioDivider(vertical: true)
                editPanel(for: tool)
            }
            StudioDivider(vertical: true)
            ToolRail(tool: $tool)
        }
        .background(StudioTheme.canvas)
        .toolbar { toolbarContent }
        .toolbarBackground(StudioTheme.panel, for: .windowToolbar)
        .toolbarBackground(.visible, for: .windowToolbar)
        .preferredColorScheme(.dark)
        .fileImporter(
            isPresented: $isImporting,
            allowedContentTypes: [.rawImage, .image],
            allowsMultipleSelection: true,
            onCompletion: importFiles
        )
        .background {
            // 한 뷰에 fileImporter를 두 개 붙이면 하나만 동작하므로 분리합니다.
            Color.clear.fileImporter(
                isPresented: $isChoosingInputFolder,
                allowedContentTypes: [.folder],
                allowsMultipleSelection: false,
                onCompletion: importFolder
            )
        }
        .alert(localized("폴더를 읽을 수 없습니다"), isPresented: importErrorBinding) {
            Button(localized("확인"), role: .cancel) { importError = nil }
        } message: {
            Text(importError ?? localized("알 수 없는 오류"))
        }
    }

    private var stateTracking: some View {
        windowContent
            .task(id: previewRequest) { await loadPreview() }
            .task(id: referencePreviewRequest) { await loadOriginalPreview() }
            .task(id: autoSaveRequest) { await autoSaveEdits() }
            .task(id: selectedSource) { await loadSelectedMetadata() }
            .task(id: HistoryRequest(key: historyKey, settings: settings)) { await recordHistory() }
            .onChange(of: historyKey, initial: true) { history.record(settings, for: historyKey) }
            // 다른 사진으로 넘어가면 앞 사진을 보고 만든 답이 잘못 적용되지 않게 요청을 취소합니다.
            .onChange(of: selectedSource) {
                aiSession.cancel()
                photoSearch.cancel()
                savedFile = nil
            }
            .onChange(of: historyKey) {
                aiSession.cancel()
                stopComparingAI()
            }
            // 수정 전 사진을 보는 동안 값을 바꾸면 결과가 보이도록 돌아옵니다.
            .onChange(of: settings) { if comparison?.isSideBySide == false { comparison = nil } }
            .onChange(of: tool) {
                isSelectingFaceRegion = false
                isPickingColor = false
                stopComparingAI()
                if tool == .crop {
                    previewZoom = 1
                    comparison = nil
                }
            }
            .onChange(of: isPickingColor) {
                if isPickingColor {
                    isSelectingFaceRegion = false
                    comparison = nil
                }
            }
            .onChange(of: isSelectingFaceRegion) {
                if isSelectingFaceRegion { isPickingColor = false }
            }
            .onChange(of: settings.faceRestorationStrength) {
                if settings.faceRestorationStrength == .off { isSelectingFaceRegion = false }
            }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button { isSidebarVisible.toggle() } label: {
                Label(localized("파일 목록"), systemImage: "sidebar.left")
            }
            .help(localized("파일 목록"))
            .disabled(items.isEmpty)
            Button { isChoosingInputFolder = true } label: {
                Label(localized("사진 폴더 열기"), systemImage: "folder")
            }
            .help(localized("사진 폴더 열기"))
            .keyboardShortcut("o")
            .disabled(isScanningFolder || isProcessing || isSavingCurrent)
            Button { isImporting = true } label: {
                Label(localized("RAW 파일 추가"), systemImage: "photo.badge.plus")
            }
            .help(localized("RAW 파일 추가"))
            .disabled(isScanningFolder || isProcessing || isSavingCurrent)
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if isProcessing, processingTotalCount > 0 {
                ProgressView(value: Double(processingCompletedCount), total: Double(processingTotalCount))
                    .frame(width: 110)
                Text(localizedFormat("처리 %d / %d", processingCompletedCount, processingTotalCount))
                    .font(.caption)
                    .monospacedDigit()
            }
            Button(action: saveCurrentPhoto) {
                Text(isSavingCurrent ? localized("저장 중…") : localized("현재 사진 저장"))
            }
            .keyboardShortcut("s")
            .disabled(!canSaveCurrentPhoto)
            Button(action: exportSelected) {
                Text(localizedFormat("%d개 JPEG 변환", selectedForExport.count))
            }
            .help(outputFolder?.path(percentEncoded: false) ?? localized("저장 폴더 선택"))
            .disabled(
                selectedForExport.isEmpty || inputFolder == nil
                    || isProcessing || isSavingCurrent || isScanningFolder
            )
        }
    }

    // MARK: - Workspace

    private var workspace: some View {
        VStack(spacing: 0) {
            if items.isEmpty {
                emptyState
            } else {
                photoHeader
                PreviewCanvas(
                    image: previewImage,
                    originalImage: originalPreviewImage,
                    comparison: comparison,
                    isLoadingOriginal: isLoadingOriginalPreview,
                    error: previewError,
                    hasSelection: selectedSource != nil,
                    isCropping: tool == .crop,
                    zoom: previewZoom,
                    showsThirds: showsThirds,
                    settings: $settings,
                    isSelectingFaceRegion: $isSelectingFaceRegion,
                    isPickingColor: isPickingColor,
                    onPickColor: pickColor
                )
                .id(selectedSource)
                StudioDivider()
                bottomBar
            }
        }
        .background(StudioTheme.canvas)
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label(localized("RAW 파일을 추가하세요"), systemImage: "camera.aperture")
        } description: {
            Text(localized("Sony ARW 파일을 선택하면 원본을 보존한 채 JPEG로 변환합니다."))
        } actions: {
            if isScanningFolder {
                ProgressView()
            } else {
                Button(localized("사진 폴더 열기")) { isChoosingInputFolder = true }
                    .buttonStyle(.borderedProminent)
                Button(localized("RAW 파일 추가")) { isImporting = true }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var photoHeader: some View {
        HStack(spacing: 8) {
            Text(breadcrumb.joined(separator: "  ›  "))
                .lineLimit(1)
                .truncationMode(.head)
            if isLoadingPreview || isScanningFolder {
                ProgressView().controlSize(.mini)
            }
            Spacer(minLength: 16)
            if let selectedMetadata {
                Text(
                    [selectedMetadata.focalLength, selectedMetadata.aperture,
                     selectedMetadata.shutterSpeed, selectedMetadata.iso]
                        .compactMap { $0 }
                        .joined(separator: "  ·  ")
                )
                .lineLimit(1)
                .foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .padding(.horizontal, 18)
        .frame(height: 44)
    }

    private var breadcrumb: [String] {
        guard let selectedSource else { return [] }
        return Array(selectedSource.pathComponents.dropFirst().suffix(4))
    }

    private var bottomBar: some View {
        HStack(spacing: 14) {
            Group {
                Button(action: undo) { Image(systemName: "arrow.uturn.backward") }
                    .help(localized("실행 취소"))
                    .accessibilityLabel(localized("실행 취소"))
                    .keyboardShortcut("z")
                    .disabled(!history.canUndo(historyKey, current: settings))
                Button(action: redo) { Image(systemName: "arrow.uturn.forward") }
                    .help(localized("다시 실행"))
                    .accessibilityLabel(localized("다시 실행"))
                    .keyboardShortcut("z", modifiers: [.command, .shift])
                    .disabled(!history.canRedo(historyKey, current: settings))
                Button {
                    copiedSettings = settings
                    editSaveMessage = localized("편집 설정을 복사했습니다")
                } label: { Image(systemName: "doc.on.doc") }
                    .help(localized("편집 설정 복사"))
                    .accessibilityLabel(localized("편집 설정 복사"))
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                    .disabled(selectedSource == nil)
                Button {
                    if let copiedSettings { settings = settings.pastingAdjustments(from: copiedSettings) }
                } label: { Image(systemName: "doc.on.clipboard") }
                    .help(localized("편집 설정 붙여넣기"))
                    .accessibilityLabel(localized("편집 설정 붙여넣기"))
                    .keyboardShortcut("v", modifiers: [.command, .shift])
                    .disabled(copiedSettings == nil || selectedSource == nil)
            }
            Text(editSaveMessage)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .help(editSaveMessage)
            Spacer(minLength: 0)
            zoomControls
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 16)
        .frame(height: 44)
        .background(StudioTheme.panel)
    }

    private var zoomControls: some View {
        HStack(spacing: 10) {
            Button(localized("맞춤")) { previewZoom = 1 }
                .disabled(previewZoom == 1)
            Button { previewZoom = max(1, previewZoom - 0.25) } label: {
                Image(systemName: "minus.magnifyingglass")
            }
            .accessibilityLabel(localized("축소"))
            .keyboardShortcut("-")
            .disabled(previewZoom <= 1)
            Text("\(previewZoom.formatted(.number.precision(.fractionLength(0...2))))×")
                .font(.callout)
                .monospacedDigit()
                .frame(width: 42)
            Button { previewZoom = min(4, previewZoom + 0.25) } label: {
                Image(systemName: "plus.magnifyingglass")
            }
            .accessibilityLabel(localized("확대"))
            .keyboardShortcut("=")
            .disabled(previewZoom >= 4 || comparison?.isSideBySide == true || tool == .crop)
            Button { showsThirds.toggle() } label: {
                Image(systemName: "grid")
                    .padding(6)
                    .background(
                        showsThirds ? StudioTheme.selection : .clear,
                        in: RoundedRectangle(cornerRadius: 6)
                    )
            }
            .help(localized("3분할 선"))
            .accessibilityLabel(localized("3분할 선"))
            .accessibilityAddTraits(showsThirds ? .isSelected : [])
            .disabled(previewImage == nil || tool == .crop)
            Button {
                comparison = comparison == .original ? nil : .original
                previewZoom = 1
            } label: {
                Image(systemName: "rectangle.split.2x1")
                    .padding(6)
                    .background(
                        comparison == .original ? StudioTheme.selection : .clear,
                        in: RoundedRectangle(cornerRadius: 6)
                    )
            }
            .help(localized("원본 비교"))
            .accessibilityLabel(localized("원본 비교"))
            .disabled(previewImage == nil || tool == .crop)
        }
        .fixedSize()
    }

    private func pickColor(at location: CGPoint) {
        guard let source = selectedSource, settings.pointColors.count < PointColor.maximumCount else { return }
        isPickingColor = false
        let sampledSettings = settings
        Task {
            do {
                let color = try await processor.sampleColor(source: source, settings: sampledSettings, at: location)
                guard selectedSource == source, settings.pointColors.count < PointColor.maximumCount else { return }
                settings.pointColors.append(color)
            } catch {
                editSaveMessage = error.localizedDescription
            }
        }
    }

    private func requestAIEdit(
        prompt: String, reference: ReferencePhoto?, library: AIPhotoLibrary?,
        service: @escaping @Sendable () async throws -> AIEditService, model: String
    ) {
        guard selectedSource != nil || library != nil else { return }
        let key = historyKey
        let sentSettings = settings
        // 구도는 사진마다 다르므로 모든 파일에 같은 설정을 쓸 때는 크롭하지 않습니다.
        let cropFrame = editMode == .individual
            ? previewImage.map { AICropFrame(imageSize: $0.size, settings: sentSettings) } : nil
        var loadReference: (@Sendable () async throws -> Data)?
        if let reference {
            loadReference = { try await ReferencePhotoLoader.jpeg(for: reference) }
        }
        var loadImage: (@Sendable () async throws -> Data)?
        if let source = selectedSource {
            loadImage = { [processor] in try await processor.analysisJPEGData(source: source, settings: sentSettings) }
        }
        aiSession.start(
            prompt: prompt,
            key: key,
            service: service,
            model: model,
            languageName: aiReplyLanguage,
            settings: sentSettings,
            cropFrame: cropFrame,
            image: loadImage,
            reference: loadReference,
            attachments: reference == nil ? aiSession.attachments : [],
            library: library,
            photoPath: selectedSource.flatMap { library?.relativePath(of: $0) },
            apply: { plan, turn, target in
                let before = settings
                if let target {
                    let note = await openFromAI(target)
                    return .init(before: before, note: note, key: historyKey)
                }
                guard selectedSource != nil else { return .init(before: before) }
                let result = plan.apply(to: before, cropFrame: cropFrame)
                // 한 번의 실행 취소로 AI 편집 전으로 돌아갈 수 있게 합니다.
                history.record(settings, for: key)
                settings = result.settings
                history.record(settings, for: key)
                // 끝나면 수정 전/후 두 장을 바로 나란히 보여줍니다.
                if tool == .ai, !result.applied.isEmpty {
                    previewZoom = 1
                    comparison = .beforeAI(turn: turn, settings: before, sideBySide: true)
                }
                return .init(before: before, applied: result.applied)
            }
        )
    }

    /// 목록에 있는 사진은 지금까지 편집한 모습 그대로 참고하게 합니다.
    private func attachmentJPEG(_ url: URL) async -> Data? {
        let path = url.resolvingSymlinksInPath().path
        if let source = items.first(where: { $0.source.resolvingSymlinksInPath().path == path })?.source {
            let edited = editMode == .allFiles || source == selectedSource ? settings : settingsBySource[source]
            if let edited, edited != .defaultSettings {
                return try? await processor.analysisJPEGData(source: source, settings: edited)
            }
        }
        return await Task.detached { AIPhotoLibrary.smallJPEG(of: url, maxDimension: 1_024) }.value
    }

    /// AI가 찾은 폴더나 사진을 엽니다. 편집값은 평소처럼 폴더를 바꾸기 전에 저장됩니다.
    private func openFromAI(_ target: AIOpenTarget) async -> String {
        let failed = localized("찾은 사진을 열지 못했습니다. 작업이 끝난 뒤 다시 시도하세요")
        guard !isScanningFolder, !isProcessing, !isSavingCurrent else { return failed }
        func listed(_ photo: URL) -> URL? {
            items.first { $0.source.resolvingSymlinksInPath().path == photo.resolvingSymlinksInPath().path }?.source
        }
        let folder: URL
        switch target {
        case .folder(let url): folder = url
        case .photos(let photos, let parent):
            guard photos.count == 1 else {
                replaceFiles(photos, in: parent)
                return localizedFormat("사진 %d장을 열었습니다", photos.count)
            }
            if let source = listed(photos[0]) {
                selectSource(source)
                return localizedFormat("열었습니다: %@", source.lastPathComponent)
            }
            folder = parent
        }
        flushPendingEdits()
        isScanningFolder = true
        defer { isScanningFolder = false }
        let discovered = (try? await Task.detached { try PhotoDiscovery.files(in: folder) }.value) ?? []
        guard !discovered.isEmpty else { return localized("열 수 있는 사진이 없습니다") }
        replaceFiles(discovered, in: folder)
        if case .photos(let photos, _) = target, let source = listed(photos[0]) {
            selectSource(source)
            return localizedFormat("열었습니다: %@", source.lastPathComponent)
        }
        return localizedFormat("열었습니다: %@", folder.lastPathComponent)
    }

    private func requestPhotoSearch(
        hint: String, service: @escaping @Sendable () async throws -> AIEditService, model: String
    ) {
        guard let source = selectedSource else { return }
        let sentSettings = settings
        photoSearch.start(for: source) { [processor] in
            let jpeg = try await processor.analysisJPEGData(source: source, settings: sentSettings)
            return try await service().similarPhotos(jpeg: jpeg, hint: hint, model: model)
        }
    }

    private func stopComparingAI() {
        if comparison != .original { comparison = nil }
    }

    private var aiReplyLanguage: String {
        Locale(identifier: "en").localizedString(forIdentifier: appLanguage.locale.identifier) ?? "Korean"
    }

    // MARK: - History

    private var historyKey: EditHistory.Key {
        EditHistory.Key(folder: inputFolder, source: editMode == .individual ? selectedSource : nil)
    }

    /// 슬라이더를 끄는 동안의 값은 한 번의 편집으로 묶습니다.
    @MainActor
    private func recordHistory() async {
        do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
        history.record(settings, for: historyKey)
    }

    private func undo() {
        if let previous = history.undo(historyKey, current: settings) { settings = previous }
    }

    private func redo() {
        if let next = history.redo(historyKey, current: settings) { settings = next }
    }

    // MARK: - Files

    private func importFiles(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result else { return }
        let supported = urls.filter {
            PhotoDiscovery.supportedExtensions.contains($0.pathExtension.lowercased())
        }
        guard let first = supported.first else { return }

        if let inputFolder, supported.allSatisfy({ EditStore.relativePath(for: $0, in: inputFolder) != nil }) {
            addFiles(supported)
        } else {
            // 편집값은 폴더별로 저장되므로, 다른 폴더의 파일은 그 폴더를 새로 연 것으로 다룹니다.
            replaceFiles(supported, in: first.deletingLastPathComponent())
        }
    }

    private func importFolder(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, let folder = urls.first else { return }
        flushPendingEdits()
        isScanningFolder = true

        Task {
            do {
                let discovered = try await Task.detached {
                    try PhotoDiscovery.files(in: folder)
                }.value
                replaceFiles(discovered, in: folder)
            } catch {
                importError = error.localizedDescription
            }
            isScanningFolder = false
        }
    }

    private func addFiles(_ urls: [URL]) {
        let states = Dictionary(uniqueKeysWithValues: items.map { ($0.source, $0.state) })
        items = Set(items.map(\.source)).union(urls)
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            .map { BatchItem(id: $0, source: $0, state: states[$0] ?? .waiting) }
        restoreUnlistedSettings()
        selectedForExport.formUnion(urls)
        if selectedSource == nil, let first = items.first?.source {
            selectSource(first)
        }
    }

    private func replaceFiles(_ urls: [URL], in folder: URL) {
        flushPendingEdits()
        inputFolder = folder
        items = urls.map { BatchItem(id: $0, source: $0) }
        restoreSavedEdits()
        // 복원된 값이 기준점이 되도록 새로 시작해, 실행 취소로 저장된 편집이 사라지지 않게 합니다.
        history = EditHistory()
        history.record(settings, for: historyKey)
        previewRevision += 1
        resetPreview()
    }

    /// 자동 저장 대기 중인 편집을 폴더가 바뀌기 전에 바로 저장합니다.
    private func flushPendingEdits() {
        guard let request = autoSaveRequest else { return }
        do {
            try EditStore.save(request.document, in: request.folder)
        } catch {
            editSaveMessage = localized("편집 내용 자동 저장 실패")
        }
    }

    /// 나중에 목록에 들어온 사진에 보관해 둔 편집값을 돌려줍니다.
    private func restoreUnlistedSettings() {
        guard let inputFolder, !unlistedSettings.isEmpty || !unlistedSelection.isEmpty else { return }
        for source in items.map(\.source) {
            if let path = EditStore.relativePath(for: source, in: inputFolder), unlistedSelection.remove(path) != nil {
                selectedForExport.insert(source)
            }
            guard
                let path = EditStore.relativePath(for: source, in: inputFolder),
                let saved = unlistedSettings.removeValue(forKey: path)
            else { continue }
            settingsBySource[source] = saved
        }
    }

    private func resetPreview() {
        previewImage = nil
        previewError = nil
        originalPreviewImage = nil
        previewZoom = 1
        isSelectingFaceRegion = false
        isPickingColor = false
    }

    private func restoreSavedEdits() {
        guard let inputFolder else { return }
        unlistedSettings.removeAll()
        unlistedSelection.removeAll()
        let filesByRelativePath = Dictionary(uniqueKeysWithValues: items.compactMap { item in
            EditStore.relativePath(for: item.source, in: inputFolder).map { ($0, item.source) }
        })

        do {
            guard let saved = try EditStore.load(from: inputFolder) else {
                editMode = .defaultMode
                globalSettings = .defaultSettings
                settingsBySource.removeAll()
                selectedForExport = Set(items.map(\.source))
                selectedSource = items.first?.source
                settings = .defaultSettings
                editSaveMessage = localized("편집 내용은 사진 폴더에 자동 저장됩니다")
                return
            }

            editMode = saved.restoredEditMode
            globalSettings = saved.globalSettings
            settingsBySource = Dictionary(uniqueKeysWithValues: saved.settingsByRelativePath.compactMap {
                relativePath, settings in
                filesByRelativePath[relativePath].map { ($0, settings) }
            })
            unlistedSettings = saved.settingsByRelativePath.filter { filesByRelativePath[$0.key] == nil }
            selectedForExport = Set(saved.selectedRelativePaths.compactMap { filesByRelativePath[$0] })
            unlistedSelection = saved.selectedRelativePaths.filter { filesByRelativePath[$0] == nil }
            selectedSource = saved.previewedRelativePath.flatMap { filesByRelativePath[$0] }
                ?? items.first?.source
            switch editMode {
            case .allFiles:
                settings = globalSettings
            case .individual:
                settings = selectedSource.flatMap { settingsBySource[$0] } ?? .defaultSettings
            }
            editSaveMessage = localized("저장된 편집 내용을 복원했습니다")
        } catch {
            editMode = .defaultMode
            globalSettings = .defaultSettings
            settingsBySource.removeAll()
            selectedForExport = Set(items.map(\.source))
            selectedSource = items.first?.source
            settings = .defaultSettings
            editSaveMessage = localized("저장된 편집 내용을 읽지 못했습니다")
        }
    }

    private var importErrorBinding: Binding<Bool> {
        Binding(
            get: { importError != nil },
            set: { if !$0 { importError = nil } }
        )
    }

    private func chooseOutputFolder(then completion: (() -> Void)? = nil) {
        guard let inputFolder else { return }
        let panel = NSOpenPanel()
        panel.title = localized("JPEG 저장 폴더 선택")
        panel.message = localized("현재 사진 폴더 안에서 기존 폴더를 선택하거나 새로운 폴더를 만드세요.")
        panel.prompt = localized("선택")
        panel.directoryURL = inputFolder
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false

        let handler: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let folder = panel.url else { return }
            outputFolder = folder
            completion?()
        }
        // 시트로 띄워 선택하는 동안 다른 변환이나 폴더 변경이 끼어들지 않게 합니다.
        if let window = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first(where: \.canBecomeMain) {
            panel.beginSheetModal(for: window, completionHandler: handler)
        } else {
            panel.begin(completionHandler: handler)
        }
    }

    private func exportSelected() {
        if outputFolder == nil {
            chooseOutputFolder(then: processAll)
        } else {
            processAll()
        }
    }

    private func processAll() {
        guard let outputFolder, !isProcessing else { return }
        if editMode == .individual {
            persistSelectedSettings()
        } else {
            globalSettings = settings
        }
        isProcessing = true
        processingCompletedCount = 0
        let sources = items.map(\.source).filter(selectedForExport.contains)
        processingTotalCount = sources.count
        let mode = editMode
        let sharedSettings = settings
        let individualSettings = settingsBySource

        Task {
            for source in sources {
                updateState(.processing, for: source)
                let settings: DevelopSettings
                switch mode {
                case .allFiles:
                    settings = sharedSettings
                case .individual:
                    settings = individualSettings[source] ?? .defaultSettings
                }
                do {
                    let output = try await processor.develop(
                        source: source,
                        destinationFolder: outputFolder,
                        settings: settings
                    )
                    updateState(.completed(output), for: source)
                } catch {
                    updateState(.failed(error.localizedDescription), for: source)
                }
                processingCompletedCount += 1
            }
            await refreshPhotoList()
            isProcessing = false
            processingTotalCount = 0
        }
    }

    private func updateState(_ state: BatchItem.State, for source: URL) {
        guard let index = items.firstIndex(where: { $0.source == source }) else { return }
        items[index].state = state
    }

    private var canSaveCurrentPhoto: Bool {
        selectedSource != nil && inputFolder != nil && !isProcessing && !isSavingCurrent && !isScanningFolder
    }

    private func saveCurrentPhoto() {
        guard
            let source = selectedSource,
            let destinationFolder = outputFolder ?? inputFolder
        else { return }
        if editMode == .individual {
            persistSelectedSettings()
        } else {
            globalSettings = settings
        }
        let savedSettings = settings
        isSavingCurrent = true
        savedFile = nil

        Task {
            do {
                let output = try await processor.saveEdited(
                    source: source,
                    destinationFolder: destinationFolder,
                    settings: savedSettings
                )
                editSaveMessage = localizedFormat("%@ 저장 완료", output.lastPathComponent)
                insertSavedFile(output)
                if selectedSource == source { savedFile = output }
                await refreshPhotoList()
            } catch {
                editSaveMessage = localizedFormat("현재 사진 저장 실패: %@", error.localizedDescription)
            }
            isSavingCurrent = false
        }
    }

    @MainActor
    /// 폴더를 다시 읽기 전에도 저장한 파일이 목록에 바로 보이게 합니다.
    private func insertSavedFile(_ file: URL) {
        guard
            let inputFolder, EditStore.relativePath(for: file, in: inputFolder) != nil,
            !items.contains(where: { $0.source.standardizedFileURL == file.standardizedFileURL })
        else { return }
        items = (items + [BatchItem(id: file, source: file)]).sorted {
            $0.source.path.localizedStandardCompare($1.source.path) == .orderedAscending
        }
    }

    private func refreshPhotoList() async {
        guard let inputFolder else { return }
        isScanningFolder = true

        do {
            let discovered = try await Task.detached {
                try PhotoDiscovery.files(in: inputFolder)
            }.value
            // 검색하는 동안 바뀐 선택과 폴더를 존중하도록 현재 상태는 검색이 끝난 뒤 읽습니다.
            guard self.inputFolder == inputFolder else { return }
            let previousStates = Dictionary(uniqueKeysWithValues: items.map { ($0.source, $0.state) })
            let refreshedSources = Set(discovered)
            items = discovered.map { source in
                BatchItem(
                    id: source,
                    source: source,
                    state: previousStates[source] ?? .waiting
                )
            }
            restoreUnlistedSettings()
            selectedForExport.formIntersection(refreshedSources)
            if selectedSource.map(refreshedSources.contains) != true {
                if let first = items.first?.source {
                    selectSource(first)
                } else {
                    selectedSource = nil
                }
            }
            previewRevision += 1
        } catch {
            importError = error.localizedDescription
        }
        isScanningFolder = false
    }

    private func selectSource(_ source: URL) {
        guard selectedSource != source else { return }
        history.record(settings, for: historyKey)
        if editMode == .individual {
            persistSelectedSettings()
        }
        selectedSource = source
        resetPreview()
        if editMode == .individual {
            settings = settingsBySource[source] ?? .defaultSettings
        }
    }

    private func switchEditMode(to newMode: EditApplicationMode) {
        guard editMode != newMode else { return }
        history.record(settings, for: historyKey)
        switch editMode {
        case .allFiles:
            globalSettings = settings
        case .individual:
            persistSelectedSettings()
        }

        editMode = newMode
        switch newMode {
        case .allFiles:
            settings = globalSettings
        case .individual:
            settings = selectedSource.flatMap { settingsBySource[$0] } ?? .defaultSettings
        }
    }

    private func persistSelectedSettings() {
        guard let selectedSource else { return }
        settingsBySource[selectedSource] = settings
    }

    private var editModeBinding: Binding<EditApplicationMode> {
        Binding(get: { editMode }, set: switchEditMode)
    }

    private func resetCurrentSettings() {
        settings = .defaultSettings
        isSelectingFaceRegion = false
        previewZoom = 1
        editSaveMessage = editMode == .allFiles
            ? localized("모든 파일 설정을 초기화했습니다")
            : localized("현재 사진 설정을 초기화했습니다")
    }

    private var autoSaveRequest: AutoSaveRequest? {
        guard let inputFolder, !isScanningFolder, !items.isEmpty else { return nil }
        var effectiveIndividualSettings = settingsBySource
        if editMode == .individual, let selectedSource {
            effectiveIndividualSettings[selectedSource] = settings
        }
        let listedSettings = Dictionary(uniqueKeysWithValues: effectiveIndividualSettings.compactMap {
            source, settings in
            EditStore.relativePath(for: source, in: inputFolder).map { ($0, settings) }
        })
        let relativeSettings = unlistedSettings.merging(listedSettings) { _, listed in listed }
        let selectedPaths = Set(selectedForExport.compactMap {
            EditStore.relativePath(for: $0, in: inputFolder)
        })
        let document = SavedEditDocument(
            editMode: editMode,
            globalSettings: editMode == .allFiles ? settings : globalSettings,
            settingsByRelativePath: relativeSettings,
            selectedRelativePaths: selectedPaths.union(unlistedSelection),
            previewedRelativePath: selectedSource.flatMap {
                EditStore.relativePath(for: $0, in: inputFolder)
            }
        )
        return AutoSaveRequest(folder: inputFolder, document: document)
    }

    @MainActor
    private func autoSaveEdits() async {
        guard let request = autoSaveRequest else { return }
        do {
            try await Task.sleep(for: .milliseconds(450))
            try Task.checkCancellation()
            try await Task.detached {
                try EditStore.save(request.document, in: request.folder)
            }.value
            editSaveMessage = localized("편집 내용 자동 저장됨")
        } catch is CancellationError {
            return
        } catch {
            editSaveMessage = localized("편집 내용 자동 저장 실패")
        }
    }

    @MainActor
    private func loadPreview() async {
        guard let previewRequest else {
            previewImage = nil
            histogramData = .empty
            previewError = nil
            isLoadingPreview = false
            return
        }

        isLoadingPreview = true
        previewError = nil
        do {
            try await Task.sleep(for: .milliseconds(120))
            let data = try await processor.previewJPEGData(
                source: previewRequest.source,
                settings: previewRequest.settings
            )
            try Task.checkCancellation()
            let image = NSImage(data: data)
            previewImage = image
            histogramData = image.map(HistogramData.make(from:)) ?? .empty
            isLoadingPreview = false
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            previewImage = nil
            histogramData = .empty
            previewError = error.localizedDescription
            isLoadingPreview = false
        }
    }

    @MainActor
    private func loadOriginalPreview() async {
        guard let request = referencePreviewRequest else {
            isLoadingOriginalPreview = false
            return
        }
        // 전/후를 번갈아 볼 때 다시 만들지 않습니다.
        guard request != loadedReference || originalPreviewImage == nil else { return }

        originalPreviewImage = nil
        isLoadingOriginalPreview = true
        do {
            let data = if let settings = request.settings {
                try await processor.previewJPEGData(source: request.source, settings: settings)
            } else {
                try await processor.originalPreviewJPEGData(source: request.source)
            }
            try Task.checkCancellation()
            originalPreviewImage = NSImage(data: data)
            loadedReference = request
            isLoadingOriginalPreview = false
        } catch is CancellationError {
            return
        } catch {
            originalPreviewImage = nil
            isLoadingOriginalPreview = false
        }
    }

    private var referencePreviewRequest: ReferencePreviewRequest? {
        guard let comparison, let selectedSource else { return nil }
        guard case .beforeAI(_, let before, _) = comparison else {
            return ReferencePreviewRequest(source: selectedSource, settings: nil)
        }
        return ReferencePreviewRequest(source: selectedSource, settings: before)
    }

    private var previewRequest: PreviewRequest? {
        guard let selectedSource else { return nil }
        // 미리보기에 영향이 없는 값은 고정해 불필요한 재처리를 막습니다.
        var previewSettings = settings
        let defaults = DevelopSettings.defaultSettings
        previewSettings.jpegQuality = defaults.jpegQuality
        // 비네팅은 크롭 영역을 기준으로 그려지므로 그때만 크롭 값이 필요합니다.
        if abs(settings.vignetteAmount) <= 0.001 {
            previewSettings.cropAspect = defaults.cropAspect
            previewSettings.cropCustomRatio = defaults.cropCustomRatio
            previewSettings.cropZoom = defaults.cropZoom
            previewSettings.cropOffsetX = defaults.cropOffsetX
            previewSettings.cropOffsetY = defaults.cropOffsetY
        }
        return PreviewRequest(revision: previewRevision, source: selectedSource, settings: previewSettings)
    }

    @MainActor
    private func loadSelectedMetadata() async {
        guard let selectedSource else {
            selectedMetadata = nil
            return
        }
        let metadata = await Task.detached {
            PhotoMetadata.load(from: selectedSource)
        }.value
        guard !Task.isCancelled else { return }
        selectedMetadata = metadata
    }
}
