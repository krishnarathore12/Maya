# Maya — macOS Desktop App UI/UX Design

**Date:** 2026-06-04
**Status:** Design approved, pending spec review
**Topic:** Native macOS SwiftUI app for "Maya", a warm Hinglish AI companion

## 1. Summary

Maya is currently a terminal chat app (`maya.py`) that runs the Gemma 4 12B model
locally on Apple Silicon via MLX. This spec designs a **native macOS app**: a small,
always-on **floating chat panel** with a glowing orb avatar, a "deep night" dark-glass
aesthetic, streaming replies, inline onboarding, and a rolling session-memory model.

The app is a SwiftUI front-end over the `gemma-4-swift-mlx` library
(`Gemma4Swift`), which already implements the `gemma4_unified` architecture and
supports streaming, multi-turn, text-only chat. The 12B variant is not in that
library's pre-registered model list and must be added as a model config entry
(the architecture is supported; only the 12B size registration is missing).

## 2. Goals & non-goals

**Goals**
- A desktop companion that feels "present but calm" — always visible, never noisy.
- Preserve Maya's persona and the behavior already tuned in `maya.py` (Hinglish,
  short replies, light emoji, text-only honesty, in-chat game suggestions).
- Keep follow-up replies fast (reuse the KV cache; bound context via session memory).
- Remember the user across launches without unbounded context growth.

**Non-goals (YAGNI)**
- No image/audio/video input (text-only, like `maya.py`).
- No multi-conversation management, no accounts, no cloud sync.
- No window resizing in v1 (fixed small size, draggable).
- No Swift port of the model architecture (use `gemma-4-swift-mlx` as-is).

## 3. Form factor & visual design (approved)

- **Floating desktop buddy** — an always-on small panel (~300pt wide), not a
  full window. Lives in the **menu bar, not the Dock**.
- **Always-on compact chat** — the panel always shows the last several messages;
  the orb is the header avatar.
- **Deep night aesthetic** — dark glass panel
  (`linear-gradient(160deg,#15131f,#0d0b14)`, 1px `#2a2540` border, ~16pt radius).
- **Orb** — a **diffused** glowing presence (no hard edge): radial gradient fading
  to transparent with a soft blur and outer glow. Tighter/brighter at header size
  (~22–26pt) for legibility; fuller and mistier in the large onboarding and typing
  states. Reference treatment:
  `radial-gradient(circle at 42% 36%, #efe2ff 0%, #a07cff 22%, rgba(122,80,255,0.22) 50%, rgba(106,60,255,0) 82%)` + `blur(~4px)` + `box-shadow 0 0 44px #7a50ff99`.
- **Message bubbles** — Maya: dark violet-grey (`#221d33`) left-aligned; user:
  solid purple (`#6a3cff`) right-aligned. White text.

### Layout
- **Header:** orb avatar · "Maya" · status word (`online` / `thinking…` /
  `waking up…`) · `⋯` menu.
- **Messages:** scrollable history of recent turns.
- **Input bar:** "message Maya…" field + send; Enter sends.

### States
- **Chatting** — normal view.
- **Typing** — orb brightens and pulses while the reply **streams token-by-token**.
  The orb *is* the indicator; no separate spinner.
- **First run (onboarding)** — orb greets and asks **name → age → gender** inline,
  each skippable, then drops straight into chat. No separate wizard window.
- **Loading** — orb shows a gentle "waking up…" state, input disabled, until the
  model is resident.
- **Error** — model load failure shows a calm "I couldn't wake up" + Retry; a
  mid-reply generation error keeps the partial text and shows a quiet retry.

### `⋯` menu
- **New chat** (reset current session)
- **Settings** (temperature, context size, launch-at-login)
- **Keep on top** (toggle)
- **Quit**

## 4. Window behavior (approved)

- **Always-on-top** by default (toggle via ⋯ → Keep on top).
- **Shows on all Spaces** so Maya follows across workspaces.
- **Fixed small size, draggable, remembers last position** between launches.
  No resize handles in v1.
- **Menu-bar item, not Dock.** Closing the panel hides it; the menu-bar icon
  reopens it. Quit is explicit.

## 5. Model loading (approved)

- **Load once at launch**, in the background; orb shows "waking up…" until ready.
- **Stays resident** in memory for the app's lifetime (no per-message reload).
- **Persistent KV cache** reused across turns within a session (carried over from
  `maya.py`) so follow-ups don't re-prefill the whole transcript.
- **Optional launch-at-login** (Settings, off by default) so Maya can be pre-warmed.

**Trade-offs (accepted):** a multi-GB model stays resident in RAM the whole time
the app runs (real cost on a 16GB Mac); launch-at-login + always-resident means
memory use from boot if enabled.

## 6. Conversation memory (approved)

- **Persists across launches.**
- A **session** is a continuous stretch of chatting. After **30 minutes of
  inactivity**, the session closes.
- On close, `MayaEngine` uses the model to **generate a short summary** of that
  session.
- The **next session starts fresh** (empty transcript → short prompt → fast,
  bounded context). The summary is **injected into the system prompt** as "recent
  memory" so Maya remembers the gist. Injecting at the (stable) system-prompt
  position keeps the cached prefix intact for KV-cache reuse within the session.
- A **running long-term memory** accumulates: each new session summary folds into
  the existing memory and is re-summarized so it stays bounded over time.
- **New chat** wipes the current session transcript; long-term memory is separate
  and is not cleared by New chat.
- **Profile** (name/age/gender) is persisted separately and never re-asked.

## 7. Architecture & components

Four isolated units, each independently understandable and testable:

### 7.1 `MayaEngine` (model layer)
Wraps `gemma-4-swift-mlx`. Sole owner of the model.
- Loads the 12B 4-bit quant once; holds it resident.
- Exposes `stream(reply:) -> AsyncStream<String>` (or equivalent) yielding tokens.
- Owns the carried-over `maya.py` logic: **system prompt**, **stop-token** handling
  (cut the hidden `<|channel>` thought block), **timestamp-in-user-message**, and
  the **persistent KV cache**.
- Provides `summarize(session:) -> String` for the memory model.
- Depends on: `gemma-4-swift-mlx`, the model files. Knows nothing about the UI.

### 7.2 `Conversation` (state/store)
- Holds the current session's messages, the onboarding profile, and long-term
  memory.
- Exposes actions: append message, reset (New chat), close-session-and-summarize.
- Owns persistence (Section 8). Pure data; testable without a model.

### 7.3 SwiftUI views
- `PanelView` — header + message list + input.
- `OrbView` — reusable diffused/pulsing orb (idle, typing, waking, error variants).
- `OnboardingView` — inline name→age→gender greeting.
- `SettingsView` — temperature, context size, launch-at-login.
- Declarative; render `Conversation` state and `MayaEngine` output.

### 7.4 `AppShell`
- Menu-bar item, floating-window hosting (always-on-top, all-Spaces), position
  memory, launch-at-login, inactivity timer that triggers session close/summary.
- Isolates macOS plumbing from chat logic.

## 8. Persistence

Local files in the app's Application Support directory:
- **Profile** — name, age, gender (small JSON). Written after onboarding.
- **Current session** — message transcript, last-activity timestamp.
- **Long-term memory** — the bounded running summary.
- **Window state** — last position, on-top/all-Spaces toggles, settings.

No cloud, no external services. Inactivity timer + last-activity timestamp drive
the 30-minute session-close logic (also evaluated on launch: if >30 min elapsed
since last activity, close and summarize the prior session before showing chat).

## 9. Error handling

- **Model load failure** → orb "I couldn't wake up" state + Retry. No crash.
- **Generation error mid-reply** → keep partial text, show a quiet "…" retry.
- **Summarization failure** → fall back to carrying a short tail of the prior
  transcript (or skip memory injection) rather than blocking the new session.

## 10. Testing

- **Unit (no model):** `Conversation` (append/reset/session-close), prompt
  building, stop-token trimming, timestamp formatting, memory-fold logic,
  30-min inactivity decision.
- **Integration (slow, loads model):** `MayaEngine` actually loads the 12B quant
  and streams a short reply; one summarization round-trip.

## 11. Key risks & open items

- **12B registration in `gemma-4-swift-mlx`** — architecture is supported; the
  12B size needs a model-config entry and a compatible 4-bit MLX quant (likely the
  existing local `./models/gemma-4-12B-it-4bit` folder). Verify the loader accepts
  it; small risk of a per-size config tweak. This is the first implementation step.
- **Memory footprint** — 12B 4-bit resident on a 16GB Mac is tight; keep the
  context window capped (carry over the `--context 4096` instinct).
- **Single-maintainer dependency** — `gemma-4-swift-mlx` is third-party; pin a
  known-good version.

## 12. Carried-over behavior from `maya.py` (must preserve)

- Maya persona system prompt (warm Hinglish, short replies).
- No quoting/echoing the user; no meta-commentary on tone.
- Sparing emoji (most replies none, at most one, no repeats).
- Text-only honesty (never offer call/video/photos/etc.); suggest in-chat games
  when the chat goes quiet.
- Timestamp prefixed into each user message (context only, never echoed).
- Onboarding: name/age/gender, skippable.
- Stop generation at the `<|channel>` thought block (token 100).
- Persistent KV cache reused across turns.
