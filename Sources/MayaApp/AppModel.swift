import Foundation
import OSLog

struct ChatMessage: Identifiable, Equatable, Codable {
    enum Author: String, Codable {
        case maya
        case user
    }

    let id: UUID
    let author: Author
    var text: String
    var imageURL: URL?
    let timestamp: Date

    init(
        id: UUID = UUID(),
        author: Author,
        text: String,
        imageURL: URL? = nil,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.author = author
        self.text = text
        self.imageURL = imageURL
        self.timestamp = timestamp
    }
}

@MainActor
final class AppModel: ObservableObject {
    private static let logger = Logger(subsystem: "com.krishna.maya", category: "model")
    enum EngineState: Equatable {
        case checking
        case needsDownload
        case downloading
        case loading
        case ready
        case generating
        case failed(String)
    }

    /// A new session boundary (and a memory refresh) is triggered when this much
    /// time passes between the last message and a new one.
    private static let sessionGap: TimeInterval = 45 * 60

    @Published private(set) var messages: [ChatMessage] = [
        ChatMessage(author: .maya, text: "Hi, main Maya hu. Kaisa chal raha hai?"),
    ]
    @Published private(set) var engineState: EngineState = .checking
    @Published private(set) var downloadProgress = DownloadProgress(
        fraction: 0, downloadedGB: 0, totalGB: 0
    )

    private let engine: any MayaEngine
    private var memory = UserMemory()

    init(engine: any MayaEngine = PythonMayaEngine()) {
        self.engine = engine

        if let saved = Persistence.loadMessages(), !saved.isEmpty {
            messages = saved
        }
        if let savedMemory = Persistence.loadMemory() {
            memory = savedMemory
        } else {
            memory.summarizedThrough = messages.count
        }

        Task {
            await bootstrap()
        }
    }

    var isReady: Bool {
        if case .ready = engineState { return true }
        return false
    }

    var hasFailed: Bool {
        if case .failed = engineState { return true }
        return false
    }

    /// Personalizes the opening greeting once we know the user's name.
    /// Only replaces the very first message if it is still the default seed.
    func applyProfile(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, messages.count == 1, messages[0].author == .maya else { return }
        messages[0] = ChatMessage(
            author: .maya,
            text: "Hi \(trimmed), main Maya hu. Kaisa chal raha hai?"
        )
        Persistence.save(messages)
    }

    var statusText: String {
        switch engineState {
        case .checking:
            "starting..."
        case .needsDownload:
            "setup needed"
        case .downloading:
            "downloading..."
        case .loading:
            "waking up..."
        case .ready:
            "online"
        case .generating:
            "thinking..."
        case .failed:
            "offline"
        }
    }

    func send(_ rawText: String, imageURL: URL? = nil) {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (!text.isEmpty || imageURL != nil), case .ready = engineState else { return }

        // If this message arrives long after the previous one, treat it as a new
        // session and fold everything so far into the running user memory first.
        let priorCount = messages.count
        let gap = messages.last.map { Date().timeIntervalSince($0.timestamp) } ?? 0
        let refreshMemory = gap > Self.sessionGap

        let prompt = text.isEmpty ? "What do you notice in this image?" : text
        messages.append(ChatMessage(author: .user, text: prompt, imageURL: imageURL))

        let responseID = UUID()
        messages.append(ChatMessage(id: responseID, author: .maya, text: ""))
        engineState = .generating
        Persistence.save(messages)

        Task {
            if refreshMemory {
                await summarizePending(upTo: priorCount)
            }
            do {
                let stream = try await engine.streamReply(to: prompt, imageURL: imageURL)
                for try await chunk in stream {
                    guard let index = messages.firstIndex(where: { $0.id == responseID }) else {
                        continue
                    }
                    messages[index].text += chunk
                }
                // Still .generating here so the user can't send while we compact.
                await compactIfContextFull()
                engineState = .ready
            } catch {
                if let index = messages.firstIndex(where: { $0.id == responseID }) {
                    let partial = messages[index].text
                    messages[index].text =
                        partial.isEmpty ? "I couldn't reply: \(error.localizedDescription)" : partial
                }
                engineState = .failed(error.localizedDescription)
            }
            Persistence.save(messages)
        }
    }

    func retryLoading() {
        engineState = .loading
        Task {
            await loadEngine()
        }
    }

    /// Decides at launch whether a download is needed before loading the engine.
    private func bootstrap() async {
        if ModelInstaller.isInstalled {
            await loadEngine()
        } else {
            engineState = .needsDownload
        }
    }

    /// Drives the setup screen: download if needed, then load the engine.
    func runSetup() async {
        if case .needsDownload = engineState {
            await downloadModel()  // downloadModel loads the engine on success
            return
        }
        if !isReady {
            await loadEngine()
        }
    }

    private func downloadModel() async {
        engineState = .downloading
        downloadProgress = DownloadProgress(fraction: 0, downloadedGB: 0, totalGB: 0)
        do {
            try await ModelInstaller.download { [weak self] progress in
                self?.downloadProgress = progress
            }
            await loadEngine()
        } catch {
            Self.logger.error("Model download failed: \(error.localizedDescription, privacy: .public)")
            engineState = .failed(error.localizedDescription)
        }
    }

    /// Re-attempt download + load after a failure.
    func retrySetup() {
        engineState = .needsDownload
        Task { await runSetup() }
    }

    func reset() {
        Task {
            await engine.reset()
            try? await engine.setMemory(memory.summary)
            messages = [
                ChatMessage(author: .maya, text: "Fresh start. Batao, kya scene hai?")
            ]
            memory.summarizedThrough = messages.count
            engineState = .ready
            Persistence.save(messages)
            Persistence.save(memory)
        }
    }

    private func loadEngine() async {
        do {
            try await engine.load()
            // Give Maya what we already know, then fold any unsummarized history
            // from the previous session into the running memory before chatting.
            try? await engine.setMemory(memory.summary)
            await summarizePending(upTo: messages.count)
            engineState = .ready
        } catch {
            Self.logger.error("Model load failed: \(error.localizedDescription, privacy: .public)")
            engineState = .failed(error.localizedDescription)
            messages.append(
                ChatMessage(
                    author: .maya,
                    text: "I couldn't wake up: \(error.localizedDescription)"
                )
            )
        }
    }

    /// Folds messages in `summarizedThrough..<upTo` into the running user memory,
    /// then pushes the refreshed memory back to the engine.
    private func summarizePending(upTo: Int) async {
        let start = min(memory.summarizedThrough, upTo)
        guard upTo > start else { return }
        let slice = Array(messages[start..<upTo])
        // Nothing worth summarizing unless the user actually said something.
        guard slice.contains(where: { $0.author == .user }) else {
            memory.summarizedThrough = upTo
            Persistence.save(memory)
            return
        }

        let transcript = Self.transcript(slice)
        do {
            let updated = try await engine.summarize(
                conversation: transcript,
                currentSummary: memory.summary
            )
            if !updated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                memory.summary = updated
            }
            memory.summarizedThrough = upTo
            Persistence.save(memory)
            try? await engine.setMemory(memory.summary)
        } catch {
            Self.logger.error("Memory summary failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// When the reply pushed the context near its limit, fold everything into the
    /// running memory and reset the live context so the next turn starts fresh
    /// (Maya still carries the user memory).
    private func compactIfContextFull() async {
        let status = await engine.contextStatus()
        guard status.max > 0,
            status.used >= Int(Double(status.max) * 0.85)
        else { return }

        Self.logger.notice("Context at \(status.used)/\(status.max) tokens; compacting.")
        await summarizePending(upTo: messages.count)
        await engine.reset()
        try? await engine.setMemory(memory.summary)
    }

    private static func transcript(_ messages: [ChatMessage]) -> String {
        messages.compactMap { message in
            let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return (message.author == .user ? "User: " : "Maya: ") + text
        }
        .joined(separator: "\n")
    }
}
