import Foundation

/// Appends to ~/Library/Logs/Cooldown.log (trimmed to the last ~512 KB when it passes 1 MB).
enum Log {
    static let url: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/Cooldown.log")
    private static let queue = DispatchQueue(label: "cooldown.log")
    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()

    static func write(_ message: String) {
        let line = "\(stamp.string(from: Date())) \(message)\n"
        queue.async {
            let fm = FileManager.default
            if !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: nil) }
            guard let h = try? FileHandle(forWritingTo: url) else { return }
            defer { try? h.close() }
            let size = (try? h.seekToEnd()) ?? 0
            if size > 1_000_000, let data = try? Data(contentsOf: url) {
                try? data.suffix(512_000).write(to: url)
                try? h.seek(toOffset: 0)
                _ = try? h.seekToEnd()
            }
            h.write(line.data(using: .utf8)!)
        }
    }
}

extension Data {
    var hex: String { map { String(format: "%02X", $0) }.joined(separator: " ") }
}
