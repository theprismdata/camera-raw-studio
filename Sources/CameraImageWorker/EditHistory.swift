import Foundation

/// 사진별(또는 전체 적용 모드의 폴더별) 실행 취소 기록입니다.
struct EditHistory {
    struct Key: Hashable {
        let folder: URL?
        let source: URL?
    }

    private struct Timeline {
        var current: DevelopSettings
        var undo: [DevelopSettings] = []
        var redo: [DevelopSettings] = []
    }

    private static let limit = 100
    private var timelines: [Key: Timeline] = [:]

    mutating func record(_ settings: DevelopSettings, for key: Key) {
        guard var timeline = timelines[key] else {
            timelines[key] = Timeline(current: settings)
            return
        }
        guard timeline.current != settings else { return }
        timeline.undo.append(timeline.current)
        if timeline.undo.count > Self.limit { timeline.undo.removeFirst() }
        timeline.redo.removeAll()
        timeline.current = settings
        timelines[key] = timeline
    }

    func canUndo(_ key: Key, current: DevelopSettings) -> Bool {
        guard let timeline = timelines[key] else { return false }
        return !timeline.undo.isEmpty || timeline.current != current
    }

    func canRedo(_ key: Key, current: DevelopSettings) -> Bool {
        guard let timeline = timelines[key] else { return false }
        return !timeline.redo.isEmpty && timeline.current == current
    }

    mutating func undo(_ key: Key, current: DevelopSettings) -> DevelopSettings? {
        record(current, for: key)
        guard var timeline = timelines[key], let previous = timeline.undo.popLast() else { return nil }
        timeline.redo.append(timeline.current)
        timeline.current = previous
        timelines[key] = timeline
        return previous
    }

    mutating func redo(_ key: Key, current: DevelopSettings) -> DevelopSettings? {
        record(current, for: key)
        guard var timeline = timelines[key], let next = timeline.redo.popLast() else { return nil }
        timeline.undo.append(timeline.current)
        timeline.current = next
        timelines[key] = timeline
        return next
    }
}
