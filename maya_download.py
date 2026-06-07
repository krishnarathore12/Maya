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
import threading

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
    except Exception:  # network/metadata failure is non-fatal for progress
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
