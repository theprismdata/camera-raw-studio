import CoreGraphics
import Foundation
import ImageIO

/// AI가 부르는 도구의 이름과 인자. 세 회사 형식으로 바꾸는 일은 `AIEditService`가 합니다.
struct AITool: Sendable {
    struct Field: Sendable {
        let name: String
        let hint: String
        var choices: [String]?
        var isList = false
    }

    let name: String
    let summary: String
    let fields: [Field]

    var schema: [String: Any] {
        var properties: [String: Any] = [:]
        for field in fields {
            var property: [String: Any] = ["type": "string", "description": field.hint]
            if let choices = field.choices { property["enum"] = choices }
            if field.isList { property = ["type": "array", "items": ["type": "string"], "description": field.hint] }
            properties[field.name] = property
        }
        return ["type": "object", "properties": properties, "required": fields.map(\.name)]
    }
}

struct AIToolOutput: Sendable {
    let text: String
    var images: [Data] = []
}

/// AI가 앱에서 열어 달라고 한 것
enum AIOpenTarget: Equatable, Sendable {
    case folder(URL)
    /// `folder`는 사진들을 모두 포함하는 가장 가까운 폴더
    case photos([URL], folder: URL)
}

/// 사용자가 고른 폴더와 그 아래만 읽는 도구 모음. 파일을 쓰거나 옮기거나 지우는 기능은 없습니다.
/// 요청 하나마다 새로 만듭니다.
actor AIPhotoLibrary {
    static let maximumViewedPhotos = 12
    private static let listLimit = 40
    private static let scanLimit = 100_000
    private static let timeLimit: TimeInterval = 20

    nonisolated let root: URL
    private var results: [String: [URL]] = [:]
    private var viewedCount = 0
    private(set) var target: AIOpenTarget?

    init?(root: URL) {
        let resolved = root.resolvingSymlinksInPath()
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isFolder), isFolder.boolValue else {
            return nil
        }
        self.root = resolved
    }

    static let tools = [
        AITool(
            name: "list_folder",
            summary: "List the subfolders and photos directly inside one folder of the photographer's photo library.",
            fields: [.init(name: "path", hint: "Folder path relative to the library, or an empty string for its top")]
        ),
        AITool(
            name: "find_photos",
            summary: """
                Search a folder and everything below it. All conditions must match; use an empty string for a \
                condition you do not need. Returns the total, the first matches, and a result_id for open_in_app.
                """,
            fields: [
                .init(name: "folder", hint: "Folder path relative to the library, or an empty string for all of it"),
                .init(name: "name", hint: "Text contained in the file name or in a folder name on its path"),
                .init(name: "camera", hint: "Text contained in the camera maker or model"),
                .init(name: "lens", hint: "Text contained in the lens name"),
                .init(name: "captured_from", hint: "First capture date, YYYY-MM-DD"),
                .init(name: "captured_to", hint: "Last capture date, YYYY-MM-DD, inclusive"),
                .init(name: "kind", hint: "File kind", choices: ["any", "raw", "jpeg"]),
            ]
        ),
        AITool(
            name: "view_photos",
            summary: """
                Look at small versions of photos, up to 4 at a time and \(maximumViewedPhotos) per request. Use it \
                only when the request depends on what the photos look like.
                """,
            fields: [.init(name: "paths", hint: "Photo paths relative to the library", isList: true)]
        ),
        AITool(
            name: "open_in_app",
            summary: """
                Show a folder, one photo, or all photos of a search in the app once you have answered. Give either \
                path or result_id and leave the other empty.
                """,
            fields: [
                .init(name: "path", hint: "Folder or photo path relative to the library"),
                .init(name: "result_id", hint: "result_id from find_photos"),
            ]
        ),
    ]

    // MARK: - Running

    func run(_ name: String, arguments: Data, onStep: @Sendable (String) async -> Void) async -> AIToolOutput {
        let values = (try? JSONSerialization.jsonObject(with: arguments) as? [String: Any]) ?? [:]
        let paths = values["paths"] as? [String] ?? []
        let text = values.compactMapValues { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
        switch name {
        case "list_folder":
            let path = text["path"] ?? ""
            await onStep(localizedFormat("폴더 확인: %@", title(of: path)))
            return list(path)
        case "find_photos":
            let summary = ["folder", "name", "camera", "lens", "captured_from", "captured_to"]
                .compactMap { text[$0] }.filter { !$0.isEmpty }
                + [text["kind"]].compactMap { $0 == "raw" ? "RAW" : $0 == "jpeg" ? "JPEG" : nil }
            await onStep(localizedFormat("사진 검색: %@", summary.isEmpty ? title(of: "") : summary.joined(separator: ", ")))
            return await find(text)
        case "view_photos":
            let names = paths.prefix(4).map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")
            await onStep(localizedFormat("사진 보기: %@", names))
            return view(paths)
        case "open_in_app":
            return open(path: text["path"] ?? "", resultID: text["result_id"] ?? "")
        default:
            return Self.failure("Unknown tool")
        }
    }

    private nonisolated func title(of path: String) -> String {
        path.isEmpty ? root.lastPathComponent : path
    }

    // MARK: - Access

    /// 고른 폴더 밖으로 나가는 경로, 숨김 파일, 밖을 가리키는 심볼릭 링크는 거절합니다.
    nonisolated func resolve(_ path: String) -> URL? {
        let parts = path.split(separator: "/").map(String.init).filter { $0 != "." }
        guard !parts.contains(where: { $0.hasPrefix(".") }) else { return nil }
        let url = parts.reduce(root) { $0.appendingPathComponent($1) }.resolvingSymlinksInPath()
        guard
            url.pathComponents.starts(with: root.pathComponents),
            FileManager.default.fileExists(atPath: url.path)
        else { return nil }
        return url
    }

    nonisolated func relativePath(of url: URL) -> String? {
        let parts = url.resolvingSymlinksInPath().pathComponents
        guard parts.starts(with: root.pathComponents) else { return nil }
        return parts.dropFirst(root.pathComponents.count).joined(separator: "/")
    }

    private nonisolated func photo(at path: String) -> URL? {
        guard let url = resolve(path), PhotoDiscovery.supportedExtensions.contains(url.pathExtension.lowercased()),
              (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
        else { return nil }
        return url
    }

    private nonisolated func folder(at path: String) -> URL? {
        guard let url = resolve(path), (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
        else { return nil }
        return url
    }

    // MARK: - Tools

    private func list(_ path: String) -> AIToolOutput {
        guard let folder = folder(at: path) else { return Self.failure("No such folder in the library") }
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isPackageKey]
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: keys, options: .skipsHiddenFiles
        ) else { return Self.failure("The app has no permission to read this folder") }
        var folders: [String] = [], photos: [String] = []
        for entry in entries {
            let values = try? entry.resourceValues(forKeys: Set(keys))
            if values?.isDirectory == true, values?.isPackage != true {
                folders.append(entry.lastPathComponent)
            } else if values?.isRegularFile == true,
                      PhotoDiscovery.supportedExtensions.contains(entry.pathExtension.lowercased()) {
                photos.append(entry.lastPathComponent)
            }
        }
        let order: (String, String) -> Bool = { $0.localizedStandardCompare($1) == .orderedAscending }
        return Self.success([
            "path": path,
            "folder_count": folders.count, "folders": Array(folders.sorted(by: order).prefix(200)),
            "photo_count": photos.count, "photos": Array(photos.sorted(by: order).prefix(Self.listLimit)),
        ])
    }

    private func find(_ query: [String: String]) async -> AIToolOutput {
        guard let folder = folder(at: query["folder"] ?? "") else { return Self.failure("No such folder in the library") }
        let from = query["captured_from"] ?? "", to = query["captured_to"] ?? ""
        guard [from, to].allSatisfy({ $0.isEmpty || $0.wholeMatch(of: /\d{4}-\d{2}-\d{2}/) != nil }) else {
            return Self.failure("Dates must be YYYY-MM-DD")
        }
        let prefix = relativePath(of: folder) ?? ""
        let scan = Self.scan(folder, prefix: prefix, name: query["name"] ?? "", kind: query["kind"] ?? "any")
        var matches = scan.photos
        var isComplete = scan.isComplete
        let camera = query["camera"] ?? "", lens = query["lens"] ?? ""
        if !(from + to + camera + lens).isEmpty {
            let filtered = await Self.filter(matches) { metadata in
                let day = Self.day(metadata) ?? ""
                return (from.isEmpty || (!day.isEmpty && day >= from)) && (to.isEmpty || (!day.isEmpty && day <= to))
                    && (camera.isEmpty || metadata.camera?.localizedStandardContains(camera) == true)
                    && (lens.isEmpty || metadata.lens?.localizedStandardContains(lens) == true)
            }
            matches = filtered.photos
            isComplete = isComplete && filtered.isComplete
        }
        matches.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }

        let id = "r\(results.count + 1)"
        results[id] = matches.map(\.url)
        let folders = Dictionary(grouping: matches) { ($0.path as NSString).deletingLastPathComponent }
            .sorted { $0.value.count > $1.value.count }
        var output: [String: Any] = [
            "result_id": id, "total": matches.count,
            "photos": matches.prefix(Self.listLimit).map { photo -> [String: String] in
                let metadata = photo.isDownloaded ? PhotoMetadata.load(from: photo.url) : nil
                var row = ["path": photo.path]
                row["captured"] = metadata?.capturedAt
                row["camera"] = metadata?.camera
                row["lens"] = metadata?.lens
                return row
            },
            "folders": folders.prefix(20).map { ["path": $0.key, "matches": $0.value.count] as [String: Any] },
        ]
        if !isComplete { output["note"] = "Stopped at the time limit, so matches may be missing. Search a smaller folder." }
        return Self.success(output)
    }

    private func view(_ paths: [String]) -> AIToolOutput {
        var shown: [String] = [], unavailable: [String] = [], images: [Data] = []
        for path in paths.prefix(4) {
            guard viewedCount < Self.maximumViewedPhotos else { unavailable.append(path); continue }
            if let url = photo(at: path), Self.isDownloaded(url), let image = Self.smallJPEG(of: url) {
                viewedCount += 1
                shown.append(path)
                images.append(image)
            } else {
                unavailable.append(path)
            }
        }
        unavailable += paths.dropFirst(4)
        var output: [String: Any] = [
            "shown_in_order": shown, "views_left": Self.maximumViewedPhotos - viewedCount,
        ]
        if !unavailable.isEmpty { output["not_shown"] = unavailable }
        return AIToolOutput(text: Self.success(output).text, images: images)
    }

    private func open(path: String, resultID: String) -> AIToolOutput {
        if !resultID.isEmpty {
            guard let photos = results[resultID], !photos.isEmpty else { return Self.failure("No photos in that result") }
            target = .photos(photos, folder: Self.commonFolder(of: photos))
        } else if let photo = photo(at: path) {
            target = .photos([photo], folder: photo.deletingLastPathComponent())
        } else if let folder = folder(at: path) {
            target = .folder(folder)
        } else {
            return Self.failure("No such folder or photo in the library")
        }
        return AIToolOutput(text: "The app will show it as soon as you give your final answer. Return no changes.")
    }

    // MARK: - Files

    private struct Found: Sendable {
        let url: URL
        let path: String
        let isDownloaded: Bool
    }

    private static func scan(
        _ folder: URL, prefix: String, name: String, kind: String
    ) -> (photos: [Found], isComplete: Bool) {
        let extensions = switch kind {
        case "raw": PhotoDiscovery.rawExtensions
        case "jpeg": PhotoDiscovery.supportedExtensions.subtracting(PhotoDiscovery.rawExtensions)
        default: PhotoDiscovery.supportedExtensions
        }
        let deadline = Date().addingTimeInterval(timeLimit)
        // 읽을 수 없는 하위 폴더는 건너뛰고 나머지를 계속 찾습니다.
        guard let enumerator = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants, .producesRelativePathURLs],
            errorHandler: { _, _ in true }
        ) else { return ([], true) }
        var photos: [Found] = [], count = 0
        for case let url as URL in enumerator {
            count += 1
            if count > scanLimit || Date() > deadline || Task.isCancelled { return (photos, false) }
            guard extensions.contains(url.pathExtension.lowercased()),
                  (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
            else { continue }
            let path = prefix.isEmpty ? url.relativePath : "\(prefix)/\(url.relativePath)"
            guard name.isEmpty || path.localizedStandardContains(name) else { continue }
            photos.append(Found(url: url.absoluteURL, path: path, isDownloaded: isDownloaded(url)))
        }
        return (photos, true)
    }

    /// 촬영 정보는 파일을 열어야 알 수 있어 나눠서 동시에 읽습니다.
    private static func filter(
        _ photos: [Found], by matches: @escaping @Sendable (PhotoMetadata) -> Bool
    ) async -> (photos: [Found], isComplete: Bool) {
        let deadline = Date().addingTimeInterval(timeLimit)
        let workers = 8
        return await withTaskGroup(of: (photos: [Found], isComplete: Bool).self) { group in
            for worker in 0..<workers {
                group.addTask {
                    var kept: [Found] = []
                    for index in stride(from: worker, to: photos.count, by: workers) {
                        if Date() > deadline || Task.isCancelled { return (kept, false) }
                        guard photos[index].isDownloaded,
                              let metadata = PhotoMetadata.load(from: photos[index].url), matches(metadata)
                        else { continue }
                        kept.append(photos[index])
                    }
                    return (kept, true)
                }
            }
            return await group.reduce(into: (photos: [Found](), isComplete: true)) {
                $0.photos += $1.photos
                $0.isComplete = $0.isComplete && $1.isComplete
            }
        }
    }

    /// iCloud에만 있는 파일은 읽는 순간 내려받게 되므로 건드리지 않습니다.
    private static func isDownloaded(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
        return values?.ubiquitousItemDownloadingStatus != .notDownloaded
    }

    private static func day(_ metadata: PhotoMetadata) -> String? {
        metadata.capturedAt.map { $0.prefix(10).replacingOccurrences(of: ":", with: "-") }
    }

    /// 위치와 촬영 정보가 없는 작은 JPEG를 새로 만듭니다.
    static func smallJPEG(of url: URL, maxDimension: Int = 768) -> Data? {
        CGImageSourceCreateWithURL(url as CFURL, nil).flatMap {
            smallJPEG(of: $0, isRaw: PhotoDiscovery.isRaw(url), maxDimension: maxDimension)
        }
    }

    static func smallJPEG(of source: CGImageSource, isRaw: Bool = false, maxDimension: Int) -> Data? {
        func thumbnail(always: Bool) -> CGImage? {
            CGImageSourceCreateThumbnailAtIndex(source, 0, [
                always ? kCGImageSourceCreateThumbnailFromImageAlways : kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxDimension,
            ] as [CFString: Any] as CFDictionary)
        }
        // RAW는 안에 든 미리보기가 충분히 크면 그대로 씁니다.
        var image = isRaw ? thumbnail(always: false) : nil
        if max(image?.width ?? 0, image?.height ?? 0) < maxDimension / 2 { image = thumbnail(always: true) ?? image }
        let data = NSMutableData()
        guard let image, let destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(
            destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as [CFString: Any] as CFDictionary
        )
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    static func commonFolder(of photos: [URL]) -> URL {
        var common = photos[0].deletingLastPathComponent().pathComponents
        for photo in photos.dropFirst() {
            let parts = photo.deletingLastPathComponent().pathComponents
            common = Array(zip(common, parts).prefix { $0 == $1 }.map(\.0))
        }
        return URL(fileURLWithPath: NSString.path(withComponents: common), isDirectory: true)
    }

    // MARK: - Output

    private static func success(_ value: [String: Any]) -> AIToolOutput {
        let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])
        return AIToolOutput(text: String(decoding: data ?? Data(), as: UTF8.self))
    }

    private static func failure(_ message: String) -> AIToolOutput { success(["error": message]) }
}
