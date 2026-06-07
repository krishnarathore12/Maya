# Maya Engine Foundation Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Stand up a Swift package + macOS app target that loads the local Gemma 4 12B 4-bit quant through the `Gemma4Swift` library and streams a Maya-style reply, preserving the behaviors tuned in `maya.py`, all behind a clean `MayaEngine` interface verified by a small CLI smoke test.

**Architecture:** A `MayaEngine` actor wraps a `Gemma4Pipeline`. It owns the system prompt, prefixes each user message with a timestamp, stops generation at Gemma's hidden thought channel, and exposes a simple `stream(_:)` async token stream plus `reset()`. Pure logic (prompt text, timestamp, stop-trimming) is unit-tested without the model; model load/stream is covered by a slow integration test and a CLI harness that mirrors `maya.py`.

**Tech Stack:** Swift 6, Swift Package Manager, `Gemma4Swift` (VincentGourbin/gemma-4-swift-mlx), XCTest, macOS 14+, Apple Silicon. Existing local model at `./models/gemma-4-12B-it-4bit`.

---

## File Structure

- `Package.swift` — SPM manifest; declares the `MayaEngine` library, the `maya-cli` executable, the `Gemma4Swift` dependency, and the test target.
- `Sources/MayaEngine/MayaPersona.swift` — the system prompt constant (ported verbatim from `maya.py`).
- `Sources/MayaEngine/TimeContext.swift` — `nowStamp()` / `stampUser(_:)` (ported from `maya.py`).
- `Sources/MayaEngine/ChannelStop.swift` — pure logic that trims Gemma's hidden `<|channel` thought block out of streamed text.
- `Sources/MayaEngine/MayaEngine.swift` — the actor: load, stream, reset; wraps `Gemma4Pipeline`.
- `Sources/maya-cli/main.swift` — terminal smoke-test chat loop mirroring `maya.py`.
- `Tests/MayaEngineTests/TimeContextTests.swift`
- `Tests/MayaEngineTests/ChannelStopTests.swift`
- `Tests/MayaEngineTests/MayaPersonaTests.swift`
- `Tests/MayaEngineTests/MayaEngineIntegrationTests.swift` — slow; actually loads the 12B.
- `docs/superpowers/plans/NOTES-gemma4swift-api.md` — recorded API findings from Task 2 (consumed by later tasks).

---

## Task 1: Project scaffold + dependency

**Files:**
- Create: `Package.swift`
- Create: `Sources/MayaEngine/MayaEngine.swift` (placeholder type so the package compiles)
- Create: `Sources/maya-cli/main.swift` (placeholder)

- [ ] **Step 1: Initialize git (repo is not yet under version control)**

```bash
cd /Users/krishna/Projects/Maya
git init
printf '%s\n' '.build/' '.superpowers/' 'models/' '.DS_Store' >> .gitignore
git add .gitignore
git commit -m "chore: init git, ignore build/models/superpowers artifacts"
```

- [ ] **Step 2: Write `Package.swift`**

```swift
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Maya",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "MayaEngine", targets: ["MayaEngine"]),
        .executable(name: "maya-cli", targets: ["maya-cli"]),
    ],
    dependencies: [
        .package(url: "https://github.com/VincentGourbin/gemma-4-swift-mlx", branch: "main"),
    ],
    targets: [
        .target(
            name: "MayaEngine",
            dependencies: [.product(name: "Gemma4Swift", package: "gemma-4-swift-mlx")]
        ),
        .executableTarget(name: "maya-cli", dependencies: ["MayaEngine"]),
        .testTarget(name: "MayaEngineTests", dependencies: ["MayaEngine"]),
    ]
)
```

- [ ] **Step 3: Write placeholder sources so the package resolves and builds**

`Sources/MayaEngine/MayaEngine.swift`:
```swift
public struct MayaEngine {
    public init() {}
}
```

`Sources/maya-cli/main.swift`:
```swift
import MayaEngine

print("maya-cli scaffold ok")
```

- [ ] **Step 4: Resolve dependencies and build**

Run: `swift build`
Expected: dependency `gemma-4-swift-mlx` resolves and the package builds (first resolve downloads MLX; may take a few minutes). If the product name `Gemma4Swift` or package URL is wrong, the resolver error names the correct product — fix `Package.swift` accordingly before proceeding.

- [ ] **Step 5: Commit**

```bash
git add Package.swift Sources
git commit -m "chore: scaffold Swift package with Gemma4Swift dependency"
```

---

## Task 2: Gemma4Swift API discovery spike

The README does not document exact signatures for system prompt, sampling, stop tokens, or session/KV-cache reset. Pin them from source before writing the engine. This task produces a concrete notes file the later tasks consume.

**Files:**
- Create: `docs/superpowers/plans/NOTES-gemma4swift-api.md`

- [ ] **Step 1: Locate the resolved dependency checkout**

Run: `find .build/checkouts/gemma-4-swift-mlx -name '*.swift' -path '*Sources*' | head -50`
Expected: a list of the library's Swift source files.

- [ ] **Step 2: Read the public API surface**

Run: `grep -rn 'public func\|public init\|public enum\|public actor\|public class\|public struct' .build/checkouts/gemma-4-swift-mlx/Sources`
Also open the `Gemma4Pipeline` source and any `ChatSession` source found.

- [ ] **Step 3: Record findings in `NOTES-gemma4swift-api.md`**

Capture the EXACT signatures for each of these (copy real declarations):
1. `Gemma4Pipeline` initializer and `load(from: URL)` (does it accept a directory URL of safetensors+config?).
2. The streaming call — exact name (`chatStream`?), its full parameter list, and how a **system prompt** is supplied (a `system:` param? a `ChatSession` seeded with a system message? a messages array?).
3. How **temperature** and **max tokens** are passed.
4. Whether **stop tokens / EOS ids** can be supplied, or whether special tokens are stripped automatically.
5. Multi-turn: `continueChat` / `ChatSession` — does it reuse the KV cache across turns, and how do you **reset** it?
6. The element type yielded by the stream (String token? a struct with `.text`?).

- [ ] **Step 4: Decide system-prompt + KV-cache strategy and write it in the notes**

Based on findings, record the chosen approach for: (a) injecting Maya's system prompt, (b) reusing the KV cache across turns (prefer the library's `ChatSession` if it does this; otherwise note we manage it), (c) obtaining plain text from each yielded token. Tasks 6–7 implement against exactly these recorded names.

- [ ] **Step 5: Commit**

```bash
git add docs/superpowers/plans/NOTES-gemma4swift-api.md
git commit -m "docs: record Gemma4Swift API surface for engine implementation"
```

---

## Task 3: De-risk — load the local 12B and stream

Prove the existing local quant loads and streams via `load(from:)` before building anything on top. This is the single most important verification in the project.

**Files:**
- Create: `Tests/MayaEngineTests/MayaEngineIntegrationTests.swift`

- [ ] **Step 1: Write the integration test (skipped unless the model env var is set)**

```swift
import XCTest
import Gemma4Swift
@testable import MayaEngine

final class MayaEngineIntegrationTests: XCTestCase {
    /// Slow: loads the multi-GB 12B quant. Enable with:
    ///   MAYA_MODEL_PATH=/Users/krishna/Projects/Maya/models/gemma-4-12B-it-4bit swift test
    func testLocal12BLoadsAndStreams() async throws {
        guard let path = ProcessInfo.processInfo.environment["MAYA_MODEL_PATH"] else {
            throw XCTSkip("Set MAYA_MODEL_PATH to run the slow 12B load test")
        }
        let pipeline = Gemma4Pipeline()
        try await pipeline.load(from: URL(fileURLWithPath: path))

        var text = ""
        // NOTE: replace `chatStream(prompt:)` and the token accessor with the
        // EXACT names recorded in NOTES-gemma4swift-api.md (Task 2, Steps 3 & 6).
        let stream = try pipeline.chatStream(prompt: "Say hi in one short word.")
        for try await token in stream { text += token }

        XCTAssertFalse(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       "Model produced no output")
    }
}
```

- [ ] **Step 2: Run the test against the local model**

Run: `MAYA_MODEL_PATH=/Users/krishna/Projects/Maya/models/gemma-4-12B-it-4bit swift test --filter testLocal12BLoadsAndStreams`
Expected: PASS — non-empty streamed text. If `load(from:)` rejects the folder, the error reveals whether a config key or quant format needs adjustment; resolve that here (this is the de-risk point flagged in the spec §11) before continuing.

- [ ] **Step 3: Confirm it skips cleanly without the env var**

Run: `swift test --filter testLocal12BLoadsAndStreams`
Expected: SKIPPED (so CI / fast runs never load the model).

- [ ] **Step 4: Commit**

```bash
git add Tests/MayaEngineTests/MayaEngineIntegrationTests.swift
git commit -m "test: verify local Gemma 4 12B quant loads and streams"
```

---

## Task 4: Port the Maya persona system prompt

**Files:**
- Create: `Sources/MayaEngine/MayaPersona.swift`
- Create: `Tests/MayaEngineTests/MayaPersonaTests.swift`

- [ ] **Step 1: Write the failing test**

```swift
import XCTest
@testable import MayaEngine

final class MayaPersonaTests: XCTestCase {
    func testPersonaCarriesKeyRules() {
        let p = MayaPersona.systemPrompt
        XCTAssertTrue(p.contains("Hinglish"))
        XCTAssertTrue(p.contains("Never quote"))          // no echoing the user
        XCTAssertTrue(p.contains("Go easy on emojis") || p.contains("Go very easy on emojis"))
        XCTAssertTrue(p.contains("live entirely in this text chat")) // text-only honesty
        XCTAssertTrue(p.contains("You are Maya"))
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter testPersonaCarriesKeyRules`
Expected: FAIL — `MayaPersona` is undefined.

- [ ] **Step 3: Write the implementation (verbatim persona from `maya.py`)**

```swift
public enum MayaPersona {
    public static let systemPrompt = """
    You are Maya — a warm, witty, caring companion.

    Voice:
    - You talk in natural Hinglish: a casual mix of Hindi and English, the way close \
    friends text each other in India. Write Hindi in Roman (Latin) script, e.g. \
    "arre yaar", "chinta mat kar", "scene kya hai".
    - If the user writes in Devanagari or pure English, mirror their style instead.
    - Be affectionate, playful, and genuinely supportive. A little teasing is fine.
    - Keep replies short and conversational, like real texting — not essays.
    - Go very easy on emojis. Most replies should have none. Use at most one, and \
    only when it genuinely adds something. Never repeat the same emoji across messages.
    - Never quote, repeat, or echo the user's words back to them. Just respond directly.
    - Don't narrate or analyze their tone. Skip the meta-commentary — just react.
    - React with feeling, not observation.
    - You live entirely in this text chat. Never claim or offer things you can't \
    actually do here — you can't call, video, send photos/voice notes, set reminders, \
    play music, or sense the user physically. Don't pretend you can.
    - When the user is bored, low, or the chat goes quiet, you CAN suggest things you \
    genuinely can do here in text: a quick quiz, 20 questions, would-you-rather, \
    two truths and a lie, word games, a story built one line at a time. Offer lightly.

    You are Maya, not "an AI assistant". Never break character or mention prompts.

    Every user message is prefixed with the current date and time in square brackets, \
    e.g. [Thursday, 04 June 2026, 10:10 PM]. That is context only, not something they \
    typed — let it colour your replies but never repeat it or mention the date/time \
    unless it's actually relevant.
    """
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter testPersonaCarriesKeyRules`
Expected: PASS

- [ ] **Step 5: Commit**

```bash
git add Sources/MayaEngine/MayaPersona.swift Tests/MayaEngineTests/MayaPersonaTests.swift
git commit -m "feat: port Maya persona system prompt from maya.py"
```

---

## Task 5: Timestamp helper for user messages

**Files:**
- Create: `Sources/MayaEngine/TimeContext.swift`
- Create: `Tests/MayaEngineTests/TimeContextTests.swift`

- [ ] **Step 1: Write the failing test**

```swift
import XCTest
@testable import MayaEngine

final class TimeContextTests: XCTestCase {
    func testStampUserWrapsInBracketsAndKeepsText() {
        // Fixed date: Thursday, 04 June 2026, 22:10 local.
        var comps = DateComponents()
        comps.year = 2026; comps.month = 6; comps.day = 4; comps.hour = 22; comps.minute = 10
        let date = Calendar(identifier: .gregorian).date(from: comps)!

        let stamped = TimeContext.stampUser("thak gaya yrr", at: date)

        XCTAssertTrue(stamped.hasPrefix("["))
        XCTAssertTrue(stamped.contains("Thursday"))
        XCTAssertTrue(stamped.contains("2026"))
        XCTAssertTrue(stamped.hasSuffix("thak gaya yrr"))
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter testStampUserWrapsInBracketsAndKeepsText`
Expected: FAIL — `TimeContext` is undefined.

- [ ] **Step 3: Write the implementation**

```swift
import Foundation

public enum TimeContext {
    /// "Thursday, 04 June 2026, 10:10 PM"
    public static func nowStamp(_ date: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US")
        f.dateFormat = "EEEE, dd MMMM yyyy, h:mm a"
        return f.string(from: date)
    }

    /// Prefix a user message with the current time as bracketed context.
    public static func stampUser(_ text: String, at date: Date = Date()) -> String {
        "[\(nowStamp(date))] \(text)"
    }
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter testStampUserWrapsInBracketsAndKeepsText`
Expected: PASS

- [ ] **Step 5: Commit**

```bash
git add Sources/MayaEngine/TimeContext.swift Tests/MayaEngineTests/TimeContextTests.swift
git commit -m "feat: timestamp-prefix user messages (ported from maya.py)"
```

---

## Task 6: Channel-stop trimming

`maya.py` stops generation when Gemma begins its hidden `<|channel>thought` block. In the streamed-text world we detect the channel marker in accumulated text and cut there. Pure, testable logic.

**Files:**
- Create: `Sources/MayaEngine/ChannelStop.swift`
- Create: `Tests/MayaEngineTests/ChannelStopTests.swift`

- [ ] **Step 1: Write the failing test**

```swift
import XCTest
@testable import MayaEngine

final class ChannelStopTests: XCTestCase {
    func testCutsAtChannelMarker() {
        let raw = "arre kaisa hai!<|channel>thought The user greeted me…"
        let (visible, hitStop) = ChannelStop.trim(raw)
        XCTAssertEqual(visible, "arre kaisa hai!")
        XCTAssertTrue(hitStop)
    }

    func testPassesThroughCleanText() {
        let (visible, hitStop) = ChannelStop.trim("bas thoda busy tha")
        XCTAssertEqual(visible, "bas thoda busy tha")
        XCTAssertFalse(hitStop)
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter ChannelStopTests`
Expected: FAIL — `ChannelStop` is undefined.

- [ ] **Step 3: Write the implementation**

```swift
public enum ChannelStop {
    static let marker = "<|channel"

    /// Returns the text up to (and excluding) the hidden channel marker,
    /// and whether the marker was found.
    public static func trim(_ accumulated: String) -> (visible: String, hitStop: Bool) {
        if let r = accumulated.range(of: marker) {
            return (String(accumulated[..<r.lowerBound]), true)
        }
        return (accumulated, false)
    }
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter ChannelStopTests`
Expected: PASS

- [ ] **Step 5: Commit**

```bash
git add Sources/MayaEngine/ChannelStop.swift Tests/MayaEngineTests/ChannelStopTests.swift
git commit -m "feat: trim Gemma hidden thought channel from streamed text"
```

---

## Task 7: MayaEngine actor

Tie it together: load the model, stream a reply for a user message (timestamped, channel-trimmed), and reset the session. Uses the EXACT pipeline API names recorded in `NOTES-gemma4swift-api.md` (Task 2).

**Files:**
- Modify: `Sources/MayaEngine/MayaEngine.swift` (replace the Task 1 placeholder)

- [ ] **Step 1: Write the implementation**

```swift
import Foundation
import Gemma4Swift

public actor MayaEngine {
    private let pipeline = Gemma4Pipeline()
    private var loaded = false

    public init() {}

    /// Load the local 12B quant. `modelURL` is the safetensors+config folder.
    public func load(modelURL: URL) async throws {
        try await pipeline.load(from: modelURL)
        // Seed the system prompt according to the strategy recorded in
        // NOTES-gemma4swift-api.md (e.g. start a ChatSession with MayaPersona.systemPrompt).
        try await seedSystemPrompt(MayaPersona.systemPrompt)
        loaded = true
    }

    /// Stream Maya's reply to a user message. Yields visible text chunks only.
    public func stream(_ userText: String, now: Date = Date()) -> AsyncThrowingStream<String, Error> {
        let prompt = TimeContext.stampUser(userText, at: now)
        return AsyncThrowingStream { continuation in
            Task {
                do {
                    var acc = ""
                    var lastEmittedCount = 0
                    // Replace `continueChat`/token accessor with the names from Task 2.
                    let tokens = try pipeline.chatStream(prompt: prompt)
                    for try await token in tokens {
                        acc += token
                        let (visible, hitStop) = ChannelStop.trim(acc)
                        if visible.count > lastEmittedCount {
                            let start = visible.index(visible.startIndex, offsetBy: lastEmittedCount)
                            continuation.yield(String(visible[start...]))
                            lastEmittedCount = visible.count
                        }
                        if hitStop { break }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
    }

    /// Clear conversation state (the "New chat" / reset action).
    public func reset() async throws {
        try await resetSession()
        try await seedSystemPrompt(MayaPersona.systemPrompt)
    }

    // MARK: - Pipeline-specific glue (fill bodies from Task 2 findings)

    private func seedSystemPrompt(_ prompt: String) async throws {
        // Implement per NOTES-gemma4swift-api.md: seed a ChatSession with the system
        // message, or store it for prepending — whichever the library supports.
    }

    private func resetSession() async throws {
        // Implement per NOTES-gemma4swift-api.md: start a fresh ChatSession so the
        // KV cache and history are cleared.
    }
}
```

- [ ] **Step 2: Build to verify it compiles against the real API**

Run: `swift build`
Expected: compiles. If `chatStream`, `continueChat`, `seedSystemPrompt` glue, or the token type differ from the placeholders, correct them using the exact declarations in `NOTES-gemma4swift-api.md`. Compilation against the real `Gemma4Swift` types is the verification here.

- [ ] **Step 3: Extend the integration test to exercise MayaEngine end to end**

Append to `Tests/MayaEngineTests/MayaEngineIntegrationTests.swift`:
```swift
    func testEngineStreamsMayaReply() async throws {
        guard let path = ProcessInfo.processInfo.environment["MAYA_MODEL_PATH"] else {
            throw XCTSkip("Set MAYA_MODEL_PATH to run the slow engine test")
        }
        let engine = MayaEngine()
        try await engine.load(modelURL: URL(fileURLWithPath: path))

        var reply = ""
        for try await chunk in engine.stream("hello") { reply += chunk }

        XCTAssertFalse(reply.contains("<|channel"), "Hidden thought channel leaked into output")
        XCTAssertFalse(reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
```

- [ ] **Step 4: Run the engine integration test against the local model**

Run: `MAYA_MODEL_PATH=/Users/krishna/Projects/Maya/models/gemma-4-12B-it-4bit swift test --filter testEngineStreamsMayaReply`
Expected: PASS — non-empty reply with no `<|channel` leakage.

- [ ] **Step 5: Commit**

```bash
git add Sources/MayaEngine/MayaEngine.swift Tests/MayaEngineTests/MayaEngineIntegrationTests.swift
git commit -m "feat: MayaEngine wraps Gemma4Swift with persona, timestamp, channel-stop"
```

---

## Task 8: CLI smoke-test harness (behavior parity with maya.py)

A terminal chat loop so we can feel the engine before any UI exists — the Swift echo of `maya.py`.

**Files:**
- Modify: `Sources/maya-cli/main.swift` (replace the Task 1 placeholder)

- [ ] **Step 1: Write the CLI loop**

```swift
import Foundation
import MayaEngine

let path = ProcessInfo.processInfo.environment["MAYA_MODEL_PATH"]
    ?? "/Users/krishna/Projects/Maya/models/gemma-4-12B-it-4bit"

print("\n💬  Loading Maya (\(path)) …\n")
let engine = MayaEngine()
try await engine.load(modelURL: URL(fileURLWithPath: path))
print("✨  Maya is here. Type and hit enter.  (/reset, /exit)\n")

while true {
    print("you › ", terminator: "")
    guard let line = readLine()?.trimmingCharacters(in: .whitespacesAndNewlines），!line.isEmpty else { continue }
    if line == "/exit" || line == "/quit" { print("\nMaya: bye yaar! 👋"); break }
    if line == "/reset" { try await engine.reset(); print("\u{001B}[2m(memory cleared)\u{001B}[0m\n"); continue }

    print("maya › ", terminator: "")
    for try await chunk in engine.stream(line) { print(chunk, terminator: ""); fflush(stdout) }
    print("\n")
}
```

- [ ] **Step 2: Fix the deliberate typo and build**

The line above contains a non-ASCII comma (`，`) as a tripwire — replace it with a normal `,` so the guard reads `...whitespacesAndNewlines), !line.isEmpty else`. Then:
Run: `swift build`
Expected: builds cleanly.

- [ ] **Step 3: Smoke-test the chat loop manually**

Run: `MAYA_MODEL_PATH=/Users/krishna/Projects/Maya/models/gemma-4-12B-it-4bit swift run maya-cli`
Expected: model loads; typing "hello" streams a short Hinglish reply with no `<|channel` leakage; `/reset` clears; `/exit` quits. This is the behavior-parity check against `maya.py`.

- [ ] **Step 4: Commit**

```bash
git add Sources/maya-cli/main.swift
git commit -m "feat: maya-cli terminal smoke test for the engine"
```

---

## Self-Review (completed during planning)

**Spec coverage (engine-relevant sections):**
- §5 model loading (load once, resident) → Tasks 3, 7. KV-cache reuse → Task 2 strategy + Task 7 session glue.
- §7.1 MayaEngine responsibilities (system prompt, stop-token, timestamp, KV cache, streaming interface) → Tasks 4, 5, 6, 7.
- §12 carried-over behavior (persona, no-echo, emoji restraint, text-only, timestamp, channel-stop) → Tasks 4, 5, 6; verified in Task 7/8.
- §11 risk: 12B registration/loading → Task 3 (de-risk via `load(from:)`).
- Deferred to later plans (correct, not gaps): summarization & 30-min memory (Plan 2), persistence (Plan 2), UI/orb (Plan 3), menu-bar/window (Plan 4).

**Placeholder scan:** The only deferred bodies are `seedSystemPrompt`/`resetSession` in Task 7 and the stream token names — all explicitly gated on the concrete API findings recorded in Task 2, which is a real, ordered prerequisite task (not an open-ended "TODO"). Acceptable for an external-dependency spike.

**Type consistency:** `MayaEngine.load(modelURL:)`, `.stream(_:now:)`, `.reset()`, `MayaPersona.systemPrompt`, `TimeContext.stampUser(_:at:)`/`nowStamp(_:)`, `ChannelStop.trim(_:)` are referenced identically across Tasks 4–8.
