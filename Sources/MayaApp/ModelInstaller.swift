@preconcurrency import Foundation
import OSLog

struct DownloadProgress: Equatable {
    var fraction: Double
    var downloadedGB: Double
    var totalGB: Double
}

enum ModelInstaller {
    private static let logger = Logger(subsystem: "com.krishna.maya", category: "installer")

    /// True when a usable model is present (download marker, or a dev model with
    /// all shards but no marker).
    static var isInstalled: Bool {
        let dir = AppPaths.modelDirectory
        let fm = FileManager.default
        if fm.fileExists(atPath: dir.appending(path: ".complete").path) {
            return true
        }
        let required = [
            "model.safetensors.index.json",
            "model-00001-of-00003.safetensors",
            "model-00002-of-00003.safetensors",
            "model-00003-of-00003.safetensors",
        ]
        return required.allSatisfy { fm.fileExists(atPath: dir.appending(path: $0).path) }
    }

    /// Runs the bundled downloader, calling `onProgress` on the main actor as
    /// progress arrives. Throws on failure.
    static func download(onProgress: @MainActor @escaping (DownloadProgress) -> Void) async throws {
        guard let script = AppPaths.downloadScript else {
            throw MayaEngineError.worker("Download script not found.")
        }
        let invocation = AppPaths.pythonInvocation(forScript: script)

        let process = Process()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.executableURL = invocation.executable
        process.arguments = invocation.arguments
        process.currentDirectoryURL = script.deletingLastPathComponent()
        var environment = ProcessInfo.processInfo.environment
        environment["MAYA_MODEL_DIR"] = AppPaths.modelDirectory.path
        process.environment = environment
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        try process.run()

        let stdout = stdoutPipe.fileHandleForReading
        var buffer = Data()
        var failure: String?

        while true {
            let chunk = stdout.availableData
            if chunk.isEmpty { break }
            buffer.append(chunk)
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = buffer[..<newline]
                buffer.removeSubrange(...newline)
                guard
                    let object = try? JSONSerialization.jsonObject(with: Data(line))
                        as? [String: Any],
                    let type = object["type"] as? String
                else { continue }
                switch type {
                case "progress":
                    let progress = DownloadProgress(
                        fraction: (object["fraction"] as? NSNumber)?.doubleValue ?? 0,
                        downloadedGB: (object["downloaded_gb"] as? NSNumber)?.doubleValue ?? 0,
                        totalGB: (object["total_gb"] as? NSNumber)?.doubleValue ?? 0
                    )
                    await MainActor.run { onProgress(progress) }
                case "error":
                    failure = object["message"] as? String ?? "Download failed."
                default:
                    break
                }
            }
        }

        process.waitUntilExit()
        if let failure {
            throw MayaEngineError.worker(failure)
        }
        if process.terminationStatus != 0 {
            let err = String(
                data: stderrPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8
            ) ?? ""
            throw MayaEngineError.worker(err.isEmpty ? "Download exited with an error." : err)
        }
    }
}
