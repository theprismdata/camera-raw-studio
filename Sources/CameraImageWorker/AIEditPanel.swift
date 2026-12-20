import SwiftUI

/// AI 편집 대화와 진행 중인 요청. 대화는 앱을 끄면 사라집니다.
@MainActor
@Observable
final class AIEditSession {
    struct Turn: Identifiable {
        let id: UUID
        let prompt: String
        let reply: String
        let applied: [AIEditPlan.AppliedChange]
        /// 이 편집을 적용하기 직전의 설정
        let before: DevelopSettings
        /// AI가 폴더에서 확인한 내용
        var steps: [String] = []
        /// 사진이나 폴더를 열었는지 알려주는 문장
        var note: String?
    }

    struct Outcome {
        let before: DevelopSettings
        var applied: [AIEditPlan.AppliedChange] = []
        var note: String?
        /// 다른 사진을 열었으면 대화를 이어서 보여줄 곳
        var key: EditHistory.Key?
    }

    private(set) var turns: [EditHistory.Key: [Turn]] = [:]
    private(set) var runningKey: EditHistory.Key?
    private(set) var steps: [String] = []
    var error: String?
    /// 다음 요청에 함께 보낼 참고 사진
    private(set) var attachments: [AIAttachment] = []
    /// 실패하거나 취소한 요청. 다시 입력하지 않도록 입력란에 되돌립니다.
    private(set) var unsentPrompt: String?
    private var task: Task<Void, Never>?

    var isRunning: Bool { runningKey != nil }

    /// `apply`는 편집안을 현재 설정에 적용하거나 AI가 찾은 것을 열고, 적용 직전 설정과 달라진 항목을 돌려줍니다.
    func start(
        prompt: String,
        key: EditHistory.Key,
        service: @escaping @Sendable () async throws -> AIEditService,
        model: String,
        languageName: String,
        settings: DevelopSettings,
        cropFrame: AICropFrame? = nil,
        image: (@Sendable () async throws -> Data)?,
        reference: (@Sendable () async throws -> Data)? = nil,
        attachments: [AIAttachment] = [],
        library: AIPhotoLibrary? = nil,
        photoPath: String? = nil,
        apply: @escaping @MainActor (AIEditPlan, _ turn: UUID, _ target: AIOpenTarget?) async -> Outcome
    ) {
        guard !isRunning else { return }
        error = nil
        unsentPrompt = prompt
        runningKey = key
        steps = []
        let previous = (turns[key] ?? []).suffix(6).map { AIEditExchange(prompt: $0.prompt, reply: $0.reply) }
        let sentImages = attachments.map(\.jpeg), sentIDs = Set(attachments.map(\.id))
        task = Task {
            do {
                let request = AIEditRequest(
                    prompt: prompt, jpeg: try await image?(), settings: settings,
                    previous: previous, languageName: languageName, cropFrame: cropFrame,
                    reference: try await reference?(), attachments: sentImages, library: library, photoPath: photoPath
                )
                try Task.checkCancellation()
                let plan = try await service().plan(for: request, model: model) { [weak self] step in
                    await self?.add(step)
                }
                // 취소했거나 사진을 바꾼 뒤에 도착한 답은 적용하지 않습니다.
                try Task.checkCancellation()
                let id = UUID()
                unsentPrompt = nil
                self.attachments.removeAll { sentIDs.contains($0.id) }
                let steps = steps
                // 다른 사진을 열면 `cancel`이 불리지만, 이미 답을 받았으므로 대화는 남깁니다.
                let result = await apply(plan, id, await library?.target)
                turns[result.key ?? key, default: []].append(Turn(
                    id: id, prompt: prompt, reply: plan.message, applied: result.applied, before: result.before,
                    steps: steps, note: result.note
                ))
                if Task.isCancelled { return }
            } catch {
                if Task.isCancelled { return }
                self.error = error.localizedDescription
            }
            runningKey = nil
        }
    }

    func attach(_ attachment: AIAttachment) {
        guard attachments.count < AIAttachment.limit else { return }
        attachments.append(attachment)
    }

    func detach(_ id: AIAttachment.ID) {
        attachments.removeAll { $0.id == id }
    }

    private func add(_ step: String) {
        guard !Task.isCancelled else { return }
        steps.append(step)
    }

    func cancel() {
        task?.cancel()
        task = nil
        runningKey = nil
    }

    func clear(_ key: EditHistory.Key) {
        turns[key] = nil
        error = nil
    }
}

struct AIEditPanel: View {
    let session: AIEditSession
    let search: PhotoSearchSession
    let source: URL?
    let historyKey: EditHistory.Key
    let canEdit: Bool
    /// 사진이 열려 있지 않아도 폴더에서 찾을 수 있는지
    let canBrowse: Bool
    let appliesToAllFiles: Bool
    @Binding var comparison: PhotoComparison?
    let onSend: (
        _ prompt: String, _ reference: ReferencePhoto?, _ library: AIPhotoLibrary?,
        _ service: @escaping @Sendable () async throws -> AIEditService, _ model: String
    ) -> Void
    /// 앱에서 편집 중인 사진이면 편집한 모습으로 축소합니다.
    let loadAttachment: (URL) async -> Data?
    let onSearch: (
        _ hint: String, _ service: @escaping @Sendable () async throws -> AIEditService, _ model: String
    ) -> Void

    private enum Access { case none, signIn, apiKey }
    private enum Action {
        case edit(ReferencePhoto?)
        case search
    }

    @AppStorage("aiProvider") private var provider = AIProvider.claude
    @AppStorage("aiModel.claude") private var claudeModel = AIProvider.claude.suggestedModels[0]
    @AppStorage("aiModel.openAI") private var openAIModel = AIProvider.openAI.suggestedModels[0]
    @AppStorage("aiModel.gemini") private var geminiModel = AIProvider.gemini.suggestedModels[0]
    @AppStorage("aiConsentedProviders") private var consentedProviders = ""
    @AppStorage("aiLibraryPath") private var libraryPath = ""

    @State private var prompt = ""
    @State private var keyInput = ""
    @State private var access = Access.none
    @State private var accountName: String?
    @State private var signInTask: Task<Void, Never>?
    @State private var isShowingPlanNotice = false
    @State private var isEditingKey = false
    @State private var keyError: String?
    @State private var fetchedModels: [AIProvider: [String]] = [:]
    @State private var isFetchingModels = false
    @State private var isAskingConsent = false
    @State private var pendingAction = Action.edit(nil)
    @State private var isDropTarget = false
    @FocusState private var isKeyFieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker(localized("AI 회사"), selection: $provider) {
                ForEach(AIProvider.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .disabled(isBusy || signInTask != nil)

            modelRow
            promptEditor
            connection
            if let message = session.error ?? search.error ?? keyError {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if provider == .openAI { referencePhotos }
            conversation
        }
        .padding(18)
        .contentShape(Rectangle())
        .overlay {
            if isDropTarget {
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.accentColor, lineWidth: 2)
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: AIDroppedItem.types, isTargeted: $isDropTarget, perform: drop)
        .onChange(of: provider, initial: true) {
            refreshAccess()
            isEditingKey = false
            keyInput = ""
            keyError = nil
            session.error = nil
            search.error = nil
        }
        .onChange(of: search.isRunning) {
            if !search.isRunning, search.error != nil { refreshAccess() }
        }
        .onChange(of: session.isRunning) {
            guard !session.isRunning else { return }
            if prompt.isEmpty, let unsent = session.unsentPrompt, unsent != referencePrompt { prompt = unsent }
            // 요청 중에 로그인이 만료됐으면 로그인 버튼을 다시 보여줍니다.
            if session.error != nil { refreshAccess() }
        }
        .alert(localized("ChatGPT 요금제를 사용합니다"), isPresented: $isShowingPlanNotice) {
            Button(localized("확인")) {}
        } message: {
            Text(localized("GPT로 하는 AI 편집은 로그인한 ChatGPT 요금제의 사용량이나 크레딧을 씁니다. 사용량은 ChatGPT 설정에서 관리할 수 있습니다."))
        }
        .confirmationDialog(
            localizedFormat("사진을 %@에 보낼까요?", provider.company),
            isPresented: $isAskingConsent,
            titleVisibility: .visible
        ) {
            Button(localized("동의하고 보내기")) {
                consentedProviders += consentName(for: pendingAction) + ","
                perform(pendingAction)
            }
            Button(localized("취소"), role: .cancel) {}
        } message: {
            if case .search = pendingAction {
                Text(localized("비슷한 사진을 찾을 때마다 축소한 사진과 입력한 내용이 OpenAI로 전송되고, AI가 만든 검색어로 웹을 검색합니다. 로그인한 요금제의 사용량이나 API 요금이 쓰입니다. 결과 사진은 해당 웹사이트에서 불러옵니다. 원본 파일과 촬영 위치는 보내지 않습니다."))
            } else if !libraryPath.isEmpty {
                Text(localizedFormat(
                    "AI 편집을 요청할 때마다 축소한 사진, 현재 보정값, 입력한 내용이 %@로 전송되고 해당 계정에 요금이 청구될 수 있습니다. 폴더에서 찾을 때는 고른 폴더 안의 폴더·파일 이름, 촬영 날짜, 카메라와 렌즈 이름, AI가 열어 본 사진(축소본, 요청당 최대 12장)도 전송됩니다. 원본 파일과 촬영 위치는 보내지 않습니다.",
                    provider.company
                ))
            } else {
                Text(localizedFormat(
                    "AI 편집을 요청할 때마다 축소한 사진, 현재 보정값, 입력한 내용이 %@로 전송되고 해당 계정에 요금이 청구될 수 있습니다. 원본 파일과 촬영 위치는 보내지 않습니다.",
                    provider.company
                ))
            }
        }
    }

    private var isBusy: Bool { session.isRunning || search.isRunning }

    // MARK: - Model

    private var model: Binding<String> {
        switch provider {
        case .claude: $claudeModel
        case .openAI: $openAIModel
        case .gemini: $geminiModel
        }
    }

    private var modelRow: some View {
        HStack(spacing: 8) {
            Picker(localized("모델"), selection: model) {
                ForEach(modelNames, id: \.self) { Text($0).tag($0) }
            }
            .labelsHidden()
            if access != .none { settingsMenu }
        }
        .disabled(isBusy)
    }

    private var settingsMenu: some View {
        Menu {
            Button(localized("모델 목록 새로고침"), action: fetchModels)
            if access == .signIn {
                Button(localized("로그아웃"), role: .destructive, action: signOut)
            } else {
                if provider != .gemini { Button(signInTitle) { signIn() } }
                Button(localized("API 키 변경")) { isEditingKey = true }
                Button(localized("API 키 삭제"), role: .destructive, action: deleteKey)
            }
        } label: {
            if isFetchingModels {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: "ellipsis.circle")
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(localized("AI 설정"))
    }

    private var modelNames: [String] {
        let names = fetchedModels[provider] ?? provider.suggestedModels
        return names.contains(model.wrappedValue) ? names : [model.wrappedValue] + names
    }

    private func fetchModels() {
        keyError = nil
        let provider = provider
        let service = service
        isFetchingModels = true
        Task {
            do {
                let names = try await service().models()
                if !names.isEmpty {
                    fetchedModels[provider] = names
                    // ChatGPT 요금제마다 쓸 수 있는 모델이 달라 목록에 없는 모델은 바꿉니다.
                    if provider == .openAI, access == .signIn, !names.contains(openAIModel) { openAIModel = names[0] }
                }
            } catch {
                keyError = error.localizedDescription
                refreshAccess()
            }
            isFetchingModels = false
        }
    }

    // MARK: - Connection

    private func refreshAccess() {
        let isSignedIn = switch provider {
        case .claude: ClaudeSignIn.isSignedIn
        case .openAI: SystemChatGPTStore().account()?.isActive == true
        case .gemini: false
        }
        access = isSignedIn ? .signIn : AIKeychain.hasKey(for: provider) ? .apiKey : .none
        accountName = nil
        guard isSignedIn else { return }
        if provider == .openAI {
            accountName = SystemChatGPTStore().account()?.email
        } else {
            let provider = provider
            Task {
                let name = await ClaudeSignIn.accountName()
                if self.provider == provider { accountName = name }
            }
        }
    }

    /// 요청을 보내는 순간에 키나 토큰을 준비합니다.
    private var service: @Sendable () async throws -> AIEditService {
        let provider = provider, usesSignIn = access == .signIn
        return {
            let key = switch (provider, usesSignIn) {
            case (.claude, true): try await ClaudeSignIn.accessToken()
            case (.openAI, true): try await ChatGPTSignIn.shared.accessToken()
            default: try AIKeychain.key(for: provider)
            }
            return AIEditService(provider: provider, apiKey: key, usesSignIn: usesSignIn)
        }
    }

    private var signInTitle: String {
        localized(provider == .openAI ? "ChatGPT로 계속하기" : "Claude Console로 로그인")
    }

    @ViewBuilder
    private var connection: some View {
        if signInTask != nil {
            HStack {
                ProgressView().controlSize(.small)
                Text(localized("브라우저에서 로그인하세요…")).font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button(localized("취소")) { signInTask?.cancel() }
            }
        } else if isEditingKey || (access == .none && provider == .gemini) {
            keyForm
        } else if access == .none {
            signInForm
            DisclosureGroup(localized("API 키로 연결")) { keyForm.padding(.top, 10) }
                .font(.callout)
        } else if access == .signIn {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(localized(provider == .openAI ? "ChatGPT 요금제 사용 중" : "Claude Console 계정 사용 중"))
                    Spacer()
                    if provider == .openAI { Link(localized("사용량 관리"), destination: ChatGPTSignIn.usagePage) }
                }
                if let accountName {
                    Text(accountName).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            .font(.caption)
        }
    }

    private var signInForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { signIn() } label: {
                Text(signInTitle)
                    .fontWeight(.semibold)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 34)
                    .background(.black, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(.white.opacity(0.25)))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if provider == .openAI {
                caption("ChatGPT 요금제에 포함된 사용량이나 크레딧을 씁니다. API 키가 필요 없습니다.")
                if SystemChatGPTStore().account() != nil {
                    Button(localized("다른 계정으로 로그인")) { signIn(asNewAccount: true) }
                        .buttonStyle(.link)
                        .font(.caption)
                }
            } else {
                caption("Claude Console 계정으로 로그인하며, 쓴 만큼 API 요금이 청구됩니다. claude.ai 구독(Pro, Max) 로그인은 Anthropic이 외부 앱에 허용하지 않습니다.")
            }
        }
    }

    private func signIn(asNewAccount: Bool = false) {
        guard signInTask == nil else { return }
        keyError = nil
        session.error = nil
        let provider = provider
        signInTask = Task {
            do {
                if provider == .openAI {
                    let isFirst = SystemChatGPTStore().account() == nil || asNewAccount
                    try await ChatGPTSignIn.shared.signIn(asNewAccount: asNewAccount) { url in
                        _ = await MainActor.run { NSWorkspace.shared.open(url) }
                    }
                    isShowingPlanNotice = isFirst
                } else {
                    try await ClaudeSignIn.signIn()
                }
                NSApp.activate()
                refreshAccess()
                fetchModels()
            } catch {
                if !Task.isCancelled {
                    keyError = error.localizedDescription
                    if error as? AISignInError == .toolMissing { keyError? += "\n\(ClaudeSignIn.installCommand)" }
                }
                refreshAccess()
            }
            signInTask = nil
        }
    }

    private func signOut() {
        keyError = nil
        let provider = provider
        Task {
            do {
                if provider == .openAI {
                    if await !ChatGPTSignIn.shared.signOut() {
                        keyError = localized("이 Mac에서는 로그아웃했지만 OpenAI 서버에서 끊겼는지 확인하지 못했습니다. ChatGPT 설정에서 앱 연결을 해제할 수 있습니다.")
                    }
                } else {
                    try await ClaudeSignIn.signOut()
                }
            } catch {
                keyError = error.localizedDescription
            }
            fetchedModels[provider] = nil
            refreshAccess()
        }
    }

    // MARK: - Key

    private var keyForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(localizedFormat("%@ API 키", provider.title)).font(.callout.bold())
            SecureField(localized("API 키 붙여넣기"), text: $keyInput)
                .textFieldStyle(.roundedBorder)
                .focused($isKeyFieldFocused)
                .onSubmit(saveKey)
            HStack {
                Button(localized("저장"), action: saveKey)
                    .buttonStyle(.borderedProminent)
                    .disabled(trimmedKey.isEmpty)
                if isEditingKey {
                    Button(localized("취소")) {
                        isEditingKey = false
                        keyInput = ""
                    }
                }
                Spacer()
                Link(localized("키 발급받기"), destination: provider.keyPage)
            }
            caption("키는 이 Mac의 키체인에만 저장됩니다. ChatGPT나 Claude 구독과는 별개이며 사용한 만큼 요금이 청구됩니다.")
        }
    }

    private var trimmedKey: String { keyInput.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func saveKey() {
        guard !trimmedKey.isEmpty else { return }
        do {
            try AIKeychain.save(trimmedKey, for: provider)
            keyInput = ""
            keyError = nil
            session.error = nil
            isEditingKey = false
            refreshAccess()
        } catch {
            keyError = error.localizedDescription
        }
    }

    private func deleteKey() {
        do {
            try AIKeychain.delete(for: provider)
            refreshAccess()
        } catch {
            keyError = error.localizedDescription
        }
    }

    // MARK: - Prompt

    private var trimmedPrompt: String { prompt.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var promptEditor: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField(
                localized("예: 노을 느낌으로 따뜻하게, 하늘은 더 파랗게"), text: $prompt, axis: .vertical
            )
            .lineLimit(3...8)
            .textFieldStyle(.plain)
            .padding(10)
            .background(StudioTheme.canvas, in: RoundedRectangle(cornerRadius: 6))
            .accessibilityLabel(localized("편집 요청"))
            .onSubmit { if canSubmit { request(.edit(nil)) } }

            attachmentRow
            libraryRow

            HStack {
                if session.isRunning {
                    ProgressView().controlSize(.small)
                    Text(session.steps.last ?? localized("사진을 살펴보는 중…"))
                        .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button(localized("취소"), action: session.cancel)
                } else {
                    Button { request(.edit(nil)) } label: {
                        Label(localized(canEdit ? "편집하기" : "찾기"), systemImage: "sparkles").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSend || isBusy || !canSubmit)
                }
            }
            .frame(minHeight: 24)
            if provider == .openAI { searchRow }
            if appliesToAllFiles {
                caption("지금은 모든 파일 자동 설정이라 결과가 폴더의 모든 사진에 적용됩니다")
            }
        }
    }

    private var searchRow: some View {
        HStack {
            if search.isRunning {
                ProgressView().controlSize(.small)
                Text(localized("비슷한 사진을 찾는 중…")).font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button(localized("취소"), action: search.cancel)
            } else {
                Button { request(.search) } label: {
                    Label(localized("비슷한 사진 찾기"), systemImage: "photo.on.rectangle.angled")
                        .frame(maxWidth: .infinity)
                }
                .help(localized("입력란에 장소나 분위기를 적으면 함께 참고합니다"))
                .disabled(!canEdit || isBusy)
            }
        }
        .frame(minHeight: 24)
    }

    private func consentName(for action: Action) -> String {
        if case .search = action { return "webSearch" }
        return libraryPath.isEmpty ? provider.rawValue : "\(provider.rawValue)Folder"
    }

    // MARK: - Attachments

    /// 참고 사진을 첨부했으면 문장 없이도 그 느낌으로 맞출 수 있습니다.
    private var canSubmit: Bool { !trimmedPrompt.isEmpty || (canEdit && !session.attachments.isEmpty) }

    @ViewBuilder
    private var attachmentRow: some View {
        if session.attachments.isEmpty {
            Text(localized("참고할 사진이나 폴더를 여기로 끌어다 놓으세요"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 40)
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(.white.opacity(0.2), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }
        } else {
            HStack(spacing: 8) {
                ForEach(session.attachments) { attachment in
                    AIAttachmentThumbnail(attachment: attachment) { session.detach(attachment.id) }
                }
            }
            .disabled(isBusy)
            caption("참고 사진도 축소해서 함께 보냅니다. 요청이 끝나면 첨부가 비워집니다.")
        }
    }

    private func drop(_ providers: [NSItemProvider]) -> Bool {
        guard !isBusy else { return false }
        keyError = nil
        let files = AIDroppedItem.files()
        for file in files {
            switch file {
            case .folder(let url): libraryPath = url.path
            case .file(let url): attach(name: url.lastPathComponent) { await loadAttachment(url) }
            }
        }
        // 브라우저 등에서 파일 없이 끌어온 그림
        for provider in files.isEmpty ? providers : [] {
            AIDroppedItem.loadImage(from: provider) { data in
                attach(name: localized("참고 사진")) {
                    data.flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }.flatMap {
                        AIPhotoLibrary.smallJPEG(of: $0, maxDimension: 1_024)
                    }
                }
            }
        }
        return true
    }

    private func attach(name: String, load: @escaping () async -> Data?) {
        Task {
            guard let jpeg = await load(), let preview = NSImage(data: jpeg) else {
                keyError = localized("사진이나 폴더만 놓을 수 있습니다")
                return
            }
            guard session.attachments.count < AIAttachment.limit else {
                keyError = localizedFormat("참고 사진은 %d장까지 넣을 수 있습니다", AIAttachment.limit)
                return
            }
            session.attach(AIAttachment(name: name, jpeg: jpeg, preview: preview))
        }
    }

    // MARK: - Library

    private var canSend: Bool { canEdit || (canBrowse && !libraryPath.isEmpty) }

    @ViewBuilder
    private var libraryRow: some View {
        if libraryPath.isEmpty {
            Button(action: chooseLibrary) {
                Label(localized("AI가 찾아볼 폴더 고르기"), systemImage: "folder.badge.plus")
            }
            .buttonStyle(.borderless)
            .font(.caption)
            .help(localized("고른 폴더와 그 아래에서 사진을 찾고 열 수 있습니다. 파일을 바꾸거나 지우지 않습니다."))
            .disabled(isBusy)
        } else {
            Menu {
                Button(localized("다른 폴더 고르기"), action: chooseLibrary)
                Button(localized("폴더 접근 끄기")) { libraryPath = "" }
            } label: {
                Label(
                    localizedFormat("AI가 찾아볼 폴더: %@", (libraryPath as NSString).lastPathComponent),
                    systemImage: "folder"
                )
            }
            .menuStyle(.borderlessButton)
            .font(.caption)
            .help(libraryPath)
            .disabled(isBusy)
        }
    }

    private func chooseLibrary() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = localized("AI가 사진을 찾을 폴더를 고르세요. 이 폴더와 그 아래만 읽습니다.")
        panel.prompt = localized("선택")
        if panel.runModal() == .OK, let url = panel.url { libraryPath = url.path }
    }

    private func request(_ action: Action) {
        guard !isBusy else { return }
        if case .edit(nil) = action { guard canSend else { return } } else { guard canEdit else { return } }
        guard access != .none else {
            keyError = provider == .gemini
                ? localizedFormat("먼저 %@ API 키를 저장하세요", provider.title)
                : localized("먼저 로그인하거나 API 키를 저장하세요")
            isKeyFieldFocused = provider == .gemini
            return
        }
        if consentedProviders.split(separator: ",").contains(Substring(consentName(for: action))) {
            perform(action)
        } else {
            pendingAction = action
            isAskingConsent = true
        }
    }

    private func perform(_ action: Action) {
        keyError = nil
        session.error = nil
        search.error = nil
        switch action {
        case .search:
            // 결과를 고른 뒤 같은 문장으로 보정할 수 있게 입력한 내용은 남겨 둡니다.
            onSearch(trimmedPrompt, service, model.wrappedValue)
        case .edit(let reference):
            // 웹에서 온 사진을 참고할 때는 폴더를 열어 주지 않습니다.
            var library: AIPhotoLibrary?
            if reference == nil, !libraryPath.isEmpty {
                library = AIPhotoLibrary(root: URL(fileURLWithPath: libraryPath, isDirectory: true))
                if library == nil {
                    keyError = localized("AI가 찾아볼 폴더를 찾을 수 없습니다. 폴더를 다시 고르세요")
                    return
                }
            }
            let text = trimmedPrompt.isEmpty ? referencePrompt : trimmedPrompt
            onSend(text, reference, library, service, model.wrappedValue)
            prompt = ""
        }
    }

    private var referencePrompt: String { localized("참고 사진의 느낌으로 맞추기") }

    // MARK: - Reference photos

    @ViewBuilder
    private var referencePhotos: some View {
        if let source, let photos = search.results[source] {
            HStack {
                PanelGroupLabel(title: localized("비슷한 사진"))
                Spacer()
                Button(localized("결과 지우기")) { search.clear(source) }
                    .buttonStyle(.borderless)
                    .font(.caption)
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 14) {
                ForEach(photos) { photo in
                    ReferencePhotoCard(photo: photo, canApply: canEdit && !isBusy) { request(.edit(photo)) }
                }
            }
            caption("사진을 누르면 출처가 열립니다. 저작권은 각 작가에게 있으니 색감 참고로만 쓰세요.")
        }
    }

    // MARK: - Conversation

    @ViewBuilder
    private var conversation: some View {
        let turns = session.turns[historyKey] ?? []
        if !turns.isEmpty {
            HStack {
                PanelGroupLabel(title: localized("대화"))
                Spacer()
                Button(localized("대화 지우기")) {
                    if comparison != .original { comparison = nil }
                    session.clear(historyKey)
                }
                    .buttonStyle(.borderless)
                    .font(.caption)
            }
            ForEach(turns.reversed()) { turn in
                VStack(alignment: .leading, spacing: 8) {
                    Text(turn.prompt).fontWeight(.semibold)
                    Text(turn.reply).foregroundStyle(.secondary)
                    if let note = turn.note { Label(note, systemImage: "folder").font(.caption) }
                    if !turn.steps.isEmpty {
                        DisclosureGroup(localizedFormat("AI가 확인한 내용 %d개", turn.steps.count)) {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(Array(turn.steps.enumerated()), id: \.offset) { Text($0.element) }
                            }
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .font(.caption)
                    }
                    if turn.applied.isEmpty, turn.note != nil || !turn.steps.isEmpty {
                        EmptyView()
                    } else if turn.applied.isEmpty {
                        caption("바뀐 설정이 없습니다")
                    } else {
                        comparisonPicker(for: turn)
                        ForEach(turn.applied, id: \.self) { change in
                            HStack(alignment: .firstTextBaseline) {
                                Text(change.title)
                                Spacer()
                                Text(change.value).monospacedDigit()
                            }
                            .font(.caption)
                        }
                    }
                }
                .font(.callout)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(StudioTheme.canvas.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
            }
        } else {
            caption("원하는 느낌이나 구도를 적으면 AI가 사진을 보고 슬라이더와 크롭을 조절합니다. 결과는 편집과 크롭 메뉴에서 다듬거나 실행 취소할 수 있습니다. 지우기나 합성은 할 수 없습니다.")
        }
    }

    private enum PhotoVersion { case sideBySide, before, after }

    /// 이 편집의 직전 상태를 크게 보거나 편집본과 나란히 봅니다.
    private func comparisonPicker(for turn: AIEditSession.Turn) -> some View {
        Picker(localized("수정 전/후 비교"), selection: Binding {
            guard case .beforeAI(turn.id, _, let sideBySide) = comparison else { return PhotoVersion.after }
            return sideBySide ? .sideBySide : .before
        } set: { choice in
            comparison = choice == .after
                ? nil : .beforeAI(turn: turn.id, settings: turn.before, sideBySide: choice == .sideBySide)
        }) {
            Text(localized("나란히")).tag(PhotoVersion.sideBySide)
            Text(localized("수정 전")).tag(PhotoVersion.before)
            Text(localized("수정 후")).tag(PhotoVersion.after)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.small)
        .disabled(!canEdit)
    }

    private func caption(_ key: String) -> some View {
        Text(localized(key))
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
