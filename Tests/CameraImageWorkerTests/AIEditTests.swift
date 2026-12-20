import CoreImage
import Foundation
import ImageIO
import Testing
@testable import CameraImageWorker

private func json(_ text: String) -> Data { Data(text.utf8) }
private let planText = #"{\"message\":\"ok\",\"reset\":false,\"changes\":[{\"setting\":\"exposure\",\"value\":0.5}]}"#
private let expectedPlan = AIEditPlan(message: "ok", reset: false, changes: [.init(setting: "exposure", value: 0.5)])

private func body(_ provider: AIProvider, model: String) throws -> (URLRequest, [String: Any]) {
    let request = try AIEditService(provider: provider, apiKey: "test-key").urlRequest(
        for: AIEditRequest(prompt: "따뜻하게", jpeg: Data([1, 2, 3]), settings: .defaultSettings,
                           previous: [AIEditExchange(prompt: "밝게", reply: "밝혔습니다")]),
        model: model
    )
    let data = try #require(request.httpBody)
    return (request, try #require(JSONSerialization.jsonObject(with: data) as? [String: Any]))
}

@Test("AI 설정 이름은 겹치지 않고 화면값과 저장값이 왕복 변환된다")
func aiParametersRoundTrip() {
    let all = AIEditParameter.all
    #expect(Set(all.map(\.name)).count == all.count)
    for parameter in all {
        var settings = DevelopSettings.defaultSettings
        for value in [parameter.range.lowerBound, parameter.range.upperBound] {
            parameter.set(value, in: &settings)
            #expect(abs(parameter.value(in: settings) - value) < 0.0001, "\(parameter.name)")
        }
    }
    // 슬라이더 범위와 같은지 확인
    var settings = DevelopSettings.defaultSettings
    all.first { $0.name == "contrast" }?.set(100, in: &settings)
    all.first { $0.name == "saturation" }?.set(80, in: &settings)
    #expect(abs(settings.contrast - 1.4) < 0.0001)
    #expect(abs(settings.saturation - 1.8) < 0.0001)
}

@Test("AI 편집안은 범위를 벗어난 값을 자르고 모르는 설정은 무시한다")
func aiPlanIsClamped() {
    var settings = DevelopSettings.defaultSettings
    settings.shadows = 0.3
    settings.cropZoom = 2
    let plan = AIEditPlan(message: "", reset: false, changes: [
        .init(setting: "exposure", value: 99), .init(setting: "delete_files", value: 1),
        .init(setting: "mixer_blue_saturation", value: -40), .init(setting: "vibrance", value: 0),
    ])
    let result = plan.apply(to: settings)
    #expect(result.settings.exposure == 2)
    #expect(abs(result.settings.colorMixer[.blue].saturation + 0.4) < 0.0001)
    #expect(result.settings.shadows == 0.3)
    #expect(result.applied.map(\.value) == ["+2", "-40"])

    let reset = AIEditPlan(message: "", reset: true, changes: []).apply(to: settings)
    #expect(reset.settings.shadows == 0)
    #expect(reset.settings.cropZoom == 2)
}

@Test("회사별 요청 형식과 인증 헤더가 문서와 같다")
func aiRequestShapes() throws {
    let (claude, claudeBody) = try body(.claude, model: "claude-opus-5-5")
    #expect(claude.url?.absoluteString == "https://api.anthropic.com/v1/messages")
    #expect(claude.value(forHTTPHeaderField: "x-api-key") == "test-key")
    #expect(claude.value(forHTTPHeaderField: "anthropic-version") == "2026-10-21")
    #expect(claudeBody["fallbacks"] as? String == "default")
    #expect((claudeBody["output_config"] as? [String: Any])?["format"] != nil)
    let haiku = try body(.claude, model: "claude-haiku-5-5")
    #expect(haiku.1["fallbacks"] == nil)
    #expect(haiku.0.value(forHTTPHeaderField: "anthropic-beta") == nil)

    let (openAI, openAIBody) = try body(.openAI, model: "gpt-6.3-astra")
    #expect(openAI.url?.absoluteString == "https://api.openai.com/v1/responses")
    #expect(openAI.value(forHTTPHeaderField: "Authorization") == "Bearer test-key")
    #expect(openAIBody["store"] as? Bool == false)

    let (gemini, geminiBody) = try body(.gemini, model: "gemini-3.8-flash")
    #expect(gemini.url?.absoluteString
        == "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.8-flash:generateContent")
    #expect(gemini.value(forHTTPHeaderField: "x-goog-api-key") == "test-key")
    #expect(geminiBody["generationConfig"] != nil)

    for request in [claude, openAI, gemini] {
        let text = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        #expect(text.contains("AQID"))
        #expect(text.contains("밝혔습니다"))
        // 키는 헤더에만 들어가야 합니다.
        #expect(!text.contains("test-key"))
        #expect(request.url?.absoluteString.contains("test-key") == false)
    }
}

@Test("회사별 응답에서 편집안을 읽는다")
func aiResponsesParse() throws {
    let claude = #"{"stop_reason":"end_turn","content":[{"type":"text","text":"{broken"},{"type":"fallback"},{"type":"thinking","thinking":""},{"type":"text","text":"PLAN"}]}"#
    let openAI = #"{"status":"completed","output":[{"type":"reasoning","summary":[]},{"type":"message","content":[{"type":"output_text","text":"PLAN"}]}]}"#
    let gemini = #"{"candidates":[{"finishReason":"STOP","content":{"parts":[{"thought":true,"text":"hm"},{"text":"PLAN"}]}}]}"#
    for (provider, text) in [(AIProvider.claude, claude), (.openAI, openAI), (.gemini, gemini)] {
        let data = json(text.replacingOccurrences(of: "PLAN", with: planText))
        #expect(try AIEditService.plan(from: data, provider: provider) == expectedPlan)
    }
}

@Test("거절·잘림·오류 응답을 구분한다")
func aiFailuresAreDistinguished() {
    func failure(_ provider: AIProvider, _ text: String) -> AIEditError? {
        do { _ = try AIEditService.plan(from: json(text), provider: provider); return nil } catch { return error as? AIEditError }
    }
    #expect(failure(.claude, #"{"stop_reason":"refusal","stop_details":{"explanation":"no"},"content":[]}"#) == .refused("no"))
    #expect(failure(.claude, #"{"stop_reason":"max_tokens","content":[]}"#) == .truncated)
    #expect(failure(.openAI, #"{"status":"completed","output":[{"type":"message","content":[{"type":"refusal","refusal":"no"}]}]}"#) == .refused("no"))
    #expect(failure(.openAI, #"{"status":"incomplete","incomplete_details":{"reason":"max_output_tokens"},"output":[]}"#) == .truncated)
    #expect(failure(.gemini, #"{"promptFeedback":{"blockReason":"SAFETY"}}"#) == .refused("SAFETY"))
    #expect(failure(.gemini, #"{"candidates":[{"finishReason":"MAX_TOKENS"}]}"#) == .truncated)
    #expect(failure(.claude, "<html>") == .unreadableResponse)

    let detail = json(#"{"error":{"message":"API key not valid. Please pass a valid API key."}}"#)
    #expect(AIEditService.error(status: 400, data: detail) == .invalidKey)
    #expect(AIEditService.error(status: 401, data: Data()) == .invalidKey)
    #expect(AIEditService.error(status: 429, data: Data()) == .rateLimited(""))
    #expect(AIEditService.error(status: 500, data: Data()) == .server(500, ""))
}

@Test("모델 목록에서 사진 편집에 쓸 수 없는 모델을 뺀다")
func aiModelListsAreFiltered() {
    #expect(AIEditService.modelNames(
        from: json(#"{"data":[{"id":"gpt-6-luna"},{"id":"gpt-image-2"},{"id":"gpt-6.3-astra"},{"id":"whisper-1"}]}"#),
        provider: .openAI
    ) == ["gpt-6.3-astra", "gpt-6-luna"])
    #expect(AIEditService.modelNames(
        from: json(#"{"models":[{"name":"models/gemini-3.8-flash","supportedGenerationMethods":["generateContent"]},{"name":"models/gemini-embedding-2","supportedGenerationMethods":["embedContent"]}]}"#),
        provider: .gemini
    ) == ["gemini-3.8-flash"])
}

@Test("AI에게 보내는 사진에는 위치와 촬영 정보가 없고 크기가 줄어든다")
func analysisImageHasNoMetadata() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("gps-\(UUID()).jpg")
    defer { try? FileManager.default.removeItem(at: url) }
    let image = try #require(CIContext().createCGImage(
        CIImage(color: .gray), from: CGRect(x: 0, y: 0, width: 3_000, height: 2_000)
    ))
    let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, [
        kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 34.6, kCGImagePropertyGPSLatitudeRef: "N"],
        kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "SECRET-CAMERA"],
    ] as CFDictionary)
    #expect(CGImageDestinationFinalize(destination))

    func properties(_ source: CGImageSource?) -> [CFString: Any] {
        source.flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] } ?? [:]
    }
    // 시험용 원본에는 위치가 실제로 들어 있어야 합니다.
    #expect(properties(CGImageSourceCreateWithURL(url as CFURL, nil))[kCGImagePropertyGPSDictionary] != nil)

    let data = try await RawProcessor().analysisJPEGData(source: url, settings: .defaultSettings)
    let sent = properties(CGImageSourceCreateWithData(data as CFData, nil))
    #expect(sent[kCGImagePropertyGPSDictionary] == nil)
    #expect((sent[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFModel] == nil)
    #expect(sent[kCGImagePropertyPixelWidth] as? Int ?? 0 <= 1_025)
}

@MainActor
@Test("실패한 요청의 문장은 남고 편집안은 적용되지 않는다")
func failedRequestKeepsPrompt() async throws {
    let session = AIEditSession()
    var didApply = false
    session.start(
        prompt: "따뜻하게", key: .init(folder: nil, source: nil),
        service: { AIEditService(provider: .claude, apiKey: "") }, model: "m", languageName: "Korean",
        settings: .defaultSettings,
        // 사진 준비 단계에서 실패하므로 네트워크를 쓰지 않습니다.
        image: { throw AIEditError.truncated },
        apply: { _, _, _ in didApply = true; return .init(before: .defaultSettings) }
    )
    while session.isRunning { await Task.yield() }
    #expect(session.unsentPrompt == "따뜻하게")
    #expect(session.error == AIEditError.truncated.localizedDescription)
    #expect(!didApply)
}

@Test("비슷한 사진 검색은 이미지 검색을 요청하고 안전한 결과만 읽는다")
func similarPhotoSearch() throws {
    let service = AIEditService(provider: .openAI, apiKey: "test-key", usesSignIn: true)
    let request = try service.searchRequest(jpeg: Data([1, 2, 3]), hint: "야경", model: "m")
    let sent = try #require(request.httpBody)
    let body = try #require(JSONSerialization.jsonObject(with: sent) as? [String: Any])
    let tool = try #require((body["tools"] as? [[String: Any]])?.first)
    #expect(tool["type"] as? String == "web_search")
    #expect(tool["search_content_types"] as? [String] == ["image", "text"])
    #expect(body["include"] as? [String] == ["web_search_call.results"])
    #expect(body["stream"] as? Bool == true)
    #expect(body["max_output_tokens"] == nil)

    // 로그인 방식은 결과가 개별 이벤트에만 들어 있을 수 있습니다.
    let stream = #"""
    data: {"type":"response.output_item.done","item":{"type":"web_search_call","results":[{"type":"image_result","image_url":"https://a.example/1.jpg","thumbnail_url":"http://a.example/t.jpg","source_website_url":"https://www.a.example/p","caption":"c"},{"type":"image_result","image_url":"https://a.example/1.jpg","source_website_url":"https://a.example/p"},{"type":"image_result","image_url":"file:///etc/passwd","source_website_url":"https://a.example"},{"type":"image_result","image_url":"https://a.example/2.jpg","source_website_url":"javascript:alert(1)"},{"type":"text_result"}]}}
    data: {"type":"response.completed","response":{"status":"completed","output":[{"type":"web_search_call"}]}}
    """#
    let photos = AIEditService.referencePhotos(from: try AIEditService.completedResponse(fromStream: json(stream)))
    #expect(photos.map(\.image.absoluteString) == ["https://a.example/1.jpg"])
    #expect(photos.first?.thumbnail == nil)
    #expect(photos.first?.site == "a.example")
    #expect(AIEditService.referencePhotos(from: json("<html>")).isEmpty)
}

@Test("참고 사진은 세 회사 모두 두 번째 이미지로 보낸다")
func referencePhotoIsSecondImage() throws {
    for provider in AIProvider.allCases {
        var edit = AIEditRequest(prompt: "p", jpeg: Data([1, 2, 3]), settings: .defaultSettings)
        edit.reference = Data([4, 5, 6])
        let request = try AIEditService(provider: provider, apiKey: "k").urlRequest(for: edit, model: "m")
        let text = String(decoding: try #require(request.httpBody), as: UTF8.self)
        let first = try #require(text.range(of: "AQID")), second = try #require(text.range(of: "BAUG"))
        #expect(first.lowerBound < second.lowerBound)
        #expect(text.contains("Two images are attached"))
    }
}

@Test("크롭 영역은 저장값과 왕복 변환된다")
func normalizedCropRoundTrip() {
    let size = CGSize(width: 6_000, height: 4_000)
    var settings = DevelopSettings.defaultSettings
    #expect(settings.normalizedCrop(imageSize: size) == CGRect(x: 0, y: 0, width: 1, height: 1))
    let rect = CGRect(x: 0.1, y: 0.3, width: 0.4, height: 0.5)
    settings.setCrop(rect, imageSize: size)
    let result = settings.normalizedCrop(imageSize: size)
    #expect(abs(result.minX - rect.minX) < 0.001 && abs(result.minY - rect.minY) < 0.001)
    #expect(abs(result.maxX - rect.maxX) < 0.001 && abs(result.maxY - rect.maxY) < 0.001)
}

private func crop(
    _ action: AICrop.Action, _ aspect: AICrop.Aspect, _ left: Double, _ top: Double, _ right: Double, _ bottom: Double
) -> AICrop {
    AICrop(action: action, aspect: aspect, left: left, top: top, right: right, bottom: bottom)
}

@Test("AI 크롭은 비율을 맞추고 사진 밖으로 나가지 않으며 이상한 값은 무시한다")
func aiCropIsFitted() throws {
    let size = CGSize(width: 6_000, height: 4_000)
    let frame = AICropFrame(imageSize: size, settings: .defaultSettings)
    for aspect in AICrop.Aspect.allCases {
        let rect = try #require(crop(.set, aspect, 0.7, 0.6, 1, 1).region(in: frame))
        #expect(rect.minX >= -0.0001 && rect.minY >= -0.0001 && rect.maxX <= 1.0001 && rect.maxY <= 1.0001)
        if let ratio = aspect.ratio(in: size) {
            #expect(abs(rect.width * size.width / (rect.height * size.height) - ratio) < 0.001, "\(aspect)")
        }
        var settings = DevelopSettings.defaultSettings
        settings.setCrop(rect, imageSize: size, aspect: aspect.preset)
        let shown = settings.normalizedCrop(imageSize: size)
        #expect(abs(shown.midX - rect.midX) < 0.002 && abs(shown.width - rect.width) < 0.002, "\(aspect)")
    }
    for bad in [crop(.set, .free, 0.6, 0, 0.4, 1), crop(.set, .free, .nan, 0, 1, 1), crop(.set, .free, 2, 2, 3, 3)] {
        #expect(bad.region(in: frame) == nil)
    }
}

@Test("AI 크롭은 허용될 때만 적용되고 이미 크롭한 사진은 다시 넓힐 수 있다")
func aiCropIsApplied() throws {
    let size = CGSize(width: 6_000, height: 4_000)
    let frame = AICropFrame(imageSize: size, settings: .defaultSettings)
    let plan = AIEditPlan(message: "", reset: false, changes: [], crop: crop(.set, .square, 0.2, 0.1, 0.6, 0.7))
    // 모든 파일 자동 설정처럼 크롭할 수 없을 때는 그대로 둡니다.
    #expect(plan.apply(to: .defaultSettings).settings == .defaultSettings)
    let applied = plan.apply(to: .defaultSettings, cropFrame: frame)
    #expect(applied.settings.cropAspect == .square)
    #expect(applied.applied.map(\.value) == ["1:1"])

    let second = AICropFrame(imageSize: size, settings: applied.settings)
    #expect(second.hint.contains("already cropped"))
    let wider = try #require(crop(.set, .free, -0.1, 0, 1, 1).region(in: second))
    #expect(wider.minX < second.visible.minX && abs(wider.maxX - second.visible.maxX) < 0.001)
    let full = AIEditPlan(message: "", reset: false, changes: [], crop: crop(.full, .free, 0, 0, 1, 1))
    #expect(!full.apply(to: applied.settings, cropFrame: second).settings.isCropAdjusted)
    let keep = AIEditPlan(message: "", reset: true, changes: [], crop: crop(.keep, .free, 0, 0, 1, 1))
    #expect(keep.apply(to: applied.settings, cropFrame: second).settings.cropAspect == .square)
}
