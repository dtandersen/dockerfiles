#!/bin/sh
# xe-serve entrypoint: fetch the model on first start, then serve.
#
# xe-serve expects a native XeBit checkpoint *directory* (safetensors +
# config.json) and has no downloader of its own. When XE_SERVE_MODEL_DIR
# has no config.json yet and XE_SERVE_MODEL_REPO is set, download the
# whole repo snapshot from Hugging Face with python3's stdlib (no extra
# dependency). XE_SERVE_HF_TOKEN/HF_TOKEN, when set, is sent as a
# Bearer token (faster/gated HF downloads); when empty, no auth header
# is sent. The server itself has no authentication — front it with
# your gateway if it is reachable beyond localhost.
set -eu

MODEL_DIR="${XE_SERVE_MODEL_DIR:-/data/model}"
MODEL_REPO="${XE_SERVE_MODEL_REPO:-SergiioB/Qwen4-35B-A3B-XeBit4}"
HOST="${XE_SERVE_HOST:-0.0.0.0}"
PORT="${XE_SERVE_PORT:-8000}"
KERNELS_DIR="${XE_SERVE_KERNELS_DIR:-/opt/xe-serve/kernels}"

mkdir -p "${MODEL_DIR}"

if [ ! -f "${MODEL_DIR}/config.json" ]; then
  if [ -z "${MODEL_REPO}" ]; then
    echo "No model at ${MODEL_DIR}/config.json and XE_SERVE_MODEL_REPO is empty" >&2
    echo "Mount a pre-downloaded XeBit checkpoint directory at ${MODEL_DIR}" >&2
    exit 1
  fi
  echo "Downloading ${MODEL_REPO} into ${MODEL_DIR} (first start only)..."
  HF_TOKEN="${XE_SERVE_HF_TOKEN:-${HF_TOKEN:-}}"
  XE_SERVE_MODEL_REPO="${MODEL_REPO}" XE_SERVE_MODEL_DIR="${MODEL_DIR}" XE_SERVE_HF_TOKEN="${HF_TOKEN}" HF_TOKEN="${HF_TOKEN}" /usr/bin/python3 - <<'EOF'
import json
import os
import sys
import urllib.request

repo = os.environ["XE_SERVE_MODEL_REPO"]
dest = os.environ["XE_SERVE_MODEL_DIR"]
ua = {"User-Agent": "xe-serve-entrypoint/1.0"}
token = os.environ.get("XE_SERVE_HF_TOKEN") or os.environ.get("HF_TOKEN") or ""
if token:
    ua["Authorization"] = f"Bearer {token}"

def get(url):
    req = urllib.request.Request(url, headers=ua)
    return urllib.request.urlopen(req)

with get(f"https://huggingface.co/api/models/{repo}/tree/main?recursive=true") as r:
    entries = json.loads(r.read())
files = [e for e in entries if e.get("type") == "file"]
if not files:
    sys.exit(f"no files listed for {repo}")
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
print(f"downloaded {len(files)} files for {repo}")
EOF
fi

test -f "${MODEL_DIR}/config.json" || { echo "config.json missing in ${MODEL_DIR} after download" >&2; exit 1; }

num() {
  # $1 = name, $2 = value, $3 = min, $4 = max (empty = unbounded)
  if ! [ "$2" -eq "$2" ] 2>/dev/null; then
    echo "$1 must be a number, got '$2'" >&2; exit 1
  fi
  if [ "$2" -lt "$3" ]; then
    echo "$1 must be >= $3, got $2" >&2; exit 1
  fi
  if [ -n "$4" ] && [ "$2" -gt "$4" ]; then
    echo "$1 must be <= $4, got $2" >&2; exit 1
  fi
}

MAX_SEQ="${XE_SERVE_MAX_SEQ:-32768}"
KV_DTYPE="${XE_SERVE_KV_DTYPE:-bf16}"
TP="${XE_SERVE_TP:-1}"
MAX_CONCURRENT="${XE_SERVE_MAX_CONCURRENT:-1}"
MTP_K="${XE_SERVE_MTP_K:-0}"
SUFFIX_DRAFT="${XE_SERVE_SUFFIX_DRAFT:-0}"
DSPARK="${XE_SERVE_DSPARK:-0}"
PREFILL_CHUNK="${XE_SERVE_PREFILL_CHUNK:-0}"
DEVICE="${XE_SERVE_DEVICE:-0}"
LOOP_DEPTH="${XE_SERVE_LOOP_DEPTH:-}"
MAX_BODY_MB="${XE_SERVE_MAX_BODY_MB:-0}"
SSE_KEEP_ALIVE_INTERVAL="${XE_SERVE_SSE_KEEP_ALIVE_INTERVAL:-}"
PREFIX_CACHE_MB="${XE_SERVE_PREFIX_CACHE_MB:-}"
NO_PREFIX_CACHE="${XE_SERVE_NO_PREFIX_CACHE:-0}"
BF16_HC="${XE_SERVE_BF16_HC:-0}"
BF16_HEAD="${XE_SERVE_BF16_HEAD:-0}"

num XE_SERVE_PORT "${PORT}" 1 65535
num XE_SERVE_MAX_SEQ "${MAX_SEQ}" 1 ""
num XE_SERVE_TP "${TP}" 1 ""
num XE_SERVE_MAX_CONCURRENT "${MAX_CONCURRENT}" 1 8
num XE_SERVE_MTP_K "${MTP_K}" 0 7
num XE_SERVE_SUFFIX_DRAFT "${SUFFIX_DRAFT}" 0 7
num XE_SERVE_DSPARK "${DSPARK}" 0 7
num XE_SERVE_PREFILL_CHUNK "${PREFILL_CHUNK}" 0 2048
num XE_SERVE_DEVICE "${DEVICE}" 0 ""
num XE_SERVE_MAX_BODY_MB "${MAX_BODY_MB}" 0 ""
num XE_SERVE_NO_PREFIX_CACHE "${NO_PREFIX_CACHE}" 0 1
num XE_SERVE_BF16_HC "${BF16_HC}" 0 1
num XE_SERVE_BF16_HEAD "${BF16_HEAD}" 0 1

if [ -n "${XE_SERVE_DFLASH_K:-}" ]; then num XE_SERVE_DFLASH_K "${XE_SERVE_DFLASH_K}" 1 7; fi
if [ -n "${XE_SERVE_DRAFT_K:-}" ]; then num XE_SERVE_DRAFT_K "${XE_SERVE_DRAFT_K}" 1 7; fi
if [ -n "${LOOP_DEPTH}" ] && [ "${LOOP_DEPTH}" != "0" ]; then num XE_SERVE_LOOP_DEPTH "${LOOP_DEPTH}" 1 3; fi
if [ -n "${SSE_KEEP_ALIVE_INTERVAL}" ]; then num XE_SERVE_SSE_KEEP_ALIVE_INTERVAL "${SSE_KEEP_ALIVE_INTERVAL}" 0 ""; fi
if [ -n "${PREFIX_CACHE_MB}" ]; then num XE_SERVE_PREFIX_CACHE_MB "${PREFIX_CACHE_MB}" 0 262144; fi
if [ -z "${XE_SERVE_LOOP:-}" ] && [ -n "${LOOP_DEPTH}" ] && [ "${LOOP_DEPTH}" != "0" ]; then
  echo "XE_SERVE_LOOP_DEPTH requires XE_SERVE_LOOP" >&2; exit 1
fi
if [ "${NO_PREFIX_CACHE}" = "1" ] && [ -n "${PREFIX_CACHE_MB}" ]; then
  echo "XE_SERVE_NO_PREFIX_CACHE and XE_SERVE_PREFIX_CACHE_MB are mutually exclusive" >&2; exit 1
fi

case "${KV_DTYPE}" in
  bf16|bf16-shared|int8-shared) ;;
  *) echo "XE_SERVE_KV_DTYPE must be bf16|bf16-shared|int8-shared, got '${KV_DTYPE}'" >&2; exit 1 ;;
esac

# Append "$@" to ARGS. Word-splitting at exec (SC2086 below) is
# intentional, matching the values' existing handling.
add_arg() {
  ARGS="${ARGS} $*"
}

ARGS="serve --model ${MODEL_DIR} --host ${HOST} --port ${PORT} --kernels ${KERNELS_DIR} --max-seq ${MAX_SEQ} --kv-dtype ${KV_DTYPE} --tp ${TP} --max-concurrent ${MAX_CONCURRENT} --device ${DEVICE}"
[ "${MTP_K}" != "0" ] && add_arg --mtp-k "${MTP_K}"
[ "${SUFFIX_DRAFT}" != "0" ] && add_arg --suffix-draft "${SUFFIX_DRAFT}"
[ "${DSPARK}" != "0" ] && add_arg --dspark "${DSPARK}"
[ "${PREFILL_CHUNK}" != "0" ] && add_arg --prefill-chunk "${PREFILL_CHUNK}"
[ -n "${XE_SERVE_DEVICES:-}" ] && add_arg --devices "${XE_SERVE_DEVICES}"
[ -n "${XE_SERVE_NGRAM_TABLE:-}" ] && add_arg --ngram-table "${XE_SERVE_NGRAM_TABLE}"
[ -n "${XE_SERVE_DFLASH:-}" ] && add_arg --dflash "${XE_SERVE_DFLASH}"
[ -n "${XE_SERVE_DFLASH_K:-}" ] && add_arg --dflash-k "${XE_SERVE_DFLASH_K}"
[ -n "${XE_SERVE_DFLASH2:-}" ] && add_arg --dflash2 "${XE_SERVE_DFLASH2}"
[ -n "${XE_SERVE_DFLASH2_LMHEAD:-}" ] && add_arg --dflash2-lmhead "${XE_SERVE_DFLASH2_LMHEAD}"
[ -n "${XE_SERVE_DRAFT_K:-}" ] && add_arg --draft-k "${XE_SERVE_DRAFT_K}"
[ -n "${XE_SERVE_SERVED_MODEL_NAME:-}" ] && add_arg --served-model-name "${XE_SERVE_SERVED_MODEL_NAME}"
[ -n "${XE_SERVE_CORS_ORIGIN:-}" ] && add_arg --cors-origin "${XE_SERVE_CORS_ORIGIN}"
[ -n "${XE_SERVE_API_KEY:-}" ] && add_arg --api-key "${XE_SERVE_API_KEY}"
if [ -n "${XE_SERVE_LOOP:-}" ]; then
  if [ "${XE_SERVE_LOOP}" = "1" ]; then
    add_arg --loop
  else
    add_arg --loop "${XE_SERVE_LOOP}"
  fi
  if [ -n "${LOOP_DEPTH}" ] && [ "${LOOP_DEPTH}" != "0" ]; then
    add_arg --loop-depth "${LOOP_DEPTH}"
  fi
fi
if [ -n "${XE_SERVE_VISION:-}" ]; then
  case "${XE_SERVE_VISION}" in
    0) add_arg --no-vision ;;
    1) add_arg --vision ;;
    *) add_arg --vision "${XE_SERVE_VISION}" ;;
  esac
fi
[ "${MAX_BODY_MB}" != "0" ] && add_arg --max-body-mb "${MAX_BODY_MB}"
[ -n "${SSE_KEEP_ALIVE_INTERVAL}" ] && add_arg --sse-keep-alive-interval "${SSE_KEEP_ALIVE_INTERVAL}"
[ "${NO_PREFIX_CACHE}" = "1" ] && add_arg --no-prefix-cache
[ -n "${PREFIX_CACHE_MB}" ] && add_arg --prefix-cache-mb "${PREFIX_CACHE_MB}"
[ "${BF16_HC}" = "1" ] && add_arg --bf16-hc
[ "${BF16_HEAD}" = "1" ] && add_arg --bf16-head
[ "${XE_SERVE_NO_THINK:-0}" = "1" ] && add_arg --no-think
[ "${XE_SERVE_FORCE_SPIRV:-0}" = "1" ] && add_arg --force-spirv

echo "xe-serve ${ARGS}"
# shellcheck disable=SC2086
exec /opt/xe-serve/xe-serve ${ARGS}
