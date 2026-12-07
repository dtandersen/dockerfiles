#!/usr/bin/python3
"""Download any missing files of a Hugging Face model snapshot.

xe-serve expects a native XeBit checkpoint *directory* (safetensors +
config.json) and has no downloader of its own. This script fetches the
repo file listing from Hugging Face using only python3's stdlib (no
extra dependency) and downloads whichever files are missing from the
checkpoint directory (absent, or present with a size that doesn't match
the listing) -- files already in place are left alone, so re-running
is a no-op apart from the listing request. Files are not deleted:
extra files in the destination (e.g. a locally built N-gram table)
are kept.

Configuration (environment, overridable on the command line):
  XE_SERVE_MODEL_REPO   Hugging Face repo (default: SergiioB/Qwen4-35B-A3B-XeBit4)
  XE_SERVE_MODEL_DIR    checkpoint directory (default: /data/model)
  XE_SERVE_HF_TOKEN /
  HF_TOKEN              optional Bearer token for gated/rate-limited
                        downloads; when empty, no auth header is sent.

Each file is downloaded to a .part temp file inside a staging
directory inside the destination (same filesystem), os.replace()d
into the staging tree, and moved into the destination only once that
file is complete -- so the destination never holds a partial file.
config.json is moved last, so an interrupted run never
leaves a config.json next to missing shards. A staged file that
already matches the expected size is moved in without re-downloading,
so an interrupted run resumes instead of restarting.

If the listing or a download fails (e.g. Hugging Face is
unreachable), the script warns and exits 0 when a config.json is
already in the destination, so the caller can serve from what's on
disk; it only fails when there's no usable model at all.
"""

import argparse
import json
import os
import shutil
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

    repo, dest = args.repo, args.dest.rstrip("/") or "/"
    os.makedirs(dest, exist_ok=True)

    if not repo:
        print(f"No model at {dest}/config.json and repo is empty", file=sys.stderr)
        print(f"Mount a pre-downloaded XeBit checkpoint directory at {dest}", file=sys.stderr)
        return 1

    # Inside dest, not a sibling: dest may itself be a mountpoint
    # (e.g. /data), where a sibling would land on a different
    # filesystem and os.replace() would fail with EXDEV.
    staging = os.path.join(dest, ".tmp-download")

    print(f"Checking {repo} against {dest} for missing files...")
    headers = {"User-Agent": "xe-serve-download-model/1.0"}
    token = os.environ.get("XE_SERVE_HF_TOKEN") or os.environ.get("HF_TOKEN") or ""
    if token:
        headers["Authorization"] = f"Bearer {token}"

    def get(url):
        req = urllib.request.Request(url, headers=headers)
        return urllib.request.urlopen(req)

    try:
        with get(f"https://huggingface.co/api/models/{repo}/tree/main?recursive=true") as r:
            entries = json.loads(r.read())
        files = [e for e in entries if e.get("type") == "file"]
        if not files:
            raise RuntimeError(f"no files listed for {repo}")

        # config.json last: an interrupted run must never leave a config.json
        # sitting next to missing shards.
        files.sort(key=lambda e: e["path"] == "config.json")

        downloaded = 0
        for e in files:
            path = e["path"]
            size = e.get("size") or (e.get("lfs") or {}).get("size") or 0
            out = os.path.join(dest, path)
            if os.path.exists(out) and (not size or os.path.getsize(out) == size):
                print(f"  {path} present, skipping", flush=True)
                continue
            staged = os.path.join(staging, path)
            if not (size and os.path.exists(staged) and os.path.getsize(staged) == size):
                os.makedirs(os.path.dirname(staged), exist_ok=True)
                tmp = staged + ".part"
                print(f"  {path} ({size / 1e9:.2f} GB, downloading)", flush=True)
                try:
                    with get(f"https://huggingface.co/{repo}/resolve/main/{path}") as r, open(tmp, "wb") as f:
                        while chunk := r.read(1 << 20):
                            f.write(chunk)
                except BaseException:
                    if os.path.exists(tmp):
                        os.remove(tmp)
                    raise
                os.replace(tmp, staged)
            else:
                print(f"  {path} ({size / 1e9:.2f} GB, already staged)", flush=True)
            os.makedirs(os.path.dirname(out), exist_ok=True)
            os.replace(staged, out)
            downloaded += 1
    except Exception as exc:
        # Hugging Face unreachable or a download failed: serve from what's
        # already on disk when there is a model to serve; fail only when
        # there isn't (the entrypoint's config.json gate would fail anyway).
        if os.path.exists(os.path.join(dest, "config.json")):
            print(f"WARNING: could not sync missing files from {repo} ({exc}); "
                  f"continuing with the model already in {dest}", file=sys.stderr)
            return 0
        print(f"could not download model from {repo} ({exc}) and no usable "
              f"model in {dest}", file=sys.stderr)
        return 1

    if not os.path.exists(os.path.join(dest, "config.json")):
        print(f"config.json missing in {dest} after download", file=sys.stderr)
        return 1

    if os.path.isdir(staging):
        shutil.rmtree(staging)
    print(f"{repo}: {downloaded} file(s) downloaded, "
          f"{len(files) - downloaded} already present at {dest}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
