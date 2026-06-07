# Maya — Self-Contained App with First-Run Model Download

**Date:** 2026-06-07
**Status:** Approved design

## Goal

Make Maya distributable to other Apple Silicon Macs as a signed `.dmg`, with no
prerequisites for the user. The Python runtime (mlx-vlm) is bundled inside the
app; the ~10 GB model is downloaded from Hugging Face on first run into
Application Support. Remove all dependencies on the developer's machine paths.

## Non-Goals (YAGNI)

- Auto-update mechanism
- Model-variant selection / multiple models
- Delta/partial model updates
- Intel Mac support (MLX is Apple Silicon only)

## Decisions (from brainstorming)

- **Python runtime:** bundled inside `Maya.app/Contents/Resources/python/`.
- **Model source:** Hugging Face repo `mlx-community/gemma-4-12B-it-qat-4bit`
  (public), via `huggingface_hub.snapshot_download`.
- **Download progress:** Python downloader computes total repo size, polls
  on-disk bytes on a background thread, emits JSON-line progress the app parses.

## Architecture

### 1. Path resolution — `AppPaths` (new Swift helper)

Replaces the `#filePath`-derived `projectDirectory` in `MayaEngine.swift`.
Resolves from the app bundle with dev fallbacks so the current dev workflow
(`swift build` / `xcodebuild` + local `models/`) keeps working:

| Resource | Production (bundle)                              | Dev fallback                         |
|----------|-------------------------------------------------|--------------------------------------|
| Python   | `Resources/python/bin/python3`                  | `uv` at `/opt/homebrew` or `/usr/local` |
| Bridge   | `Resources/maya_bridge.py`                      | project `maya_bridge.py`             |
| Download | `Resources/maya_download.py`                    | project `maya_download.py`           |
| Model    | `~/Library/Application Support/Maya/models/<id>`| project `models/<id>` if present     |

`<id>` = `gemma-4-12B-it-qat-4bit`.

When the bundled Python is used, the bridge is launched as
`python3 maya_bridge.py` (no `uv run`). When the dev fallback is used, it stays
`uv run --script maya_bridge.py`. The chosen model dir is passed to the bridge
via env var `MAYA_MODEL_DIR`.

### 2. Model presence + first-run download

- `ModelInstaller` (new Swift type): `isModelInstalled` checks for the index
  json, all shard files, and a `.complete` marker (written only after a
  successful download so a partial/aborted download is never treated as valid).
- `download()` launches the bundled Python running `maya_download.py`:
  - `snapshot_download(repo_id="mlx-community/gemma-4-12B-it-qat-4bit",
    local_dir=<model dir>)`, run in a worker thread.
  - Before download, compute `total_bytes` from `HfApi().model_info(..., files_metadata=True)`.
  - A poller thread walks the local dir, sums file sizes, emits
    `{"type":"progress","fraction":F,"downloaded_gb":D,"total_gb":T}` every ~0.5 s.
  - On success: write `.complete`, emit `{"type":"done"}`.
  - On failure: emit `{"type":"error","message":...}`.
- Swift parses stdout lines and publishes progress.

### 3. Onboarding / launch flow integration

- New user: onboarding card → `SetupDownloadView` → chat.
  - `SetupDownloadView` now: if model missing, run `ModelInstaller.download()`
    with **real** progress (replaces the current eased/fake progress); when done,
    load the engine ("waking up"); then finish to chat.
  - If model already present, skip straight to engine load.
- Returning user (onboarding complete): if model present, go straight to chat and
  load engine as today; if model missing, show `SetupDownloadView` first.
- Reuses `DownloadDots`, braille spinner, and the "Downloading Maya … X / 10 GB ·
  NN%" labels. Retry button already present for the failure path.

### 4. Bridge change

`maya_bridge.py`: `MODEL_PATH = os.environ.get("MAYA_MODEL_DIR")` with a fallback
to the existing relative `models/<id>` path. No other behavior change.

### 5. Build tooling (run on the developer's Mac — not verifiable in-sandbox)

- `scripts/build-python-env.sh`
  - Download relocatable CPython (python-build-standalone, aarch64-apple-darwin).
  - Create venv; `pip install mlx-vlm huggingface_hub hf_transfer`.
  - Prune `__pycache__`, tests, and `*.dist-info` extras to cut size.
  - Output `build/python/` (the tree copied into Resources).
- `project.yml`: add a copy-files build phase placing `build/python/`,
  `maya_bridge.py`, `maya_download.py` into `Contents/Resources`.
- `scripts/build-dmg.sh`
  - `xcodebuild` Release.
  - `codesign` with Developer ID + hardened runtime, signing embedded python
    binaries/dylibs (deep, inside-out).
  - `create-dmg` → `xcrun notarytool submit --wait` → `xcrun stapler staple`.
  - Documents required env: `DEVELOPER_ID`, `TEAM_ID`, `APPLE_ID`, `APP_PW`.

### 6. Error handling

- Download failure → retry (resumes via `snapshot_download`).
- No network → surfaced as an error with retry.
- Partial download never validated as complete (`.complete` marker).
- Engine load failure path unchanged (existing `.failed` state + retry).

## Verification plan

- **Testable in this environment (app-side):** `AppPaths` resolution, flow
  switching, progress JSON parsing (with a small mock file / stub), build
  success of Swift targets.
- **NOT verifiable in sandbox (developer must run):** building the ~2 GB Python
  env, the real ~10 GB Hugging Face download, code signing, and notarization
  (require Apple Developer credentials, network, and disk). Delivered as tested
  scripts + a run checklist.

## Risks

- Embedded Python relocation + signing for notarization is fiddly (each `.so`/
  `.dylib` must be signed; hardened runtime may need entitlements for the Python
  process). Mitigation: inside-out `codesign`, documented entitlements.
- mlx-vlm pulling large transitive deps may inflate the app beyond ~2 GB.
  Mitigation: prune step; revisit if size is a problem.
