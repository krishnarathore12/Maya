# Maya

A native macOS companion powered by the local 4-bit Gemma 4 Unified 12B
checkpoint in `models/gemma-4-12B-it-qat-4bit`.

## Native macOS app

The Swift app in `Sources/MayaApp` provides:

- a regular Dock app plus a menu-bar shortcut
- a floating chat panel that follows all Spaces
- native SwiftUI, speech, and image-picking UI
- persistent local Python inference through `mlx-vlm`
- microphone dictation through Apple's on-device Speech framework when available
- the exact local `gemma4_unified` checkpoint through a JSON-lines Python bridge

### Prerequisites

1. Install the full Xcode application from Apple.
2. Select it as the active developer directory:

   ```bash
   sudo xcode-select --switch /Applications/Xcode.app/Contents/Developer
   sudo xcodebuild -license accept
   ```

3. Install XcodeGen and `uv`:

   ```bash
   brew install xcodegen uv
   ```

### Generate and run

```bash
xcodegen generate
open Maya.xcodeproj
```

In Xcode, select the `Maya` scheme and **My Mac**, then press Run. Maya appears
in both the Dock and menu bar. The first launch takes roughly 10-20 seconds to
initialize the 10 GB local checkpoint. Wait for `waking up...` to become
`online`.

You can also build from Terminal:

```bash
xcodebuild \
  -project Maya.xcodeproj \
  -scheme Maya \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath .build/DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  build

open .build/DerivedData/Build/Products/Debug/Maya.app
```

macOS asks for microphone and speech-recognition access the first time the mic
button is used. The photo button attaches an image to the next message.

## Legacy terminal client

```bash
uv run maya.py
```

Options:

```bash
uv run maya.py --context 2048
uv run maya.py --temperature 0.6
uv run maya.py --max-tokens 256
```

In chat, `/reset` clears memory, `/exit` quits, and `Ctrl-C` exits.

## Memory notes

- The local checkpoint is about 10 GB and is memory mapped by MLX.
- The app starts `maya_bridge.py` once and keeps the model process alive between
  messages, so follow-up replies reuse conversation and model caches.
- The native app uses an 8192-token KV cache.
- Close memory-heavy apps if macOS reports memory pressure.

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
