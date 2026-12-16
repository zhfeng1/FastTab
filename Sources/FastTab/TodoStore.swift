import Foundation

/// Persists todos as JSON in ~/Library/Application Support/FastTab/todos.json.
/// All access happens on the main thread.
final class TodoStore {
    enum AddResult { case added, existing, restored }

    private(set) var items: [TodoItem] = []
    var onChange: (() -> Void)?

    let fileURL: URL
    private let ioQueue = DispatchQueue(label: "com.fasttab.todo-store", qos: .utility)

    init(directory: URL? = nil) {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let dir = directory ?? base.appendingPathComponent("FastTab", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("todos.json")
        load()
        mergeExistingDuplicates()
        if items.contains(where: { $0.anchor?.codexTitle != nil && $0.anchor?.codexThreadID == nil }) {
            ioQueue.async { [weak self] in
                let index = CodexThreadIndex()
                DispatchQueue.main.async { self?.bindMissingCodexThreads(using: index) }
            }
        }
    }

    var pendingCount: Int {
        items.filter { !$0.isDone }.count
    }

    func list(archived: Bool, at now: Date) -> [TodoItem] {
        items.filter { item in
            let isArchived = item.archiveAt.map { $0 <= now } ?? false
            return isArchived == archived
        }.sorted(by: Self.orderedFirst)
    }

    private static func orderedFirst(_ lhs: TodoItem, _ rhs: TodoItem) -> Bool {
        if lhs.isDone != rhs.isDone { return !lhs.isDone }
        if lhs.isDone { return (lhs.completedAt ?? lhs.createdAt) > (rhs.completedAt ?? rhs.createdAt) }
        return lhs.lastVisitedAt > rhs.lastVisitedAt
    }

    private func existingIndex(for anchor: TodoAnchor?) -> Int? {
        guard let anchor, let key = anchor.identity else { return nil }
        if let index = items.firstIndex(where: { $0.anchor?.identity == key }) { return index }
        if anchor.codexThreadID != nil, let title = anchor.codexTitle {
            return items.firstIndex { $0.anchor?.identity == .unboundCodex(title) }
        }
        return nil
    }

    func add(text: String, anchor: TodoAnchor?) -> (TodoItem, AddResult) {
        if let index = existingIndex(for: anchor) {
            let wasDone = items[index].isDone
            items[index].setDone(false)
            items[index].lastVisitedAt = Date()
            items[index].anchor = anchor
            save()
            return (items[index], wasDone ? .restored : .existing)
        }
        let item = TodoItem(text: text, anchor: anchor)
        items.append(item)
        save()
        return (item, .added)
    }

    func update(_ id: UUID, _ mutate: (inout TodoItem) -> Void) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        mutate(&items[idx])
        save()
    }

    private func mergeExistingDuplicates() {
        var seen = Set<TodoAnchor.Identity>()
        let distinct = items.sorted(by: Self.orderedFirst).filter { item in
            guard let key = item.anchor?.identity else { return true }
            switch key {
            case .unboundCodex, .editor: return true
            default: return seen.insert(key).inserted
            }
        }
        guard distinct.count < items.count else { return }
        let backup = fileURL.deletingLastPathComponent().appendingPathComponent("todos-before-dedup-\(Int(Date().timeIntervalSince1970)).json")
        do {
            try FileManager.default.copyItem(at: fileURL, to: backup)
            items = distinct
            save()
        } catch {
            FastLog.info("TodoStore: backup failed, skipped deduplication: \(error.localizedDescription)")
        }
    }

    private func bindMissingCodexThreads(using index: CodexThreadIndex) {
        var count = 0
        var existing = Set(items.compactMap { $0.anchor?.codexThreadID })
        for position in items.indices {
            guard let anchor = items[position].anchor, anchor.codexThreadID == nil,
                  let title = anchor.codexTitle, let id = index.uniqueID(for: title),
                  existing.insert(id).inserted else { continue }
            items[position].anchor?.codexThreadID = id
            count += 1
        }
        if count > 0 {
            FastLog.info("Todo: bound \(count) existing Codex todo(s) to threads")
            save()
        }
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            items = try decoder.decode([TodoItem].self, from: data)
        } catch {
            // Keep the unreadable file around instead of silently overwriting the user's data
            let backup = fileURL.appendingPathExtension("corrupt-\(Int(Date().timeIntervalSince1970))")
            try? FileManager.default.copyItem(at: fileURL, to: backup)
            FastLog.info("TodoStore: failed to decode todos.json (\(error.localizedDescription)); backed up to \(backup.lastPathComponent)")
        }
    }

    private func save() {
        let snapshot = items
        let url = fileURL
        ioQueue.async {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            do {
                let data = try encoder.encode(snapshot)
                try data.write(to: url, options: .atomic)
            } catch {
                FastLog.info("TodoStore: save failed: \(error.localizedDescription)")
            }
        }
        onChange?()
    }
}
