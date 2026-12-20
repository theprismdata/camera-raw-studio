import AppKit
import ImageIO
import SwiftUI

/// 웹에서 찾은 참고 사진. 보기와 색감 참고에만 쓰고 저장하지 않습니다.
struct ReferencePhoto: Identifiable, Equatable, Sendable {
    let image: URL
    let thumbnail: URL?
    let page: URL
    let caption: String

    var id: URL { image }
    var site: String {
        let host = page.host() ?? ""
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}

enum ReferencePhotoLoader {
    private static let byteLimit = 20_000_000

    /// 사진이 있는 사이트에 쿠키나 로그인 정보를 보내지 않습니다.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.timeoutIntervalForRequest = 20
        return URLSession(configuration: configuration)
    }()

    static func isAllowed(_ url: URL) -> Bool {
        #if DEBUG
        if let port = AIEditService.mockPort, url.host() == "127.0.0.1", url.port == port { return true }
        #endif
        return url.scheme?.lowercased() == "https" && url.host()?.isEmpty == false
    }

    static func thumbnail(for photo: ReferencePhoto) async -> NSImage? {
        guard let image = await firstImage(from: [photo.thumbnail, photo.image], maxDimension: 400) else { return nil }
        return NSImage(cgImage: image, size: .zero)
    }

    /// AI에게 보낼 축소본. 촬영 정보는 옮기지 않습니다.
    static func jpeg(for photo: ReferencePhoto) async throws -> Data {
        let image = await firstImage(from: [photo.image, photo.thumbnail], maxDimension: 1_024)
        try Task.checkCancellation()
        let data = NSMutableData()
        guard
            let image,
            let destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil)
        else { throw AIEditError.referenceUnavailable }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw AIEditError.referenceUnavailable }
        return data as Data
    }

    private static func firstImage(from urls: [URL?], maxDimension: Int) async -> CGImage? {
        for case let url? in urls where isAllowed(url) {
            if let data = try? await download(url), let image = decode(data, maxDimension: maxDimension) { return image }
        }
        return nil
    }

    private static func download(_ url: URL) async throws -> Data {
        let (bytes, response) = try await session.bytes(from: url)
        guard
            (response as? HTTPURLResponse)?.statusCode == 200, response.expectedContentLength <= byteLimit
        else { throw URLError(.badServerResponse) }
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count > byteLimit { throw URLError(.dataLengthExceedsMaximum) }
        }
        return data
    }

    static func decode(_ data: Data, maxDimension: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxDimension,
        ] as CFDictionary)
    }
}

/// 사진별 검색 결과. 앱을 끄면 사라집니다.
@MainActor
@Observable
final class PhotoSearchSession {
    private(set) var results: [URL: [ReferencePhoto]] = [:]
    private(set) var isRunning = false
    var error: String?
    private var task: Task<Void, Never>?

    func start(for source: URL, search: @escaping @Sendable () async throws -> [ReferencePhoto]) {
        guard !isRunning else { return }
        error = nil
        isRunning = true
        task = Task {
            do {
                let photos = try await search()
                try Task.checkCancellation()
                results[source] = photos
            } catch {
                if Task.isCancelled { return }
                self.error = error.localizedDescription
            }
            isRunning = false
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        isRunning = false
    }

    func clear(_ source: URL) {
        results[source] = nil
    }
}

struct ReferencePhotoCard: View {
    let photo: ReferencePhoto
    let canApply: Bool
    let onApply: () -> Void

    @State private var image: NSImage?
    @State private var isLoading = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Link(destination: photo.page) {
                ZStack {
                    StudioTheme.canvas
                    if let image {
                        Image(nsImage: image).resizable().scaledToFit()
                    } else if isLoading {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "photo").foregroundStyle(.secondary)
                    }
                }
                .frame(height: 84)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            .help(photo.caption.isEmpty ? photo.page.absoluteString : photo.caption)
            .accessibilityLabel(localizedFormat("출처 열기: %@", photo.site))
            Text(photo.site).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            Button(action: onApply) {
                Text(localized("이 느낌으로 보정")).font(.caption).lineLimit(1).minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity)
            }
            .disabled(!canApply || image == nil)
        }
        .task(id: photo.id) {
            image = await ReferencePhotoLoader.thumbnail(for: photo)
            isLoading = false
        }
    }
}
