import Foundation

/// Resolves the python runtime, helper scripts, and model directory.
///
/// In a distributed `.app` these come from the bundle and Application Support.
/// On the build machine (dev), `#filePath` provides a fallback to the project
/// tree — that path never exists on an end user's machine, so bundle/App-Support
/// lookups always win there.
enum AppPaths {
    static let modelFolderName = "gemma-4-12B-it-qat-4bit"

    static var applicationSupport: URL {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        )[0]
        let dir = base.appending(path: "Maya", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Where the downloaded model lives. Falls back to the project `models/`
    /// directory in dev when the App-Support copy is absent.
    static var modelDirectory: URL {
        let appSupport = applicationSupport
            .appending(path: "models", directoryHint: .isDirectory)
            .appending(path: modelFolderName, directoryHint: .isDirectory)
        if !FileManager.default.fileExists(atPath: appSupport.path),
            let dev = developmentProjectDir?
                .appending(path: "models", directoryHint: .isDirectory)
                .appending(path: modelFolderName, directoryHint: .isDirectory),
            FileManager.default.fileExists(atPath: dev.path)
        {
            return dev
        }
        return appSupport
    }

    static var bridgeScript: URL? { script(named: "maya_bridge") }
    static var downloadScript: URL? { script(named: "maya_download") }

    private static func script(named name: String) -> URL? {
        if let bundled = Bundle.main.url(forResource: name, withExtension: "py") {
            return bundled
        }
        return developmentProjectDir?.appending(path: "\(name).py")
    }

    /// The relocatable python bundled in Resources, or nil if not present
    /// (dev builds, where we fall back to `uv`).
    static var bundledPython: URL? {
        guard let url = Bundle.main.resourceURL?
            .appending(path: "python", directoryHint: .isDirectory)
            .appending(path: "bin", directoryHint: .isDirectory)
            .appending(path: "python3")
        else { return nil }
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    private static var uvExecutable: URL {
        let homebrew = URL(filePath: "/opt/homebrew/bin/uv")
        if FileManager.default.isExecutableFile(atPath: homebrew.path) {
            return homebrew
        }
        return URL(filePath: "/usr/local/bin/uv")
    }

    /// Executable + leading args to run `script` with either bundled python or uv.
    static func pythonInvocation(forScript script: URL) -> (executable: URL, arguments: [String]) {
        if let python = bundledPython {
            return (python, [script.path])
        }
        return (uvExecutable, ["run", "--script", script.path])
    }

    /// Project root on the build machine. `#filePath` is `.../Sources/MayaApp/AppPaths.swift`.
    static var developmentProjectDir: URL? {
        URL(filePath: #filePath)
            .deletingLastPathComponent()  // Sources/MayaApp
            .deletingLastPathComponent()  // Sources
            .deletingLastPathComponent()  // project root
    }
}
