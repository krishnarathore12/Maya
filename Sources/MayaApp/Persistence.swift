import Foundation
import OSLog

/// Persisted, cumulative profile of the user, distilled from past chats.
struct UserMemory: Codable {
    var summary: String = ""
    /// Number of messages already folded into `summary` (index into the history).
    var summarizedThrough: Int = 0
}

/// Disk persistence for chat history and the running user memory, stored under
/// ~/Library/Application Support/Maya/.
enum Persistence {
    private static let logger = Logger(subsystem: "com.krishna.maya", category: "persistence")

    private static let directory: URL = {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        )[0]
        let dir = base.appending(path: "Maya", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private static var historyURL: URL { directory.appending(path: "history.json") }
    private static var memoryURL: URL { directory.appending(path: "memory.json") }

    static func loadMessages() -> [ChatMessage]? {
        guard let data = try? Data(contentsOf: historyURL) else { return nil }
        return try? JSONDecoder().decode([ChatMessage].self, from: data)
    }

    static func save(_ messages: [ChatMessage]) {
        do {
            let data = try JSONEncoder().encode(messages)
            try data.write(to: historyURL, options: .atomic)
        } catch {
            logger.error("Failed to save history: \(error.localizedDescription, privacy: .public)")
        }
    }

    static func loadMemory() -> UserMemory? {
        guard let data = try? Data(contentsOf: memoryURL) else { return nil }
        return try? JSONDecoder().decode(UserMemory.self, from: data)
    }

    static func save(_ memory: UserMemory) {
        do {
            let data = try JSONEncoder().encode(memory)
            try data.write(to: memoryURL, options: .atomic)
        } catch {
            logger.error("Failed to save memory: \(error.localizedDescription, privacy: .public)")
        }
    }
}
