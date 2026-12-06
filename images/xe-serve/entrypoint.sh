#!/bin/sh
# xe-serve entrypoint: fetch the model on first start, then serve.
#
# xe-serve expects a native XeBit checkpoint *directory* (safetensors +
# config.json) and has no downloader of its own. /opt/xe-serve/download-
# model.py fetches any XE_SERVE_MODEL_REPO files missing from
# XE_SERVE_MODEL_DIR (present files are skipped, so a populated volume
# only costs one listing request). If Hugging Face is unreachable the
# downloader warns and the server starts from whatever is already in
# the checkpoint directory — it fails only when no config.json is
# present at all (gate below). The server itself has no
# authentication — front it with your gateway if it is reachable
# beyond localhost.
set -eu

MODEL_DIR="${XE_SERVE_MODEL_DIR:-/data/model}"
MODEL_REPO="${XE_SERVE_MODEL_REPO-SergiioB/Qwen4-35B-A3B-XeBit4}"
HOST="${XE_SERVE_HOST:-0.0.0.0}"
PORT="${XE_SERVE_PORT:-8000}"
KERNELS_DIR="${XE_SERVE_KERNELS_DIR:-/opt/xe-serve/kernels}"

mkdir -p "${MODEL_DIR}"

# Empty MODEL_REPO disables downloading (pre-populated volume).
if [ -n "${MODEL_REPO}" ]; then
  XE_SERVE_MODEL_REPO="${MODEL_REPO}" XE_SERVE_MODEL_DIR="${MODEL_DIR}" /opt/xe-serve/download-model.py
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
KV_QUANT="${XE_SERVE_KV_QUANT:-}"
VRAM_CAP="${XE_SERVE_VRAM_CAP:-}"
MOE_CACHE_SLOTS="${XE_SERVE_MOE_CACHE_SLOTS:-}"
MOE_CACHE_POLICY="${XE_SERVE_MOE_CACHE_POLICY:-}"
MOE_HOST_GB="${XE_SERVE_MOE_HOST_GB:-}"
TP="${XE_SERVE_TP:-1}"
MAX_CONCURRENT="${XE_SERVE_MAX_CONCURRENT:-1}"
MTP_K="${XE_SERVE_MTP_K:-0}"
SUFFIX_DRAFT="${XE_SERVE_SUFFIX_DRAFT:-0}"
DSPARK="${XE_SERVE_DSPARK:-0}"
PREFILL_CHUNK="${XE_SERVE_PREFILL_CHUNK:-0}"
DEVICE="${XE_SERVE_DEVICE:-0}"
# v0.7.0 pipeline parallelism: N stages on N GPUs, or "auto" for the
# zero-config topology planner. Empty = off (single engine, pp 1).
PP="${XE_SERVE_PP:-}"
# First layer of stages 1..N-1; requires numeric PP >= 2.
PP_SPLIT="${XE_SERVE_PP_SPLIT:-}"
# Decode steps between two prefill chunks while slots are answering
# (1..64, default 1 = strict alternation). Empty = server default.
DECODE_STEPS_PER_PREFILL="${XE_SERVE_DECODE_STEPS_PER_PREFILL:-}"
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
case "${PP}" in
  ""|auto) ;;
  *) num XE_SERVE_PP "${PP}" 1 8 ;;
esac
if [ -n "${PP_SPLIT}" ]; then
  case "${PP}" in
    ""|auto|1) echo "XE_SERVE_PP_SPLIT requires XE_SERVE_PP N with N >= 2" >&2; exit 1 ;;
  esac
fi
if [ -n "${DECODE_STEPS_PER_PREFILL}" ]; then num XE_SERVE_DECODE_STEPS_PER_PREFILL "${DECODE_STEPS_PER_PREFILL}" 1 64; fi
if [ "${DECODE_STEPS_PER_PREFILL:-1}" != "1" ] && [ "${MAX_CONCURRENT}" -lt 2 ]; then
  echo "XE_SERVE_DECODE_STEPS_PER_PREFILL > 1 needs XE_SERVE_MAX_CONCURRENT >= 2" >&2; exit 1
fi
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

case "${KV_QUANT}" in
  ""|bf16|int8) ;;
  *) echo "XE_SERVE_KV_QUANT must be bf16|int8, got '${KV_QUANT}'" >&2; exit 1 ;;
esac
case "${MOE_CACHE_POLICY}" in
  ""|global|per-layer|rrip) ;;
  *) echo "XE_SERVE_MOE_CACHE_POLICY must be global|per-layer|rrip, got '${MOE_CACHE_POLICY}'" >&2; exit 1 ;;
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
[ -n "${DECODE_STEPS_PER_PREFILL}" ] && add_arg --decode-steps-per-prefill "${DECODE_STEPS_PER_PREFILL}"
[ -n "${XE_SERVE_DEVICES:-}" ] && add_arg --devices "${XE_SERVE_DEVICES}"
[ -n "${PP}" ] && add_arg --pp "${PP}"
[ -n "${PP_SPLIT}" ] && add_arg --pp-split "${PP_SPLIT}"
[ -n "${XE_SERVE_NGRAM_TABLE:-}" ] && add_arg --ngram-table "${XE_SERVE_NGRAM_TABLE}"
[ -n "${XE_SERVE_DFLASH:-}" ] && add_arg --dflash "${XE_SERVE_DFLASH}"
[ -n "${XE_SERVE_DFLASH_K:-}" ] && add_arg --dflash-k "${XE_SERVE_DFLASH_K}"
[ -n "${XE_SERVE_DFLASH2:-}" ] && add_arg --dflash2 "${XE_SERVE_DFLASH2}"
[ -n "${XE_SERVE_DFLASH2_LMHEAD:-}" ] && add_arg --dflash2-lmhead "${XE_SERVE_DFLASH2_LMHEAD}"
[ -n "${XE_SERVE_DRAFT_K:-}" ] && add_arg --draft-k "${XE_SERVE_DRAFT_K}"
[ -n "${XE_SERVE_DFLASH_VOCAB_MAP:-}" ] && add_arg --dflash-vocab-map "${XE_SERVE_DFLASH_VOCAB_MAP}"
[ -n "${KV_QUANT}" ] && add_arg --kv-quant "${KV_QUANT}"
[ -n "${VRAM_CAP}" ] && add_arg --vram-cap "${VRAM_CAP}"
[ -n "${MOE_CACHE_SLOTS}" ] && add_arg --moe-cache-slots "${MOE_CACHE_SLOTS}"
[ -n "${MOE_CACHE_POLICY}" ] && add_arg --moe-cache-policy "${MOE_CACHE_POLICY}"
[ -n "${MOE_HOST_GB}" ] && add_arg --moe-host-gb "${MOE_HOST_GB}"
[ -n "${XE_SERVE_SERVED_MODEL_NAME:-}" ] && add_arg --served-model-name "${XE_SERVE_SERVED_MODEL_NAME}"
[ -n "${XE_SERVE_CORS_ORIGIN:-}" ] && add_arg --cors-origin "${XE_SERVE_CORS_ORIGIN}"
[ -n "${XE_SERVE_LOOP:-}" ] && add_arg --loop "${XE_SERVE_LOOP}"
[ -n "${LOOP_DEPTH}" ] && [ "${LOOP_DEPTH}" != "0" ] && add_arg --loop-depth "${LOOP_DEPTH}"
[ "${XE_SERVE_VISION:-}" = "0" ] && add_arg --no-vision
[ "${XE_SERVE_VISION:-}" = "1" ] && add_arg --vision
[ "${MAX_BODY_MB}" != "0" ] && add_arg --max-body-mb "${MAX_BODY_MB}"
[ -n "${SSE_KEEP_ALIVE_INTERVAL}" ] && add_arg --sse-keep-alive-interval "${SSE_KEEP_ALIVE_INTERVAL}"
[ "${NO_PREFIX_CACHE}" = "1" ] && add_arg --no-prefix-cache
[ -n "${PREFIX_CACHE_MB}" ] && add_arg --prefix-cache-mb "${PREFIX_CACHE_MB}"
[ "${BF16_HC}" = "1" ] && add_arg --bf16-hc
[ "${BF16_HEAD}" = "1" ] && add_arg --bf16-head
[ "${XE_SERVE_NO_THINK:-0}" = "1" ] && add_arg --no-think
[ "${XE_SERVE_FORCE_SPIRV:-0}" = "1" ] && add_arg --force-spirv

# Log the flags for debugging. The API key is not among them: the
# binary reads it from the environment, never from --api-key.
echo "xe-serve ${ARGS}"

# The XE_SERVE_* env vars above are translated to flags and are the
# single source of truth; don't leak them to the binary. One per line
# so a new knob is one new line. XE_API_KEY is not one of them: the
# binary reads it from the environment and fails closed when it is
# set but empty.
unset \
  XE_SERVE_MODEL_DIR \
  XE_SERVE_HOST \
  XE_SERVE_PORT \
  XE_SERVE_KERNELS_DIR \
  XE_SERVE_MAX_SEQ \
  XE_SERVE_KV_DTYPE \
  XE_SERVE_KV_QUANT \
  XE_SERVE_VRAM_CAP \
  XE_SERVE_MOE_CACHE_SLOTS \
  XE_SERVE_MOE_CACHE_POLICY \
  XE_SERVE_MOE_HOST_GB \
  XE_SERVE_TP \
  XE_SERVE_MAX_CONCURRENT \
  XE_SERVE_DEVICE \
  XE_SERVE_PP \
  XE_SERVE_PP_SPLIT \
  XE_SERVE_DECODE_STEPS_PER_PREFILL \
  XE_SERVE_MTP_K \
  XE_SERVE_SUFFIX_DRAFT \
  XE_SERVE_DSPARK \
  XE_SERVE_PREFILL_CHUNK \
  XE_SERVE_DEVICES \
  XE_SERVE_NGRAM_TABLE \
  XE_SERVE_DFLASH \
  XE_SERVE_DFLASH_K \
  XE_SERVE_DFLASH2 \
  XE_SERVE_DFLASH2_LMHEAD \
  XE_SERVE_DRAFT_K \
  XE_SERVE_DFLASH_VOCAB_MAP \
  XE_SERVE_SERVED_MODEL_NAME \
  XE_SERVE_CORS_ORIGIN \
  XE_SERVE_LOOP \
  XE_SERVE_LOOP_DEPTH \
  XE_SERVE_VISION \
  XE_SERVE_MAX_BODY_MB \
  XE_SERVE_SSE_KEEP_ALIVE_INTERVAL \
  XE_SERVE_NO_PREFIX_CACHE \
  XE_SERVE_PREFIX_CACHE_MB \
  XE_SERVE_BF16_HC \
  XE_SERVE_BF16_HEAD \
  XE_SERVE_NO_THINK \
  XE_SERVE_FORCE_SPIRV

# shellcheck disable=SC2086
exec /opt/xe-serve/xe-serve ${ARGS}
