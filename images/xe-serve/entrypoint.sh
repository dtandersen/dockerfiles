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

# No range/enum validation here on purpose: the binary is the
# source of truth for what each knob accepts, so pass values through
# verbatim and let it reject anything invalid.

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
