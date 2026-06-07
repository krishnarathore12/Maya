# Self-Contained App with First-Run Model Download — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make Maya a self-contained `.dmg`-distributable Apple-Silicon app: bundle the Python/mlx-vlm runtime inside the app, download the ~10 GB model from Hugging Face on first run, and remove all dev-machine path dependencies.

**Architecture:** A new `AppPaths` helper resolves Python, scripts, and the model dir from the app bundle (with `#filePath` dev fallbacks used only on the build machine). A bundled `maya_download.py` performs `snapshot_download` and streams JSON progress; a Swift `ModelInstaller` parses it and feeds the existing dots-fill screen. `AppModel` gains a bootstrap state machine (check → download → load → ready). Build scripts assemble the embedded Python and the signed/notarized DMG.

**Tech Stack:** Swift / SwiftUI / AppKit (macOS app), Python 3.11 + mlx-vlm + huggingface_hub (bundled), xcodegen, python-build-standalone, create-dmg, notarytool.

---

## Notes for the implementer

- **Git is not initialized** in this project. Either run `git init` once before starting (recommended, so the commit steps work), or skip the `git commit` steps. The commit commands are included for completeness.
- **Two build paths exist:** `swift build` (dev, excludes `Assets.xcassets`) and the canonical `xcodebuild` on `Maya.xcodeproj` (regenerated from `project.yml` via `xcodegen generate`). After any change to files or `project.yml`, run `xcodegen generate` before `xcodebuild`.
- **Standard build/relaunch loop** used as verification throughout:
  ```bash
  cd /Users/krishna/Projects/Maya
  swift build 2>&1 | tail -3
  osascript -e 'tell application "Maya" to quit' 2>/dev/null; pkill -f "Maya.app/Contents/MacOS/Maya" 2>/dev/null
  xcodegen generate >/dev/null
  xcodebuild -project Maya.xcodeproj -scheme Maya -destination 'platform=macOS,arch=arm64' \
    -derivedDataPath .build/DerivedData CODE_SIGNING_ALLOWED=NO build 2>&1 | tail -2
  open .build/DerivedData/Build/Products/Debug/Maya.app
  ```
- **No test target exists.** Pure Python logic gets real tests (run directly with the system `python3`). Swift UI/subprocess code is verified by build + manual run, matching the existing project pattern.
- **Model identity:** repo `mlx-community/gemma-4-12B-it-qat-4bit`; folder name `gemma-4-12B-it-qat-4bit`; shards `model-0000{1,2,3}-of-00003.safetensors`; index `model.safetensors.index.json`.

## File Structure

| File | Responsibility | Action |
|------|----------------|--------|
| `Sources/MayaApp/AppPaths.swift` | Resolve python/scripts/model paths from bundle, dev fallbacks, python invocation | Create |
| `maya_download.py` | Download model from HF, emit JSON progress | Create |
| `Sources/MayaApp/ModelInstaller.swift` | Run downloader, parse progress, completeness check | Create |
| `Sources/MayaApp/MayaEngine.swift` | Launch bundled python (or uv), pass `MAYA_MODEL_DIR` | Modify |
| `Sources/MayaApp/AppModel.swift` | Bootstrap state machine, download progress, gated engine load | Modify |
| `Sources/MayaApp/OnboardingView.swift` | Drive real download in setup screen, phase routing | Modify |
| `maya_bridge.py` | Read `MAYA_MODEL_DIR` env | Modify |
| `project.yml` | Copy `python/`, `maya_bridge.py`, `maya_download.py` into Resources | Modify |
| `scripts/build-python-env.sh` | Assemble embedded relocatable Python + deps | Create |
| `scripts/build-dmg.sh` | Release build, codesign, create-dmg, notarize, staple | Create |
| `README.md` | Document the self-contained build + distribution | Modify |
| `tests/test_maya_download.py` | Unit tests for downloader pure helpers | Create |

---

## Task 1: Bridge reads model path from env

**Files:**
- Modify: `maya_bridge.py` (the `MODEL_PATH` definition near the top)

- [ ] **Step 1: Change `MODEL_PATH` to honor `MAYA_MODEL_DIR`**

Replace:
```python
HERE = os.path.dirname(os.path.abspath(__file__))
MODEL_PATH = os.path.join(HERE, "models", "gemma-4-12B-it-qat-4bit")

MAX_CONTEXT = 8192
```
with:
```python
HERE = os.path.dirname(os.path.abspath(__file__))
MODEL_PATH = os.environ.get("MAYA_MODEL_DIR") or os.path.join(
    HERE, "models", "gemma-4-12B-it-qat-4bit"
)

MAX_CONTEXT = 8192
```

- [ ] **Step 2: Verify it still compiles**

Run: `cd /Users/krishna/Projects/Maya && python3 -m py_compile maya_bridge.py && echo OK`
Expected: `OK`

- [ ] **Step 3: Verify env override works**

Run: `MAYA_MODEL_DIR=/tmp/x python3 -c "import os; os.environ.setdefault('MAYA_MODEL_DIR','/tmp/x'); exec(open('maya_bridge.py').read().split('def emit')[0]); print(MODEL_PATH)"`
Expected: prints `/tmp/x`

- [ ] **Step 4: Commit**

```bash
git add maya_bridge.py
git commit -m "feat: bridge reads model dir from MAYA_MODEL_DIR env"
```

---

## Task 2: Model downloader script with progress

**Files:**
- Create: `maya_download.py`
- Create: `tests/test_maya_download.py`

- [ ] **Step 1: Write the failing test for the pure helpers**

Create `tests/test_maya_download.py`:
```python
import json
import os
import subprocess
import sys
import tempfile

import importlib.util

SPEC = importlib.util.spec_from_file_location(
    "maya_download",
    os.path.join(os.path.dirname(__file__), "..", "maya_download.py"),
)
mod = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(mod)


def test_dir_size_sums_files():
    with tempfile.TemporaryDirectory() as d:
        with open(os.path.join(d, "a"), "wb") as f:
            f.write(b"x" * 100)
        sub = os.path.join(d, "sub")
        os.makedirs(sub)
        with open(os.path.join(sub, "b"), "wb") as f:
            f.write(b"y" * 50)
        assert mod.dir_size(d) == 150


def test_fraction_clamps_and_handles_zero_total():
    assert mod.fraction(0, 0) == 0.0
    assert mod.fraction(50, 100) == 0.5
    assert mod.fraction(200, 100) == 0.999


if __name__ == "__main__":
    test_dir_size_sums_files()
    test_fraction_clamps_and_handles_zero_total()
    print("ALL PASS")
```

- [ ] **Step 2: Run it to confirm it fails**

Run: `cd /Users/krishna/Projects/Maya && python3 tests/test_maya_download.py`
Expected: FAIL — `FileNotFoundError`/`No such file` for `maya_download.py` (it doesn't exist yet).

- [ ] **Step 3: Write `maya_download.py`**

Create `maya_download.py`:
```python
#!/usr/bin/env python3
# /// script
# requires-python = ">=3.11,<3.13"
# dependencies = [
#   "huggingface_hub",
#   "hf_transfer",
# ]
# ///
"""Downloads the Maya model from Hugging Face, emitting JSON-line progress."""

import json
import os
import sys
import threading
import time

REPO_ID = "mlx-community/gemma-4-12B-it-qat-4bit"


def emit(message_type, **payload):
    print(json.dumps({"type": message_type, **payload}), flush=True)


def dir_size(path):
    total = 0
    for root, _, files in os.walk(path):
        for name in files:
            try:
                total += os.path.getsize(os.path.join(root, name))
            except OSError:
                pass
    return total


def fraction(downloaded, total):
    if total <= 0:
        return 0.0
    return min(downloaded / total, 0.999)


def total_repo_bytes():
    from huggingface_hub import HfApi

    info = HfApi().model_info(REPO_ID, files_metadata=True)
    return sum((sibling.size or 0) for sibling in info.siblings)


def main():
    target = os.environ.get("MAYA_MODEL_DIR")
    if not target:
        emit("error", message="MAYA_MODEL_DIR not set")
        return 1
    os.makedirs(target, exist_ok=True)

    try:
        total = total_repo_bytes()
    except Exception as error:  # network/metadata failure is non-fatal for progress
        total = 0
    total_gb = round(total / 1e9, 2)
    emit("progress", fraction=0.0, downloaded_gb=0.0, total_gb=total_gb)

    finished = threading.Event()
    failure = {}

    def worker():
        try:
            from huggingface_hub import snapshot_download

            os.environ.setdefault("HF_HUB_ENABLE_HF_TRANSFER", "1")
            snapshot_download(repo_id=REPO_ID, local_dir=target)
        except Exception as error:
            failure["message"] = str(error)
        finally:
            finished.set()

    thread = threading.Thread(target=worker, daemon=True)
    thread.start()

    while not finished.wait(timeout=0.5):
        downloaded = dir_size(target)
        emit(
            "progress",
            fraction=fraction(downloaded, total),
            downloaded_gb=round(downloaded / 1e9, 2),
            total_gb=total_gb,
        )

    if failure:
        emit("error", message=failure["message"])
        return 1

    with open(os.path.join(target, ".complete"), "w") as marker:
        marker.write("ok")
    final = dir_size(target)
    emit(
        "progress",
        fraction=1.0,
        downloaded_gb=round(final / 1e9, 2),
        total_gb=total_gb,
    )
    emit("done")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
```

- [ ] **Step 4: Run the test to confirm it passes**

Run: `cd /Users/krishna/Projects/Maya && python3 tests/test_maya_download.py`
Expected: `ALL PASS`

- [ ] **Step 5: Syntax-check the script**

Run: `cd /Users/krishna/Projects/Maya && python3 -m py_compile maya_download.py && echo OK`
Expected: `OK`

- [ ] **Step 6: Commit**

```bash
git add maya_download.py tests/test_maya_download.py
git commit -m "feat: model downloader with JSON progress + tests"
```

---

## Task 3: AppPaths helper

**Files:**
- Create: `Sources/MayaApp/AppPaths.swift`

- [ ] **Step 1: Write `AppPaths.swift`**

Create `Sources/MayaApp/AppPaths.swift`:
```swift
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
```

- [ ] **Step 2: Build to verify it compiles**

Run: `cd /Users/krishna/Projects/Maya && swift build 2>&1 | tail -3`
Expected: `Build complete!`

- [ ] **Step 3: Commit**

```bash
git add Sources/MayaApp/AppPaths.swift
git commit -m "feat: AppPaths resolves python/scripts/model from bundle"
```

---

## Task 4: MayaEngine uses AppPaths + passes model dir

**Files:**
- Modify: `Sources/MayaApp/MayaEngine.swift` (the `load()` process setup and the private static path properties)

- [ ] **Step 1: Replace the process setup in `load()`**

Find in `load()`:
```swift
        process.executableURL = Self.uvExecutable
        process.arguments = ["run", "--script", Self.bridgeScript.path]
        process.currentDirectoryURL = Self.projectDirectory
        process.standardInput = stdinPipe
```
Replace with:
```swift
        guard let script = AppPaths.bridgeScript else {
            throw MayaEngineError.worker("Bridge script not found.")
        }
        let invocation = AppPaths.pythonInvocation(forScript: script)
        process.executableURL = invocation.executable
        process.arguments = invocation.arguments
        process.currentDirectoryURL = script.deletingLastPathComponent()
        var environment = ProcessInfo.processInfo.environment
        environment["MAYA_MODEL_DIR"] = AppPaths.modelDirectory.path
        process.environment = environment
        process.standardInput = stdinPipe
```

- [ ] **Step 2: Delete the now-unused private path properties**

Remove these three computed properties at the bottom of `PythonMayaEngine`:
```swift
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
```

- [ ] **Step 3: Build to verify**

Run: `cd /Users/krishna/Projects/Maya && swift build 2>&1 | tail -3`
Expected: `Build complete!` (no "unused"/"not found" errors)

- [ ] **Step 4: Commit**

```bash
git add Sources/MayaApp/MayaEngine.swift
git commit -m "refactor: MayaEngine launches via AppPaths, sets MAYA_MODEL_DIR"
```

---

## Task 5: ModelInstaller

**Files:**
- Create: `Sources/MayaApp/ModelInstaller.swift`

- [ ] **Step 1: Write `ModelInstaller.swift`**

Create `Sources/MayaApp/ModelInstaller.swift`:
```swift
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
            let err = String(data: stderrPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw MayaEngineError.worker(err.isEmpty ? "Download exited with an error." : err)
        }
    }
}
```

- [ ] **Step 2: Build to verify**

Run: `cd /Users/krishna/Projects/Maya && swift build 2>&1 | tail -3`
Expected: `Build complete!`

- [ ] **Step 3: Commit**

```bash
git add Sources/MayaApp/ModelInstaller.swift
git commit -m "feat: ModelInstaller checks presence and runs downloader"
```

---

## Task 6: AppModel bootstrap state machine

**Files:**
- Modify: `Sources/MayaApp/AppModel.swift` (EngineState enum, init, statusText, add bootstrap/download/setup methods)

- [ ] **Step 1: Add states and a download-progress property**

Replace the `EngineState` enum:
```swift
    enum EngineState {
        case loading
        case ready
        case generating
        case failed(String)
    }
```
with:
```swift
    enum EngineState: Equatable {
        case checking
        case needsDownload
        case downloading
        case loading
        case ready
        case generating
        case failed(String)
    }
```
And add, right after the `@Published private(set) var engineState` line:
```swift
    @Published private(set) var downloadProgress = DownloadProgress(fraction: 0, downloadedGB: 0, totalGB: 0)
```
Change its initial value:
```swift
    @Published private(set) var engineState: EngineState = .checking
```

- [ ] **Step 2: Replace the auto-load in `init` with bootstrap**

In `init`, replace:
```swift
        Task {
            await loadEngine()
        }
```
with:
```swift
        Task {
            await bootstrap()
        }
```

- [ ] **Step 3: Update `statusText` for the new states**

Replace the `statusText` switch body:
```swift
        switch engineState {
        case .loading:
            "waking up..."
        case .ready:
            "online"
        case .generating:
            "thinking..."
        case .failed:
            "offline"
        }
```
with:
```swift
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
```

- [ ] **Step 4: Add bootstrap/setup/download methods**

Add these methods just after `retryLoading()`:
```swift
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
            await downloadModel()
        }
        guard !isReady, case .downloading = engineState else {
            if !isReady, case .needsDownload = engineState { return }
            // fall through to load when not already loaded
            if !isReady { await loadEngine() }
            return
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
```

- [ ] **Step 5: Simplify `runSetup` (replace the version from Step 4)**

The Step 4 `runSetup` is convoluted; replace it with this clear version:
```swift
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
```

- [ ] **Step 6: Guard `send` against non-ready states (already does via `.ready`)**

No change needed — `send` already does `guard ..., case .ready = engineState`. Confirm by reading the guard line; leave as is.

- [ ] **Step 7: Build to verify**

Run: `cd /Users/krishna/Projects/Maya && swift build 2>&1 | tail -6`
Expected: `Build complete!` (PanelView/OnboardingView may now error on the changed enum — those are fixed in Tasks 7–8. If only those files error, that's expected; continue.)

- [ ] **Step 8: Commit**

```bash
git add Sources/MayaApp/AppModel.swift
git commit -m "feat: AppModel bootstrap state machine with download stage"
```

---

## Task 7: Fix PanelView for the new states

**Files:**
- Modify: `Sources/MayaApp/PanelView.swift` (the composer Retry branch checks `.failed` — still valid; verify no exhaustiveness breaks)

- [ ] **Step 1: Confirm the composer's state checks still compile**

The composer uses `if case .failed = model.engineState` and `canCompose` uses `if case .ready`. Both remain valid with the expanded enum. No code change unless the build reports an error here.

Run: `cd /Users/krishna/Projects/Maya && swift build 2>&1 | grep -i "PanelView" | head`
Expected: no errors mentioning `PanelView.swift`. If there are, they will be exhaustiveness errors in a `switch` — there are none in PanelView, so expect clean.

- [ ] **Step 2: Commit (only if a change was needed)**

```bash
git add Sources/MayaApp/PanelView.swift 2>/dev/null && git commit -m "chore: PanelView compatible with expanded engine states" || true
```

---

## Task 8: Wire real download into the setup screen + routing

**Files:**
- Modify: `Sources/MayaApp/OnboardingView.swift` (`RootView`, `OnboardingFlow`, `SetupDownloadView`)

- [ ] **Step 1: Update `RootView` to route returning users with a missing model**

Replace the `RootView` body's `ZStack` content branch:
```swift
            if profile.hasCompletedOnboarding || showChat {
                PanelView(model: model)
                    .transition(.opacity)
            } else {
```
with:
```swift
            if (profile.hasCompletedOnboarding && model.engineState != .needsDownload
                && model.engineState != .downloading) || showChat {
                PanelView(model: model)
                    .transition(.opacity)
            } else if profile.hasCompletedOnboarding {
                // Returning user whose model still needs downloading.
                SetupDownloadView(model: model) {
                    withAnimation(.easeInOut(duration: 0.4)) { showChat = true }
                }
                .frame(width: 320, height: 520)
                .background(PanelBackground(showsDots: false))
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .preferredColorScheme(.dark)
                .transition(.opacity)
            } else {
```

- [ ] **Step 2: Replace `SetupDownloadView` with the real-progress version**

Replace the entire `SetupDownloadView` struct with:
```swift
private struct SetupDownloadView: View {
    @ObservedObject var model: AppModel
    var onDone: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Spacer()

            DownloadDots(progress: displayProgress)
                .frame(height: 150)
                .padding(.horizontal, 28)

            VStack(spacing: 6) {
                if model.hasFailed {
                    Text("Setup failed")
                        .font(.system(size: 15, weight: .semibold))
                    Text("Couldn't download the model.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                } else if model.engineState == .downloading {
                    Text("Downloading Maya…")
                        .font(.system(size: 15, weight: .semibold))
                    Text(sizeLine)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.secondary)
                } else {
                    Text("Waking up Maya…")
                        .font(.system(size: 15, weight: .semibold))
                    Text("Loading the model")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.top, 28)

            Spacer()

            if model.hasFailed {
                Button(action: model.retrySetup) {
                    Text("Retry")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(mayaAccent)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 24)
                .padding(.bottom, 24)
            }
        }
        .task { await model.runSetup() }
        .onChange(of: model.isReady) {
            if model.isReady { onDone() }
        }
    }

    private var displayProgress: Double {
        switch model.engineState {
        case .downloading: return model.downloadProgress.fraction
        case .loading: return 1.0
        case .ready: return 1.0
        default: return model.downloadProgress.fraction
        }
    }

    private var sizeLine: String {
        let p = model.downloadProgress
        return "\(String(format: "%.1f", p.downloadedGB)) / \(String(format: "%.0f", p.totalGB)) GB · \(Int(p.fraction * 100))%"
    }
}
```

- [ ] **Step 3: Ensure `OnboardingFlow` triggers setup after the card**

In `OnboardingFlow`, the `.download` case already renders `SetupDownloadView(model: model, onDone: onFinished)`. Confirm the `OnboardingCard` "Get started" still advances `step = .download`. No change needed if so; otherwise leave the existing transition.

- [ ] **Step 4: Build to verify**

Run: `cd /Users/krishna/Projects/Maya && swift build 2>&1 | tail -4`
Expected: `Build complete!`

- [ ] **Step 5: Manual smoke test (dev model present)**

Run the standard build/relaunch loop. Because the dev model exists at project `models/`, `ModelInstaller.isInstalled` is true → onboarding card → setup shows "Waking up Maya…" → chat. Reset onboarding first:
```bash
defaults delete com.krishna.maya 2>/dev/null
```
Expected: card → brief "waking up" setup → chat. No crash.

- [ ] **Step 6: Commit**

```bash
git add Sources/MayaApp/OnboardingView.swift
git commit -m "feat: setup screen drives real model download + routing"
```

---

## Task 9: Bundle resources into the app

**Files:**
- Modify: `project.yml` (add copy of `python/`, scripts to Resources)

- [ ] **Step 1: Add the scripts and python tree to the target sources as resources**

In `project.yml`, under `targets: Maya:`, replace:
```yaml
    sources:
      - Sources/MayaApp
```
with:
```yaml
    sources:
      - Sources/MayaApp
      - path: maya_bridge.py
        buildPhase: resources
      - path: maya_download.py
        buildPhase: resources
      - path: build/python
        buildPhase: resources
        optional: true
```

- [ ] **Step 2: Regenerate and build**

Run:
```bash
cd /Users/krishna/Projects/Maya && xcodegen generate >/dev/null && \
xcodebuild -project Maya.xcodeproj -scheme Maya -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath .build/DerivedData CODE_SIGNING_ALLOWED=NO build 2>&1 | tail -3
```
Expected: `BUILD SUCCEEDED`. (`build/python` is optional, so the build works before the env exists.)

- [ ] **Step 3: Verify scripts are in the bundle**

Run: `ls .build/DerivedData/Build/Products/Debug/Maya.app/Contents/Resources/ | grep -E "maya_bridge|maya_download"`
Expected: both `maya_bridge.py` and `maya_download.py` listed.

- [ ] **Step 4: Commit**

```bash
git add project.yml Maya.xcodeproj
git commit -m "build: bundle python scripts (and python tree) into Resources"
```

---

## Task 10: build-python-env.sh

**Files:**
- Create: `scripts/build-python-env.sh`

- [ ] **Step 1: Write the script**

Create `scripts/build-python-env.sh`:
```bash
#!/usr/bin/env bash
# Assembles a relocatable Python with mlx-vlm + huggingface_hub into build/python/.
# Run on an Apple Silicon Mac. Produces the tree bundled into Maya.app/Contents/Resources.
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$(pwd)"
BUILD="$ROOT/build"
PY_DIR="$BUILD/python"

# python-build-standalone "install_only" build (relocatable). Pin a known-good release.
PBS_RELEASE="20240814"
PY_VERSION="3.11.9"
TARBALL="cpython-${PY_VERSION}+${PBS_RELEASE}-aarch64-apple-darwin-install_only.tar.gz"
URL="https://github.com/indygreg/python-build-standalone/releases/download/${PBS_RELEASE}/${TARBALL}"

rm -rf "$PY_DIR"
mkdir -p "$BUILD"
echo "Downloading $TARBALL ..."
curl -L --fail -o "$BUILD/$TARBALL" "$URL"
tar -xzf "$BUILD/$TARBALL" -C "$BUILD"   # extracts to $BUILD/python
rm "$BUILD/$TARBALL"

PYBIN="$PY_DIR/bin/python3"
echo "Installing dependencies ..."
"$PYBIN" -m pip install --upgrade pip
"$PYBIN" -m pip install mlx-vlm huggingface_hub hf_transfer

echo "Pruning ..."
find "$PY_DIR" -type d -name "__pycache__" -prune -exec rm -rf {} +
find "$PY_DIR" -type d -name "tests" -prune -exec rm -rf {} +
find "$PY_DIR" -type d -name "test" -prune -exec rm -rf {} +

echo "Done: $PY_DIR"
"$PYBIN" -c "import mlx_vlm, huggingface_hub; print('python env OK')"
```

- [ ] **Step 2: Make executable**

Run: `chmod +x /Users/krishna/Projects/Maya/scripts/build-python-env.sh && echo OK`
Expected: `OK`

- [ ] **Step 3: Shellcheck/syntax check**

Run: `bash -n /Users/krishna/Projects/Maya/scripts/build-python-env.sh && echo "syntax ok"`
Expected: `syntax ok`

- [ ] **Step 4: (Developer-run, not in sandbox) Build the env**

Run on your Mac: `cd /Users/krishna/Projects/Maya && ./scripts/build-python-env.sh`
Expected: ends with `python env OK`. (Downloads ~50 MB python + installs ~1–2 GB of deps. Skip in CI/sandbox.)

- [ ] **Step 5: Commit**

```bash
echo "build/" >> .gitignore
git add scripts/build-python-env.sh .gitignore
git commit -m "build: script to assemble embedded python env"
```

---

## Task 11: build-dmg.sh

**Files:**
- Create: `scripts/build-dmg.sh`

- [ ] **Step 1: Write the script**

Create `scripts/build-dmg.sh`:
```bash
#!/usr/bin/env bash
# Builds, signs, notarizes, and packages Maya.app into Maya.dmg.
# Requires: Apple Developer ID, create-dmg (brew install create-dmg),
# build/python present (run scripts/build-python-env.sh first).
#
# Env required for signing/notarization:
#   DEVELOPER_ID  e.g. "Developer ID Application: Your Name (TEAMID)"
#   TEAM_ID       your 10-char team id
#   APPLE_ID      your Apple ID email
#   APP_PW        an app-specific password
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$(pwd)"
DERIVED="$ROOT/.build/DerivedData"
APP="$DERIVED/Build/Products/Release/Maya.app"
DMG="$ROOT/Maya.dmg"
ENTITLEMENTS="$ROOT/scripts/maya.entitlements"

if [ ! -d "$ROOT/build/python" ]; then
  echo "ERROR: build/python missing. Run scripts/build-python-env.sh first." >&2
  exit 1
fi

echo "Generating project + building Release ..."
xcodegen generate >/dev/null
xcodebuild -project Maya.xcodeproj -scheme Maya \
  -configuration Release -derivedDataPath "$DERIVED" \
  CODE_SIGNING_ALLOWED=NO build

if [ -n "${DEVELOPER_ID:-}" ]; then
  echo "Signing embedded binaries (inside-out) ..."
  # Sign every Mach-O inside the bundle, then the app last.
  find "$APP/Contents/Resources/python" -type f \( -name "*.dylib" -o -name "*.so" \) -print0 |
    while IFS= read -r -d '' lib; do
      codesign --force --options runtime --timestamp --sign "$DEVELOPER_ID" "$lib"
    done
  codesign --force --options runtime --timestamp --sign "$DEVELOPER_ID" \
    "$APP/Contents/Resources/python/bin/python3"
  codesign --force --options runtime --timestamp \
    --entitlements "$ENTITLEMENTS" --sign "$DEVELOPER_ID" "$APP"
  codesign --verify --deep --strict --verbose=2 "$APP"
else
  echo "WARNING: DEVELOPER_ID unset — building an unsigned app (Gatekeeper will block on other Macs)."
fi

echo "Creating DMG ..."
rm -f "$DMG"
if command -v create-dmg >/dev/null; then
  create-dmg --volname "Maya" --app-drop-link 450 180 \
    --icon "Maya.app" 150 180 --window-size 600 400 "$DMG" "$APP"
else
  hdiutil create -volname Maya -srcfolder "$APP" -ov -format UDZO "$DMG"
fi

if [ -n "${DEVELOPER_ID:-}" ] && [ -n "${APPLE_ID:-}" ]; then
  echo "Notarizing ..."
  xcrun notarytool submit "$DMG" --apple-id "$APPLE_ID" --team-id "$TEAM_ID" \
    --password "$APP_PW" --wait
  xcrun stapler staple "$DMG"
fi

echo "Done: $DMG"
```

- [ ] **Step 2: Write the entitlements file**

Create `scripts/maya.entitlements`:
```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>com.apple.security.cs.allow-jit</key>
    <true/>
    <key>com.apple.security.cs.allow-unsigned-executable-memory</key>
    <true/>
    <key>com.apple.security.cs.disable-library-validation</key>
    <true/>
    <key>com.apple.security.network.client</key>
    <true/>
</dict>
</plist>
```

- [ ] **Step 3: Make executable + syntax check**

Run:
```bash
chmod +x /Users/krishna/Projects/Maya/scripts/build-dmg.sh
bash -n /Users/krishna/Projects/Maya/scripts/build-dmg.sh && echo "syntax ok"
```
Expected: `syntax ok`

- [ ] **Step 4: Commit**

```bash
git add scripts/build-dmg.sh scripts/maya.entitlements
git commit -m "build: DMG packaging with codesign + notarization"
```

---

## Task 12: Documentation + final verification

**Files:**
- Modify: `README.md` (add a "Distributing" section)

- [ ] **Step 1: Append a distribution section to README**

Add to `README.md`:
```markdown
## Distributing (self-contained DMG)

Maya bundles its own Python runtime and downloads the model on first run.

1. Build the embedded Python env (Apple Silicon, ~1–2 GB, once):
   ```bash
   ./scripts/build-python-env.sh
   ```
2. Build, sign, notarize, and package:
   ```bash
   export DEVELOPER_ID="Developer ID Application: Your Name (TEAMID)"
   export TEAM_ID=TEAMID APPLE_ID=you@email.com APP_PW=app-specific-pw
   ./scripts/build-dmg.sh
   ```
   Without `DEVELOPER_ID`, an unsigned `Maya.dmg` is produced (recipients must
   right-click → Open).

On first launch the app downloads `mlx-community/gemma-4-12B-it-qat-4bit`
(~10 GB) into `~/Library/Application Support/Maya/models/`. Requires an Apple
Silicon Mac.

Host `Maya.dmg` on object storage (Cloudflare R2 / S3 / B2) and share the URL;
GitHub Releases works only if the DMG stays under 2 GB.
```

- [ ] **Step 2: Final full build (both paths)**

Run the standard build/relaunch loop. Expected: `Build complete!` and `BUILD SUCCEEDED`, app launches, onboarding → setup → chat works with the dev model.

- [ ] **Step 3: Run the python tests**

Run: `cd /Users/krishna/Projects/Maya && python3 tests/test_maya_download.py && python3 -m py_compile maya_bridge.py maya_download.py && echo ALLOK`
Expected: `ALL PASS` then `ALLOK`.

- [ ] **Step 4: Commit**

```bash
git add README.md
git commit -m "docs: self-contained build + distribution instructions"
```

---

## Self-Review

**Spec coverage:**
- Path resolution (remove #filePath) → Tasks 3, 4 ✓
- First-run download (installer + script + progress) → Tasks 2, 5 ✓
- Flow integration (setup screen real progress, routing) → Tasks 6, 8 ✓
- Bridge env model dir → Task 1 ✓
- Build tooling (python env, copy resources, DMG, sign/notarize) → Tasks 9, 10, 11 ✓
- Error handling (retry, completeness marker) → Tasks 2 (`.complete`), 5, 6 (retrySetup), 8 (retry button) ✓
- Verification plan / docs → Task 12 ✓

**Type consistency:** `DownloadProgress` defined in Task 5, used in Tasks 6 & 8. `EngineState` cases (`checking/needsDownload/downloading/loading/ready/generating/failed`) defined in Task 6, consumed in Task 8. `AppPaths.pythonInvocation`/`bridgeScript`/`downloadScript`/`modelDirectory` defined in Task 3, used in Tasks 4 & 5. `ModelInstaller.isInstalled`/`download(onProgress:)` defined in Task 5, used in Task 6. `model.runSetup`/`retrySetup`/`isReady`/`hasFailed`/`downloadProgress` defined in Task 6, used in Task 8. Consistent.

**Placeholder scan:** No TBD/TODO; every code step has full content. Task 6 intentionally writes then replaces `runSetup` (Steps 4→5) to keep the final version clear — both versions are shown in full.

**Scope:** Single cohesive feature (distributable self-contained app). No decomposition needed.
