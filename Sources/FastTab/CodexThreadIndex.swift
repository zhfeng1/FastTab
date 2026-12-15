import Foundation

struct CodexThreadIndex {
    static let bundleIdentifier = "com.openai.codex"

    private struct Entry: Decodable {
        let id: UUID
        let thread_name: String
    }

    private var idsByTitle: [String: [UUID]] = [:]

    init() {
        let home = ProcessInfo.processInfo.environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        let file = home.appendingPathComponent("session_index.jsonl")
        guard let data = try? Data(contentsOf: file) else { return }

        let decoder = JSONDecoder()
        var latestTitles: [UUID: String] = [:]
        for line in data.split(separator: 0x0A) {
            guard let entry = try? decoder.decode(Entry.self, from: line) else { continue }
            latestTitles[entry.id] = entry.thread_name.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        for (id, title) in latestTitles where !title.isEmpty {
            idsByTitle[title, default: []].append(id)
        }
    }

    func uniqueID(for title: String) -> UUID? {
        guard let matches = idsByTitle[title], matches.count == 1 else { return nil }
        return matches.first
    }

    static func threadID(from link: String) -> UUID? {
        guard let url = URL(string: link.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme == "codex", url.host == "threads", url.pathComponents.count == 2 else { return nil }
        return UUID(uuidString: url.lastPathComponent)
    }
}
