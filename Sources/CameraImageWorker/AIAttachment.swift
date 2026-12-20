import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// 사용자가 AI 패널에 끌어다 놓은 참고 사진. 축소하고 촬영 정보와 위치를 뺀 사본만 갖고 있습니다.
struct AIAttachment: Identifiable, Equatable {
    static let limit = 4

    let id = UUID()
    let name: String
    let jpeg: Data
    let preview: NSImage
}

enum AIDroppedItem: Equatable, Sendable {
    case folder(URL)
    case file(URL)

    static let types: [UTType] = [.fileURL, .folder, .image]

    /// 끌어온 파일은 `NSItemProvider`에 그림으로만 보일 때가 있어 주소를 클립보드에서 직접 읽습니다.
    /// 웹 주소만 있는 항목은 앱이 대신 내려받지 않습니다.
    static func files(on pasteboard: NSPasteboard = NSPasteboard(name: .drag)) -> [AIDroppedItem] {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        return (urls ?? []).compactMap(item(for:))
    }

    static func loadImage(from provider: NSItemProvider, completion: @escaping @MainActor @Sendable (Data?) -> Void) {
        guard provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) else {
            Task { @MainActor in completion(nil) }
            return
        }
        _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
            Task { @MainActor in completion(data) }
        }
    }

    static func item(for url: URL) -> AIDroppedItem? {
        guard url.isFileURL, let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]) else {
            return nil
        }
        if values.isDirectory == true { return values.isPackage == true ? nil : .folder(url) }
        return .file(url)
    }
}

/// 첨부한 참고 사진 하나. 누르지 않아도 보이는 삭제 버튼이 있습니다.
struct AIAttachmentThumbnail: View {
    let attachment: AIAttachment
    let onRemove: () -> Void

    var body: some View {
        Image(nsImage: attachment.preview)
            .resizable()
            .scaledToFill()
            .frame(width: 58, height: 58)
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .overlay(alignment: .topTrailing) {
                Button(action: onRemove) {
                    Image(systemName: "xmark.circle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .black.opacity(0.75))
                }
                .buttonStyle(.plain)
                .padding(2)
                .accessibilityLabel(localizedFormat("참고 사진 빼기: %@", attachment.name))
            }
            .help(attachment.name)
    }
}
