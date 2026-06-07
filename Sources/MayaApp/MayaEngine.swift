@preconcurrency import Foundation
import OSLog

protocol MayaEngine: Sendable {
    func load() async throws
    func streamReply(to message: String, imageURL: URL?) async throws
        -> AsyncThrowingStream<String, Error>
    func setMemory(_ summary: String) async throws
    func summarize(conversation: String, currentSummary: String) async throws -> String
    func contextStatus() async -> (used: Int, max: Int)
    func reset() async
}

actor PythonMayaEngine: MayaEngine {
    private static let logger = Logger(subsystem: "com.krishna.maya", category: "bridge")

    private var process: Process?
    private var input: FileHandle?
    private var outputTask: Task<Void, Never>?
    private var loadContinuation: CheckedContinuation<Void, Error>?
    private var replyContinuation: AsyncThrowingStream<String, Error>.Continuation?
    private var resetContinuation: CheckedContinuation<Void, Never>?
    private var summaryContinuation: CheckedContinuation<String, Error>?
    private var lastContextTokens = 0
    private var lastMaxContext = 0

    /// Token usage reported by the most recent reply.
    func contextStatus() -> (used: Int, max: Int) {
        (lastContextTokens, lastMaxContext)
    }
    private var outputBuffer = Data()
    private var stderrBuffer = Data()

    func load() async throws {
        if process?.isRunning == true { return }

        let process = Process()
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.executableURL = Self.uvExecutable
        process.arguments = ["run", "--script", Self.bridgeScript.path]
        process.currentDirectoryURL = Self.projectDirectory
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        try process.run()
        self.process = process
        input = stdinPipe.fileHandleForWriting

        let stdout = stdoutPipe.fileHandleForReading
        let stderr = stderrPipe.fileHandleForReading
        outputTask = Task.detached { [weak self] in
            await withTaskGroup(of: Void.self) { group in
                group.addTask {
                    while !Task.isCancelled {
                        let data = stdout.availableData
                        if data.isEmpty { break }
                        await self?.receiveOutput(data)
                    }
                }
                group.addTask {
                    while !Task.isCancelled {
                        let data = stderr.availableData
                        if data.isEmpty { break }
                        await self?.receiveError(data)
                    }
                }
            }
            await self?.workerExited()
        }

        try await withCheckedThrowingContinuation {
            loadContinuation = $0
        }
    }

    func streamReply(to message: String, imageURL: URL?) async throws
        -> AsyncThrowingStream<String, Error>
    {
        guard process?.isRunning == true else {
            throw MayaEngineError.notLoaded
        }
        guard replyContinuation == nil else {
            throw MayaEngineError.busy
        }

        let (stream, continuation) = AsyncThrowingStream<String, Error>.makeStream()
        replyContinuation = continuation
        var payload: [String: Any] = [
            "command": "reply",
            "text": message,
        ]
        if let imageURL {
            payload["image_path"] = imageURL.path
        }
        do {
            try send(payload)
        } catch {
            replyContinuation = nil
            continuation.finish(throwing: error)
            throw error
        }
        return stream
    }

    func setMemory(_ summary: String) async throws {
        guard process?.isRunning == true else { return }
        try send(["command": "set_memory", "summary": summary])
    }

    func summarize(conversation: String, currentSummary: String) async throws -> String {
        guard process?.isRunning == true else { throw MayaEngineError.notLoaded }
        return try await withCheckedThrowingContinuation { continuation in
            summaryContinuation = continuation
            do {
                try send([
                    "command": "summarize",
                    "conversation": conversation,
                    "current_summary": currentSummary,
                ])
            } catch {
                summaryContinuation = nil
                continuation.resume(throwing: error)
            }
        }
    }

    func reset() async {
        guard process?.isRunning == true else { return }
        await withCheckedContinuation { continuation in
            resetContinuation = continuation
            do {
                try send(["command": "reset"])
            } catch {
                resetContinuation = nil
                continuation.resume()
            }
        }
    }

    private func send(_ object: [String: Any]) throws {
        guard let input else { throw MayaEngineError.notLoaded }
        var data = try JSONSerialization.data(withJSONObject: object)
        data.append(0x0A)
        try input.write(contentsOf: data)
    }

    private func receiveOutput(_ data: Data) {
        outputBuffer.append(data)
        while let newline = outputBuffer.firstIndex(of: 0x0A) {
            let line = outputBuffer[..<newline]
            outputBuffer.removeSubrange(...newline)
            guard
                let object = try? JSONSerialization.jsonObject(with: Data(line))
                    as? [String: Any],
                let type = object["type"] as? String
            else {
                continue
            }
            handle(type: type, object: object)
        }
    }

    private func handle(type: String, object: [String: Any]) {
        switch type {
        case "ready":
            Self.logger.notice("Python Gemma worker is ready")
            loadContinuation?.resume()
            loadContinuation = nil
        case "chunk":
            if let text = object["text"] as? String {
                replyContinuation?.yield(text)
            }
        case "done":
            if let speed = object["generation_tps"] as? Double {
                Self.logger.notice("Generation completed at \(speed) tokens/sec")
            }
            if let used = (object["context_tokens"] as? NSNumber)?.intValue {
                lastContextTokens = used
            }
            if let max = (object["max_context"] as? NSNumber)?.intValue {
                lastMaxContext = max
            }
            replyContinuation?.finish()
            replyContinuation = nil
        case "reset":
            resetContinuation?.resume()
            resetContinuation = nil
        case "summary":
            let text = object["text"] as? String ?? ""
            summaryContinuation?.resume(returning: text)
            summaryContinuation = nil
        case "error":
            let message = object["message"] as? String ?? "Python worker failed."
            let error = MayaEngineError.worker(message)
            if let loadContinuation {
                loadContinuation.resume(throwing: error)
                self.loadContinuation = nil
            }
            replyContinuation?.finish(throwing: error)
            replyContinuation = nil
            summaryContinuation?.resume(throwing: error)
            summaryContinuation = nil
        default:
            break
        }
    }

    private func receiveError(_ data: Data) {
        stderrBuffer.append(data)
        if stderrBuffer.count > 32_768 {
            stderrBuffer.removeFirst(stderrBuffer.count - 32_768)
        }
    }

    private func workerExited() {
        let details = String(data: stderrBuffer, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let error = MayaEngineError.worker(
            details?.isEmpty == false ? details! : "Python worker exited unexpectedly."
        )
        loadContinuation?.resume(throwing: error)
        loadContinuation = nil
        replyContinuation?.finish(throwing: error)
        replyContinuation = nil
        resetContinuation?.resume()
        resetContinuation = nil
        summaryContinuation?.resume(throwing: error)
        summaryContinuation = nil
        process = nil
        input = nil
    }

    private static var projectDirectory: URL {
        URL(filePath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private static var bridgeScript: URL {
        projectDirectory.appending(path: "maya_bridge.py")
    }

    private static var uvExecutable: URL {
        let homebrew = URL(filePath: "/opt/homebrew/bin/uv")
        if FileManager.default.isExecutableFile(atPath: homebrew.path) {
            return homebrew
        }
        return URL(filePath: "/usr/local/bin/uv")
    }
}

enum MayaEngineError: LocalizedError {
    case notLoaded
    case busy
    case worker(String)

    var errorDescription: String? {
        switch self {
        case .notLoaded:
            "Maya's Python model is not loaded yet."
        case .busy:
            "Maya is already generating a reply."
        case .worker(let message):
            message
        }
    }
}
