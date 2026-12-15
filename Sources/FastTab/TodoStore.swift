import Foundation

/// Persists todos as JSON in ~/Library/Application Support/FastTab/todos.json.
/// All access happens on the main thread.
final class TodoStore {
    private(set) var items: [TodoItem] = []
    var onChange: (() -> Void)?

    let fileURL: URL
    private let ioQueue = DispatchQueue(label: "com.fasttab.todo-store", qos: .utility)

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let dir = base.appendingPathComponent("FastTab", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("todos.json")
        load()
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

    /// Undone first (most recently visited first), then done items (most recently created first).
    var sortedForDisplay: [TodoItem] {
        let pending = items.filter { !$0.isDone }.sorted { $0.lastVisitedAt > $1.lastVisitedAt }
        let done = items.filter { $0.isDone }.sorted { $0.createdAt > $1.createdAt }
        return pending + done
    }

    @discardableResult
    func add(text: String, anchor: TodoAnchor?) -> TodoItem {
        let item = TodoItem(text: text, anchor: anchor)
        items.append(item)
        save()
        return item
    }

    func update(_ id: UUID, _ mutate: (inout TodoItem) -> Void) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        mutate(&items[idx])
        save()
    }

    func remove(_ id: UUID) {
        items.removeAll { $0.id == id }
        save()
    }

    private func bindMissingCodexThreads(using index: CodexThreadIndex) {
        var count = 0
        for position in items.indices {
            guard let anchor = items[position].anchor, anchor.codexThreadID == nil,
                  let title = anchor.codexTitle, let id = index.uniqueID(for: title) else { continue }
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
