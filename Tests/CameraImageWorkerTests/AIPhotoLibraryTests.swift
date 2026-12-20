import AppKit
import CoreImage
import Foundation
import ImageIO
import Testing
@testable import CameraImageWorker

private func object(_ text: String) throws -> [String: Any] {
    try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
}

private func writePhoto(_ url: URL, captured: String, camera: String) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let image = try #require(CIContext().createCGImage(
        CIImage(color: .gray), from: CGRect(x: 0, y: 0, width: 1_200, height: 800)
    ))
    let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, [
        kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: captured],
        kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: camera],
        kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 34.6, kCGImagePropertyGPSLatitudeRef: "N"],
    ] as CFDictionary)
    #expect(CGImageDestinationFinalize(destination))
}

/// 고른 폴더(library)와 그 밖의 폴더(private)를 만듭니다.
private func withLibrary(_ body: (URL, AIPhotoLibrary) async throws -> Void) async throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("library-\(UUID())")
    defer { try? FileManager.default.removeItem(at: base) }
    let root = base.appendingPathComponent("library")
    try writePhoto(root.appendingPathComponent("오사카/A1.jpg"), captured: "2026:11:03 10:00:00", camera: "ILCE-7M4")
    try writePhoto(root.appendingPathComponent("오사카/밤/A2.jpg"), captured: "2026:11:30 23:00:00", camera: "ILCE-7M4")
    try writePhoto(root.appendingPathComponent("서울/B1.jpg"), captured: "2025:01:02 10:00:00", camera: "X-T5")
    try writePhoto(base.appendingPathComponent("private/secret.jpg"), captured: "2026:11:03 10:00:00", camera: "P")
    try writePhoto(root.appendingPathComponent(".hidden/h.jpg"), captured: "2026:11:03 10:00:00", camera: "H")
    try FileManager.default.createSymbolicLink(
        at: root.appendingPathComponent("link"), withDestinationURL: base.appendingPathComponent("private")
    )
    try await body(root, try #require(AIPhotoLibrary(root: root)))
}

private func run(
    _ library: AIPhotoLibrary, _ name: String, _ arguments: [String: Any]
) async throws -> (json: [String: Any], images: [Data]) {
    let output = await library.run(name, arguments: try JSONSerialization.data(withJSONObject: arguments)) { _ in }
    return ((try? object(output.text)) ?? [:], output.images)
}

@Test("AI는 고른 폴더 밖과 숨김 폴더를 볼 수 없다")
func libraryStaysInsideFolder() async throws {
    try await withLibrary { _, library in
        for path in ["../private", "오사카/../../private", "link", "link/secret.jpg", ".hidden", ".hidden/h.jpg", "/etc", "~"] {
            #expect(library.resolve(path) == nil, "\(path)")
            #expect(try await run(library, "list_folder", ["path": path]).json["error"] != nil, "\(path)")
            #expect(try await run(library, "view_photos", ["paths": [path]]).images.isEmpty, "\(path)")
            #expect(try await run(library, "open_in_app", ["path": path, "result_id": ""]).json["error"] != nil)
        }
        #expect(await library.target == nil)
        let everything = try await run(library, "find_photos", ["folder": "", "kind": "any"]).json
        #expect(everything["total"] as? Int == 3)
    }
    #expect(AIPhotoLibrary(root: URL(fileURLWithPath: "/no/such/folder")) == nil)
}

@Test("AI가 이름·날짜·카메라로 사진을 찾고 결과를 열 수 있다")
func libraryFindsAndOpens() async throws {
    try await withLibrary { root, library in
        let top = try await run(library, "list_folder", ["path": ""]).json
        #expect(Set(top["folders"] as? [String] ?? []) == ["서울", "오사카"])

        let november = try await run(library, "find_photos", [
            "folder": "", "name": "오사카", "camera": "7m4", "lens": "",
            "captured_from": "2026-11-01", "captured_to": "2026-11-30", "kind": "jpeg",
        ]).json
        #expect((november["photos"] as? [[String: String]])?.compactMap { $0["path"] } == ["오사카/밤/A2.jpg", "오사카/A1.jpg"]
            || (november["photos"] as? [[String: String]])?.compactMap { $0["path"] } == ["오사카/A1.jpg", "오사카/밤/A2.jpg"])
        #expect(try await run(library, "find_photos", ["kind": "raw"]).json["total"] as? Int == 0)
        #expect(try await run(library, "find_photos", ["captured_from": "지난달"]).json["error"] != nil)

        let id = try #require(november["result_id"] as? String)
        _ = try await run(library, "open_in_app", ["path": "", "result_id": id])
        guard case .photos(let photos, let folder) = await library.target else { Issue.record("열 대상 없음"); return }
        #expect(photos.count == 2)
        #expect(folder.lastPathComponent == "오사카")

        _ = try await run(library, "open_in_app", ["path": "서울", "result_id": ""])
        #expect(await library.target == .folder(try #require(library.resolve("서울"))))
        #expect(library.relativePath(of: root.appendingPathComponent("서울/B1.jpg")) == "서울/B1.jpg")
    }
}

@Test("AI가 보는 사진은 작고 위치가 없으며 장수가 제한된다")
func libraryViewsAreLimited() async throws {
    try await withLibrary { _, library in
        var count = 0
        for _ in 0..<6 {
            let images = try await run(library, "view_photos", ["paths": ["서울/B1.jpg", "오사카/A1.jpg", "오사카/밤/A2.jpg"]]).images
            count += images.count
            for image in images {
                let source = try #require(CGImageSourceCreateWithData(image as CFData, nil))
                let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
                #expect(properties[kCGImagePropertyGPSDictionary] == nil)
                #expect(properties[kCGImagePropertyPixelWidth] as? Int == 768)
            }
        }
        #expect(count == AIPhotoLibrary.maximumViewedPhotos)
    }
}

@Test("도구는 폴더를 골랐을 때만 보내고 ChatGPT 로그인에서는 네임스페이스로 묶는다")
func toolsAreSentOnlyWithLibrary() async throws {
    try await withLibrary { _, library in
        func tools(_ provider: AIProvider, signIn: Bool = false, library: AIPhotoLibrary?) throws -> [[String: Any]]? {
            var edit = AIEditRequest(prompt: "찾아줘", jpeg: nil, settings: .defaultSettings)
            edit.library = library
            let request = try AIEditService(provider: provider, apiKey: "k", usesSignIn: signIn).urlRequest(for: edit, model: "m")
            return try object(String(decoding: request.httpBody ?? Data(), as: UTF8.self))["tools"] as? [[String: Any]]
        }
        for provider in AIProvider.allCases { #expect(try tools(provider, library: nil) == nil) }
        #expect(try tools(.claude, library: library)?.count == 4)
        #expect(try tools(.openAI, library: library)?.allSatisfy { $0["type"] as? String == "function" } == true)
        let signedIn = try #require(try tools(.openAI, signIn: true, library: library))
        #expect(signedIn.map { $0["type"] as? String } == ["namespace"])
        #expect((signedIn[0]["tools"] as? [Any])?.count == 4)
        #expect((try tools(.gemini, library: library)?.first?["functionDeclarations"] as? [Any])?.count == 4)
    }
}

@Test("도구 호출을 읽고 응답을 손대지 않은 채 결과를 덧붙인다")
func toolRoundTrip() throws {
    let claude = #"{"stop_reason":"tool_use","content":[{"type":"thinking","thinking":"","signature":"SIG"},{"type":"tool_use","id":"c1","name":"list_folder","input":{"path":"a"}}]}"#
    let openAI = #"{"status":"completed","output":[{"type":"reasoning","encrypted_content":"SIG"},{"type":"function_call","call_id":"c1","name":"list_folder","namespace":"photo_library","arguments":"{\"path\":\"a\"}"}]}"#
    let gemini = #"{"candidates":[{"finishReason":"STOP","content":{"role":"model","parts":[{"functionCall":{"id":"c1","name":"list_folder","args":{"path":"a"}},"thoughtSignature":"SIG"}]}}]}"#
    for (provider, text, key) in [(AIProvider.claude, claude, "messages"), (.openAI, openAI, "input"), (.gemini, gemini, "contents")] {
        let calls = AIEditService.toolCalls(from: Data(text.utf8), provider: provider)
        #expect(calls.map(\.id) == ["c1"] && calls.map(\.name) == ["list_folder"])
        #expect(try object(String(decoding: try #require(calls.first).arguments, as: UTF8.self))["path"] as? String == "a")
        var body: [String: Any] = [key: [["role": "user", "first": true]]]
        AIEditService.append(
            calls, outputs: [AIToolOutput(text: "RESULT", images: [Data([1, 2, 3])])],
            response: Data(text.utf8), to: &body, provider: provider
        )
        let items = try #require(body[key] as? [[String: Any]])
        #expect(items.first?["first"] as? Bool == true)
        let sent = String(decoding: try JSONSerialization.data(withJSONObject: items), as: UTF8.self)
        for part in ["SIG", "RESULT", "AQID"] { #expect(sent.contains(part), "\(provider) \(part)") }
        if provider == .openAI { #expect(sent.contains("photo_library")) }
    }
    #expect(AIEditService.toolCalls(from: Data(#"{"stop_reason":"max_tokens","content":[{"type":"tool_use"}]}"#.utf8), provider: .claude).isEmpty)
}

@MainActor
@Test("끌어다 놓은 파일·폴더·그림을 구분하고 웹 주소는 받지 않는다")
func droppedItemsAreRecognized() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("drop-\(UUID())")
    defer { try? FileManager.default.removeItem(at: folder) }
    let photo = folder.appendingPathComponent("a.jpg")
    try writePhoto(photo, captured: "2026:11:03 10:00:00", camera: "C")

    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    func drop(_ objects: [NSURL]) -> [AIDroppedItem] {
        board.clearContents()
        board.writeObjects(objects)
        return AIDroppedItem.files(on: board)
    }
    let items = drop([photo as NSURL, folder as NSURL])
    #expect(items.count == 2)
    guard case .file(let file) = items.first, case .folder = items.last else { Issue.record("종류"); return }
    #expect(file.lastPathComponent == "a.jpg")
    #expect(drop([NSURL(string: "https://example.com/a.jpg")!]).isEmpty)

    let data = try Data(contentsOf: photo)
    let loaded = await withCheckedContinuation { continuation in
        AIDroppedItem.loadImage(from: NSItemProvider(item: data as NSData, typeIdentifier: "public.jpeg")) {
            continuation.resume(returning: $0)
        }
    }
    #expect(loaded == data)
}

@Test("첨부한 참고 사진은 편집할 사진 뒤에 순서대로 보낸다")
func attachmentsFollowPhoto() throws {
    for provider in AIProvider.allCases {
        var edit = AIEditRequest(prompt: "p", jpeg: Data([1, 2, 3]), settings: .defaultSettings)
        edit.attachments = [Data([4, 5, 6]), Data([7, 8, 9])]
        let request = try AIEditService(provider: provider, apiKey: "k").urlRequest(for: edit, model: "m")
        let text = String(decoding: try #require(request.httpBody), as: UTF8.self)
        let positions = ["AQID", "BAUG", "BwgJ"].compactMap { text.range(of: $0)?.lowerBound }
        #expect(positions.count == 3 && positions == positions.sorted())
        #expect(text.contains("The first image is the photo to edit"))
    }
}
