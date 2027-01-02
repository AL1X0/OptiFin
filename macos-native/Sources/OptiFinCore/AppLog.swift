import Foundation

package enum LogLevel: Int, Comparable {
    case debug = 0, info, warning, error
    package static func < (lhs: LogLevel, rhs: LogLevel) -> Bool { lhs.rawValue < rhs.rawValue }
}

package struct LogEntry: Sendable {
    package var time: Date
    package var level: LogLevel
    package var tag: String
    package var message: String

    package func format() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        let marks = ["D", "I", "W", "E"]
        return "\(formatter.string(from: time)) \(marks[level.rawValue])/\(tag): \(message)"
    }
}

/// Journal en mémoire et dans un fichier, secrets masqués à l'écriture.
package enum AppLog {
    private static let capacity = 3000
    nonisolated(unsafe) private static var entries: [LogEntry] = []
    nonisolated(unsafe) private static var handle: FileHandle?
    package nonisolated(unsafe) static var verbose = false
    private static let gate = NSLock()

    package static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("app.optifin.optifin", isDirectory: true)
    }

    package static var fileURL: URL { directory.appendingPathComponent("optifin.log") }

    package static func open() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let previous = try? String(contentsOf: fileURL, encoding: .utf8) {
            let lines = previous.split(separator: "\n", omittingEmptySubsequences: false).suffix(400)
            if !lines.isEmpty {
                gate.lock()
                entries.append(LogEntry(time: Date(), level: .info, tag: "log", message: "──── Session précédente ────"))
                for line in lines {
                    entries.append(LogEntry(time: Date(), level: .info, tag: "avant", message: String(line)))
                }
                entries.append(LogEntry(time: Date(), level: .info, tag: "log", message: "──── Session actuelle ────"))
                gate.unlock()
            }
        }
        if handle == nil {
            if !FileManager.default.fileExists(atPath: fileURL.path) {
                FileManager.default.createFile(atPath: fileURL.path, contents: nil)
            }
            handle = try? FileHandle(forWritingTo: fileURL)
            _ = try? handle?.seekToEnd()
        }
    }

    package static func snapshot() -> [LogEntry] {
        gate.lock(); defer { gate.unlock() }
        return entries
    }

    package static func debug(_ tag: String, _ message: String) { add(.debug, tag, message) }
    package static func info(_ tag: String, _ message: String) { add(.info, tag, message) }
    package static func warn(_ tag: String, _ message: String) { add(.warning, tag, message) }
    package static func error(_ tag: String, _ message: String) { add(.error, tag, message) }

    package static func add(_ level: LogLevel, _ tag: String, _ message: String) {
        if level == .debug && !verbose { return }
        let entry = LogEntry(time: Date(), level: level, tag: tag, message: redact(message))
        gate.lock()
        entries.append(entry)
        if entries.count > capacity { entries.removeFirst(entries.count - capacity) }
        if let data = (entry.format() + "\n").data(using: .utf8) {
            try? handle?.write(contentsOf: data)
        }
        gate.unlock()
    }

    package static func export() -> String {
        snapshot().map { $0.format() }.joined(separator: "\n")
    }

    package static func redact(_ input: String) -> String {
        var text = input
        let patterns = [
            #"Token="[^"]*""#,
            #"(api_key|ApiKey|apikey|api-key)=([^&\s"]+)"#,
            #"(X-Emby-Token|X-MediaBrowser-Token)["\s:=]+[^\s",}]+"#,
            #""(AccessToken|Pw|Password|Secret)"\s*:\s*"[^"]*""#,
        ]
        let replacements = [
            #"Token="***""#,
            #"$1=***"#,
            #"$1: ***"#,
            #""$1":"***""#,
        ]
        for (pattern, replacement) in zip(patterns, replacements) {
            if let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) {
                let range = NSRange(text.startIndex..., in: text)
                text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: replacement)
            }
        }
        return text
    }
}
