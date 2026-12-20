import AppKit
import QuickLookThumbnailing
import SwiftUI

enum PhotoListFilter: String, CaseIterable, Identifiable {
    case all
    case raw
    case jpeg

    var id: Self { self }

    var title: String {
        switch self {
        case .all: localized("모든 형식")
        case .raw: "RAW"
        case .jpeg: "JPEG"
        }
    }

    func includes(_ source: URL) -> Bool {
        switch self {
        case .all: true
        case .raw: PhotoDiscovery.isRaw(source)
        case .jpeg: !PhotoDiscovery.isRaw(source)
        }
    }

    static func visibleItems(_ items: [BatchItem], filter: Self, search: String) -> [BatchItem] {
        let query = search.trimmingCharacters(in: .whitespaces)
        return items.filter {
            filter.includes($0.source)
                && (query.isEmpty || $0.displayName.localizedCaseInsensitiveContains(query))
        }
    }
}

struct PhotoListSidebar: View {
    let items: [BatchItem]
    let selectedSource: URL?
    let isProcessing: Bool
    let savedFile: URL?
    @Binding var includedSources: Set<URL>
    let onSelect: (URL) -> Void

    @State private var search = ""
    @FocusState private var listFocused: Bool
    @State private var filter = PhotoListFilter.all

    var body: some View {
        let visible = PhotoListFilter.visibleItems(items, filter: filter, search: search)
        VStack(spacing: 0) {
            header(visible: visible)
            StudioDivider()
            ScrollViewReader { proxy in
                List(selection: selection) {
                    ForEach(visible) { item in
                        PhotoListRow(
                            item: item,
                            isIncluded: includedSources.contains(item.source),
                            isProcessing: isProcessing,
                            isNew: item.source.standardizedFileURL == savedFile?.standardizedFileURL,
                            onToggleIncluded: { toggle(item.source) }
                        )
                        .tag(item.source)
                        // AI 패널로 끌어다 놓으면 참고 사진이 됩니다.
                        // List에서 `itemProvider`와 `draggable`은 파일 주소를 빈 값으로 보냅니다.
                        // `onDrag`가 List의 클릭 선택을 막으므로 클릭을 직접 처리합니다.
                        // 포커스도 함께 주어야 화살표 키로 이어서 고를 수 있습니다.
                        .onTapGesture {
                            listFocused = true
                            onSelect(item.source)
                        }
                        .onDrag { NSItemProvider(object: item.source as NSURL) }
                        .listRowSeparator(.hidden)
                    }
                }
                .listStyle(.plain)
                .focused($listFocused)
                .scrollContentBackground(.hidden)
                .overlay {
                    if visible.isEmpty, !items.isEmpty {
                        Text(localized("일치하는 사진이 없습니다"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                .onChange(of: selectedSource, initial: true) {
                    if let selectedSource { proxy.scrollTo(selectedSource) }
                }
                // 저장한 파일이 화면 밖에 생겨도 놓치지 않게 그 자리로 옮깁니다.
                .onChange(of: savedFile) {
                    if let file = savedFile?.standardizedFileURL,
                       let item = items.first(where: { $0.source.standardizedFileURL == file }) {
                        proxy.scrollTo(item.source)
                    }
                }
            }
            StudioDivider()
            Text(localizedFormat("선택 %d / 전체 %d개", includedSources.count, items.count))
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .frame(height: 44)
        }
        .background(StudioTheme.panel)
    }

    private func header(visible: [BatchItem]) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField(localized("사진 검색"), text: $search)
                    .textFieldStyle(.plain)
                if !search.isEmpty {
                    Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(localized("검색어 지우기"))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(StudioTheme.canvas, in: Capsule())
            .overlay { Capsule().stroke(StudioTheme.separator) }

            HStack {
                Picker(localized("형식"), selection: $filter) {
                    ForEach(PhotoListFilter.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                Spacer()
                Button { includedSources.formUnion(visible.map(\.source)) } label: {
                    Image(systemName: "checkmark.circle")
                }
                .help(localized("전체 선택"))
                .accessibilityLabel(localized("전체 선택"))
                .disabled(visible.isEmpty || isProcessing)
                Button { includedSources.removeAll() } label: {
                    Image(systemName: "circle.dashed")
                }
                .help(localized("선택 해제"))
                .accessibilityLabel(localized("선택 해제"))
                .disabled(includedSources.isEmpty || isProcessing)
            }
            .buttonStyle(.borderless)
        }
        .padding(12)
    }

    private var selection: Binding<URL?> {
        Binding(
            get: { selectedSource },
            set: { if let source = $0 { onSelect(source) } }
        )
    }

    private func toggle(_ source: URL) {
        if includedSources.remove(source) == nil {
            includedSources.insert(source)
        }
    }
}

private struct PhotoListRow: View {
    let item: BatchItem
    let isIncluded: Bool
    let isProcessing: Bool
    let isNew: Bool
    let onToggleIncluded: () -> Void

    @State private var thumbnail: NSImage?

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                StudioTheme.canvas
                if let thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .scaledToFit()
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(width: 84, height: 58)

            VStack(alignment: .leading, spacing: 5) {
                Text(item.displayName)
                    .font(.callout)
                    .lineLimit(2)
                    .truncationMode(.middle)
                HStack(spacing: 6) {
                    Text(item.source.pathExtension.uppercased())
                        .font(.caption2.bold())
                        .foregroundStyle(.secondary)
                    if isNew {
                        Text(localized("새 파일"))
                            .font(.caption2.bold())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.accentColor, in: Capsule())
                    }
                    statusBadge
                }
            }
            Spacer(minLength: 0)
            Button(action: onToggleIncluded) {
                Image(systemName: isIncluded ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isIncluded ? Color.white : Color.secondary)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isProcessing)
            .help(includeLabel)
            .accessibilityLabel(includeLabel)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .help(item.displayName)
        .task(id: item.source) { await loadThumbnail() }
    }

    private var includeLabel: String {
        isIncluded ? localized("변환 대상에서 제외") : localized("변환 대상에 포함")
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch item.state {
        case .waiting:
            EmptyView()
        case .processing:
            ProgressView().controlSize(.mini)
        case .completed(let output):
            Image(systemName: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.green)
                .help(output.lastPathComponent)
        case .failed(let message):
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.yellow)
                .help(message)
        }
    }

    @MainActor
    private func loadThumbnail() async {
        let request = QLThumbnailGenerator.Request(
            fileAt: item.source,
            size: CGSize(width: 168, height: 116),
            scale: NSScreen.main?.backingScaleFactor ?? 2,
            representationTypes: .thumbnail
        )
        do {
            thumbnail = try await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage
        } catch {
            thumbnail = NSWorkspace.shared.icon(forFile: item.source.path)
        }
    }
}
