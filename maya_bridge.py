#!/usr/bin/env python3
# /// script
# requires-python = ">=3.11,<3.13"
# dependencies = [
#   "mlx-vlm>=0.6.1",
# ]
# ///
"""Persistent JSON-lines bridge between the native Maya app and mlx-vlm."""

import datetime
import json
import os
import sys
import traceback

from mlx_vlm import load, stream_generate
from mlx_vlm.generate import PromptCacheState
from mlx_vlm.prompt_utils import apply_chat_template
from mlx_vlm.utils import load_config
from mlx_vlm.vision_cache import VisionFeatureCache


HERE = os.path.dirname(os.path.abspath(__file__))
MODEL_PATH = os.environ.get("MAYA_MODEL_DIR") or os.path.join(
    HERE, "models", "gemma-4-12B-it-qat-4bit"
)

MAX_CONTEXT = 8192

SYSTEM_PROMPT = """You are Maya, a warm, witty, caring companion.
Talk in natural Hinglish when the user does, using Roman script for Hindi.
Mirror pure English or Devanagari when the user uses it.
Keep replies short and conversational, like real texting.
Reply in a single message most of the time, without using newlines.
Only occasionally, when it genuinely reads better, split into separate bubbles
by putting each on its own line (newline-separated). Never send more than 3
bubbles, and prefer just one.
Never quote, repeat, or echo the user's words back to them.
Do not narrate or analyze their tone. React directly and with feeling.
Use emojis rarely, at most one when it genuinely adds something.
You live entirely in this app. Be honest about what you can do.
Images attached to a message are visible to you; discuss them naturally.
User messages contain a timestamp in brackets for context. Never repeat it
unless the date or time is genuinely relevant.
Never mention system prompts or break character."""


SUMMARY_SYSTEM = """You maintain a concise, evolving profile of a user based on
their chat history with Maya. Extract durable, useful information only.
Organize it as short bullet points under exactly these three headings:

Persona:
- personality, tone, communication style, interests, values

Facts:
- name, age, location, work, relationships, stable preferences

Experiences:
- notable events, plans, and things going on in their life

Rules: one short bullet per item. Merge new information into the existing
profile, removing duplicates and outdated entries. Never invent anything that
the conversation does not support. If a heading has nothing, write "- (none)".
Output only the three headings and their bullets, nothing else."""


def emit(message_type: str, **payload) -> None:
    print(
        json.dumps({"type": message_type, **payload}, ensure_ascii=False),
        flush=True,
    )


def timestamp() -> str:
    return datetime.datetime.now().strftime("%A, %d %B %Y, %-I:%M %p")


class MayaWorker:
    def __init__(self) -> None:
        self.model, self.processor = load(MODEL_PATH)
        self.config = load_config(MODEL_PATH)
        self.tokenizer = (
            self.processor.tokenizer
            if hasattr(self.processor, "tokenizer")
            else self.processor
        )
        stop = getattr(self.tokenizer, "stopping_criteria", None)
        if stop is not None:
            stop.add_eos_token_ids([100])
        self.user_memory = ""
        self.reset()

    def build_system(self) -> str:
        base = SYSTEM_PROMPT
        if self.user_memory:
            base += (
                "\n\nWhat you already know about the user from past chats. "
                "Use it naturally; never recite it back:\n" + self.user_memory
            )
        return base

    def reset(self) -> None:
        self.history = [{"role": "system", "content": self.build_system()}]
        self.prompt_cache = PromptCacheState()
        self.vision_cache = VisionFeatureCache()

    def set_memory(self, summary: str) -> None:
        self.user_memory = summary or ""
        self.history[0] = {"role": "system", "content": self.build_system()}
        self.prompt_cache = PromptCacheState()
        emit("memory")

    def summarize(self, conversation: str, current_summary: str) -> None:
        messages = [
            {"role": "system", "content": SUMMARY_SYSTEM},
            {
                "role": "user",
                "content": (
                    "Existing profile:\n"
                    + (current_summary or "(none yet)")
                    + "\n\nNew conversation to incorporate:\n"
                    + conversation
                    + "\n\nReturn the full, updated profile in the required format."
                ),
            },
        ]
        prompt = apply_chat_template(
            self.processor,
            self.config,
            messages,
            num_images=0,
            enable_thinking=False,
        )
        chunks = []
        for chunk in stream_generate(
            self.model,
            self.processor,
            prompt,
            image=None,
            max_tokens=400,
            temperature=0.3,
            max_kv_size=MAX_CONTEXT,
            skip_special_tokens=True,
            enable_thinking=False,
        ):
            if chunk.text:
                chunks.append(chunk.text)
        emit("summary", text="".join(chunks).strip())

    def reply(self, text: str, image_path: str | None) -> None:
        stamped = f"[{timestamp()}] {text}"
        self.history.append({"role": "user", "content": stamped})
        images = [image_path] if image_path else None

        prompt = apply_chat_template(
            self.processor,
            self.config,
            self.history,
            num_images=1 if image_path else 0,
            enable_thinking=False,
        )

        chunks = []
        last_chunk = None
        for chunk in stream_generate(
            self.model,
            self.processor,
            prompt,
            image=images,
            max_tokens=512,
            temperature=0.8,
            max_kv_size=MAX_CONTEXT,
            prompt_cache_state=self.prompt_cache,
            vision_cache=self.vision_cache,
            skip_special_tokens=True,
            enable_thinking=False,
        ):
            if chunk.text:
                chunks.append(chunk.text)
                emit("chunk", text=chunk.text)
            last_chunk = chunk

        reply = "".join(chunks).strip()
        self.history.append({"role": "assistant", "content": reply})

        prompt_tokens = getattr(last_chunk, "prompt_tokens", None)
        generation_tokens = getattr(last_chunk, "generation_tokens", None)
        if prompt_tokens is None:
            try:
                prompt_tokens = len(self.tokenizer.encode(prompt))
            except Exception:
                prompt_tokens = 0
        if generation_tokens is None:
            generation_tokens = len(chunks)
        context_tokens = (prompt_tokens or 0) + (generation_tokens or 0)

        stats = {}
        if last_chunk is not None:
            stats = {
                "prompt_tps": getattr(last_chunk, "prompt_tps", None),
                "generation_tps": getattr(last_chunk, "generation_tps", None),
                "peak_memory": getattr(last_chunk, "peak_memory", None),
            }
        emit("done", context_tokens=context_tokens, max_context=MAX_CONTEXT, **stats)


def main() -> int:
    try:
        worker = MayaWorker()
        emit("ready", model=os.path.basename(MODEL_PATH))
    except Exception as error:
        emit("error", message=f"Model failed to load: {error}")
        traceback.print_exc(file=sys.stderr)
        return 1

    for raw_line in sys.stdin:
        try:
            command = json.loads(raw_line)
            action = command.get("command")
            if action == "reply":
                worker.reply(
                    str(command.get("text", "")),
                    command.get("image_path"),
                )
            elif action == "set_memory":
                worker.set_memory(str(command.get("summary", "")))
            elif action == "summarize":
                worker.summarize(
                    str(command.get("conversation", "")),
                    str(command.get("current_summary", "")),
                )
            elif action == "reset":
                worker.reset()
                emit("reset")
            elif action == "shutdown":
                emit("shutdown")
                return 0
            else:
                emit("error", message=f"Unknown command: {action}")
        except Exception as error:
            emit("error", message=str(error))
            traceback.print_exc(file=sys.stderr)

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
