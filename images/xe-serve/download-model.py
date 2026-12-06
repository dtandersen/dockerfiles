#!/usr/bin/python3
"""Download a Hugging Face model snapshot for xe-serve.

xe-serve expects a native XeBit checkpoint *directory* (safetensors +
config.json) and has no downloader of its own. This script fetches the
whole repo snapshot from Hugging Face using only python3's stdlib (no
extra dependency) and is what /entrypoint.sh runs on first start, when
${XE_SERVE_MODEL_DIR}/config.json is missing.

Configuration (environment, overridable on the command line):
  XE_SERVE_MODEL_REPO   Hugging Face repo (default: SergiioB/Qwen4-35B-A3B-XeBit4)
  XE_SERVE_MODEL_DIR    checkpoint directory (default: /data/model)
  XE_SERVE_HF_TOKEN /
  HF_TOKEN              optional Bearer token for gated/rate-limited
                        downloads; when empty, no auth header is sent.

Each file is written to a .part sibling and os.replace()d into place,
so an interrupted download never leaves a truncated file in place.
Re-running is a no-op when config.json already exists.
"""

import argparse
import json
import os
import sys
import urllib.request

DEFAULT_REPO = "SergiioB/Qwen4-35B-A3B-XeBit4"
DEFAULT_DIR = "/data/model"


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--repo",
        default=os.environ.get("XE_SERVE_MODEL_REPO", DEFAULT_REPO),
        help="Hugging Face repo (env XE_SERVE_MODEL_REPO)",
    )
    parser.add_argument(
        "--dest",
        default=os.environ.get("XE_SERVE_MODEL_DIR") or DEFAULT_DIR,
        help="checkpoint directory (env XE_SERVE_MODEL_DIR)",
    )
    args = parser.parse_args(argv)

    repo, dest = args.repo, args.dest
    os.makedirs(dest, exist_ok=True)

    if os.path.exists(os.path.join(dest, "config.json")):
        print(f"model already present at {dest} (config.json exists), skipping download")
        return 0

    if not repo:
        print(f"No model at {dest}/config.json and repo is empty", file=sys.stderr)
        print(f"Mount a pre-downloaded XeBit checkpoint directory at {dest}", file=sys.stderr)
        return 1

    print(f"Downloading {repo} into {dest}...")
    headers = {"User-Agent": "xe-serve-download-model/1.0"}
    token = os.environ.get("XE_SERVE_HF_TOKEN") or os.environ.get("HF_TOKEN") or ""
    if token:
        headers["Authorization"] = f"Bearer {token}"

    def get(url):
        req = urllib.request.Request(url, headers=headers)
        return urllib.request.urlopen(req)

    with get(f"https://huggingface.co/api/models/{repo}/tree/main?recursive=true") as r:
        entries = json.loads(r.read())
    files = [e for e in entries if e.get("type") == "file"]
    if not files:
        print(f"no files listed for {repo}", file=sys.stderr)
        return 1

    for e in files:
        path = e["path"]
        out = os.path.join(dest, path)
        os.makedirs(os.path.dirname(out), exist_ok=True)
        tmp = out + ".part"
        size = e.get("size") or (e.get("lfs") or {}).get("size") or 0
        print(f"  {path} ({size / 1e9:.2f} GB)", flush=True)
        with get(f"https://huggingface.co/{repo}/resolve/main/{path}") as r, open(tmp, "wb") as f:
            while chunk := r.read(1 << 20):
                f.write(chunk)
        os.replace(tmp, out)

    if not os.path.exists(os.path.join(dest, "config.json")):
        print(f"config.json missing in {dest} after download", file=sys.stderr)
        return 1
    print(f"downloaded {len(files)} files for {repo}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
