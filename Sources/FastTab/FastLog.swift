import Foundation

/// Ultra-lightweight async latency & diagnostic logger writing to ~/Library/Logs/FastTab.log.
enum FastLog {
    private static let queue = DispatchQueue(label: "com.fasttab.logger", qos: .background)
    private static let maxBytes: UInt64 = 512 * 1024

    static let logFileURL: URL = {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("FastTab.log")
    }()

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    static func info(_ message: @autoclosure () -> String) {
        let msg = message()
        let ts = formatter.string(from: Date())
        let line = "[\(ts)] \(msg)\n"
        queue.async {
            append(line)
        }
    }

    static func tailLines(_ count: Int = 40) -> String {
        guard let text = try? String(contentsOf: logFileURL, encoding: .utf8) else {
            return "(暂无日志)"
        }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        return lines.suffix(count).joined(separator: "\n")
    }

    private static func append(_ line: String) {
        let fm = FileManager.default
        if let attrs = try? fm.attributesOfItem(atPath: logFileURL.path),
           let size = attrs[.size] as? UInt64,
           size > maxBytes {
            try? "".write(to: logFileURL, atomically: true, encoding: .utf8)
        }
        if !fm.fileExists(atPath: logFileURL.path) {
            fm.createFile(atPath: logFileURL.path, contents: nil)
        }
        guard let data = line.data(using: .utf8),
              let handle = try? FileHandle(forWritingTo: logFileURL) else {
            return
        }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data)
    }
}
