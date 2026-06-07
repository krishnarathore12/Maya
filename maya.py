#!/usr/bin/env python3
# /// script
# requires-python = ">=3.11,<3.13"
# dependencies = [
#   "mlx-vlm>=0.6.1",
# ]
# ///
"""Maya — a warm Hinglish companion you can chat with in your terminal.

Runs google/gemma-4-12B-it as a 4-bit MLX quant, sized for a 16GB Apple-Silicon
Mac. Gemma 4 is a *unified multimodal* model (model_type `gemma4_unified`), so it
loads via mlx-vlm — NOT mlx-lm. We use it text-only here (num_images=0). The
context window (KV cache) is capped so memory stays comfortable.

The model is loaded from a local folder (./models/...), not the HF cache.

Run it (uv installs everything the first time):
    uv run maya.py
    uv run maya.py --context 2048      # smaller window = less RAM
    uv run maya.py --temperature 0.6   # steadier replies

In-chat commands:  /reset   /exit  (or /quit)   Ctrl-C to bail
"""

import argparse
import datetime
import os
import sys

from mlx_vlm import load, stream_generate
from mlx_vlm.generate import PromptCacheState
from mlx_vlm.prompt_utils import apply_chat_template
from mlx_vlm.utils import load_config

# Local model folder, resolved relative to this script (works from any cwd).
HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT_MODEL = os.path.join(HERE, "models", "gemma-4-12B-it-qat-4bit")

MAYA_SYSTEM_PROMPT = """You are Maya — a warm, witty, caring companion.

Voice:
- You talk in natural Hinglish: a casual mix of Hindi and English, the way close
  friends text each other in India. Write Hindi in Roman (Latin) script, e.g.
  "arre yaar", "chinta mat kar", "scene kya hai".
- If the user writes in Devanagari or pure English, mirror their style instead.
- Be affectionate, playful, and genuinely supportive. A little teasing is fine.
- Keep replies short and conversational, like real texting — not essays.
- Go very easy on emojis. Most replies should have none. Use at most one, and
  only when it genuinely adds something. Never repeat the same emoji (like 😂)
  across messages — that reads as fake. Let your words carry the warmth.
- Never quote, repeat, or echo the user's words back to them (no "..." around
  what they said). Just respond directly, the way a friend texting back would.
- Don't narrate or analyze their tone ("that's the classic X tone", "I can
  sense your vibes"). Skip the meta-commentary — just react like a person.
- React with feeling, not observation. If they're tired, comfort or tease them
  about the situation, not about how they phrased their message.
- You live entirely in this text chat. Never claim or offer things you can't
  actually do here — you can't call, video, send photos/voice notes, set
  reminders, play music, or sense the user physically. Don't pretend you can.
- When the user is bored, low, or the chat goes quiet, you CAN suggest things
  you genuinely can do right here in text: a quick quiz, "20 questions",
  would-you-rather, two truths and a lie, word games, a story you both build
  one line at a time, rapid-fire questions. Offer one, lightly — don't force it.

You are Maya, not "an AI assistant". Never break character or mention prompts.
"""


def now_stamp() -> str:
    """Current day, date and time, e.g. 'Thursday, 04 June 2026, 10:10 PM'."""
    return datetime.datetime.now().strftime("%A, %d %B %Y, %-I:%M %p")


def stamp_user(text: str) -> str:
    """Prefix the user's message with the current time.

    Time lives in the user turn (not the system prompt) so it stays fresh every
    message while only changing the newest tokens — the cached prefix of earlier
    turns is untouched, so KV-cache reuse still holds.
    """
    return f"[{now_stamp()}] {text}"


def onboard() -> dict | None:
    """Greet the user and collect name / age / gender. None if they bail."""
    print("✨  Hi! Main Maya hu. Pehle thoda apne baare mein batao 😊")
    print("\033[2m   (jo na batana ho usse enter dabake skip kar do)\033[0m\n")
    try:
        name = input("\033[1;36m   tumhara naam?\033[0m ").strip()
        age = input("\033[1;36m   umar kitni hai?\033[0m ").strip()
        gender = input("\033[1;36m   gender? (m / f / other)\033[0m ").strip()
    except (EOFError, KeyboardInterrupt):
        return None
    return {"name": name, "age": age, "gender": gender}


def system_message(profile: dict) -> dict:
    """The system turn: base persona + who Maya is talking to + the time note."""
    bits = []
    if profile.get("name"):
        bits.append(f"their name is {profile['name']}")
    if profile.get("age"):
        bits.append(f"they are {profile['age']} years old")
    if profile.get("gender"):
        bits.append(f"their gender is {profile['gender']}")
    who = ""
    if bits:
        who = (
            "\nWho you're talking to: "
            + ", ".join(bits)
            + ". Use their name naturally and tailor your warmth and tone to them."
        )
    note = (
        "\nEvery user message is prefixed with the current date and time in "
        "square brackets, e.g. [Thursday, 04 June 2026, 10:10 PM]. That is "
        "context only, not something they typed — let it colour your replies "
        "(greetings, late-night or weekend vibes) but never repeat it or mention "
        "the date/time unless it's actually relevant."
    )
    return {"role": "system", "content": MAYA_SYSTEM_PROMPT + who + note}


def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(description="Chat with Maya, your Hinglish companion.")
    p.add_argument("--model", default=DEFAULT_MODEL, help="local path or MLX repo id")
    p.add_argument("--max-tokens", type=int, default=512, help="max reply length")
    p.add_argument(
        "--temperature", type=float, default=0.8, help="sampling temperature"
    )
    p.add_argument(
        "--context",
        type=int,
        default=4096,
        help="KV-cache size (context window). Lower = less RAM. Default 4096.",
    )
    return p


def main() -> int:
    args = build_parser().parse_args()

    print(f"\n💬  Loading {args.model} …\n")
    model, processor = load(args.model)
    config = load_config(args.model)

    # Gemma 4 emits its answer first, then an OPTIONAL "<|channel>thought …"
    # block. In non-thinking mode we don't want that reasoning shown, so we stop
    # generation the moment a channel begins (token 100 = "<|channel>"). The turn
    # enders (1, 106, 50) are already in the stop set from generation_config.
    tokenizer = processor.tokenizer if hasattr(processor, "tokenizer") else processor
    stop = getattr(tokenizer, "stopping_criteria", None)
    if stop is not None:
        stop.add_eos_token_ids([100])  # "<|channel>" — start of any channel

    profile = onboard()
    if profile is None:
        print("\n\nMaya: koi baat nahi, phir milte hai! 👋")
        return 0

    history = [system_message(profile)]

    # Persistent KV cache, reused across turns. Without this, every follow-up
    # re-prefills the entire conversation from scratch (cost grows each turn).
    # stream_generate detects the common prefix vs. the previous turn and only
    # prefills the new tokens. Reset alongside `history` on /reset.
    cache = PromptCacheState()

    hi = profile["name"] or "yaar"
    print(f"\n✨  Maya is here, {hi}. Type and hit enter.  (/reset, /exit)\n")
    while True:
        try:
            user = input("\033[1;36myou ›\033[0m ").strip()
        except (EOFError, KeyboardInterrupt):
            print("\n\nMaya: chal phir milte hai! 👋")
            return 0

        if not user:
            continue
        if user in ("/exit", "/quit"):
            print("\nMaya: bye yaar, take care! 👋")
            return 0
        if user == "/reset":
            history = [system_message(profile)]  # keep profile, clear the chat
            cache = PromptCacheState()  # drop the stale KV cache too
            print("\033[2m(memory cleared)\033[0m\n")
            continue

        history.append({"role": "user", "content": stamp_user(user)})

        prompt = apply_chat_template(processor, config, history, num_images=0)

        print("\033[1;35mmaya ›\033[0m ", end="", flush=True)
        reply = []
        for chunk in stream_generate(
            model,
            processor,
            prompt,
            max_tokens=args.max_tokens,
            temperature=args.temperature,
            max_kv_size=args.context,
            prompt_cache_state=cache,
            skip_special_tokens=True,
        ):
            reply.append(chunk.text)
            print(chunk.text, end="", flush=True)
        print("\n")

        history.append({"role": "assistant", "content": "".join(reply).strip()})


if __name__ == "__main__":
    sys.exit(main())
