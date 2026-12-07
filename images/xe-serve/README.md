# xe-serve

[xe-serve](https://github.com/SergiioB/xe-serve) is a native Level-Zero
C++20 LLM inference server for Intel Arc Xe2 GPUs (B50/B60/B65/B70):
single binary, zero Python runtime, OpenAI-compatible HTTP/SSE API. It
runs XeBit checkpoints (`XeBit4` / `XeBit3.6m` / `XeBit3`) of
Qwen4-35B-A3B, Qwen3.8-27B, Gemma-4-26B-A4B, and Nanbeige4.3-33B
(plus native NVFP4/MXFP8 Inkling-2-Mini). It is **not** related to
[xestrata](../xestrata/); the two projects are independent. GGUF and
raw BF16 checkpoints are rejected fail-closed — use llama.cpp or vLLM
XPU for those.

Upstream publishes source, a kernel pack, and (since v0.7.1) an
official container image, but no binary; this image builds the
server from source in a multi-stage build and ships the binary
plus the SHA256-verified prebuilt kernel pack (AOT `bmg_g21` +
`bmg_g31` + portable SPIR-V) with the Intel Level Zero userspace
pinned to the same compute-runtime as `xestrata`.

## Volumes

- /data - model storage. The checkpoint goes in `$XE_SERVE_MODEL_DIR`
  (default `/data/model`): `config.json` + safetensors shards + the
  Qwen4 N-gram table, i.e. a plain Hugging Face repo snapshot.

## Model

On every start, the entrypoint runs `/opt/xe-serve/download-model.py`,
which checks the `$XE_SERVE_MODEL_DIR` checkpoint against the
`XE_SERVE_MODEL_REPO` file listing on Hugging Face (python3 stdlib
only) and downloads whichever files are missing — absent, or present
with a size that doesn't match the listing. Files already in place
are left alone, so a populated volume only costs one listing request
and never re-downloads, and extra files (e.g. a locally built N-gram
table) are kept. Each missing file is downloaded to a `.part` temp
file in a hidden staging directory inside the checkpoint and moved into
place only once complete, `config.json` last, so an interrupted
download never leaves a partial file — or a config.json next to
missing shards — in the checkpoint. Staged files survive an
interruption, so a re-run resumes instead of restarting. If Hugging
Face is unreachable, the downloader warns and the server starts
from whatever is already in the checkpoint directory; it fails
only when no `config.json` is present at all. The script
ships in the image next to the binary and can also be run on its own
to pre-fetch a checkpoint, e.g.:

```sh
docker run --rm --entrypoint /opt/xe-serve/download-model.py \
  -v xe-serve-data:/data -e XE_SERVE_MODEL_REPO=SergiioB/Qwen4-35B-A3B-XeBit4 \
  ghcr.io/dtandersen/xe-serve:0.7.1
```

Set `XE_SERVE_HF_TOKEN` (or
`HF_TOKEN`) to send a Bearer token for gated/rate-limited downloads;
unset/empty sends no auth header. Default repo:
`SergiioB/Qwen4-35B-A3B-XeBit4` (~20 GiB). Set
`XE_SERVE_MODEL_REPO=` (empty) to disable downloading and mount a
pre-downloaded checkpoint instead.

## Settings

Everything is an environment variable. Defaults work out of the box.

- XE_SERVE_MODEL_REPO - Hugging Face repo whose missing files are
  downloaded on start
  (default `SergiioB/Qwen4-35B-A3B-XeBit4`; empty = require a mounted
  checkpoint at XE_SERVE_MODEL_DIR)
- XE_SERVE_HF_TOKEN / HF_TOKEN - Hugging Face token for the first-start
  download (default: none; sent as `Authorization: Bearer …` when set)
- XE_SERVE_MODEL_DIR - checkpoint directory (default `/data/model`)
- XE_SERVE_HOST / XE_SERVE_PORT - bind address/port (default `0.0.0.0:8000`;
  upstream defaults to `127.0.0.1`, so the entrypoint always passes these)
- XE_SERVE_MAX_SEQ - context length (default 32768)
- XE_SERVE_KV_DTYPE - `bf16|bf16-shared|int8-shared` (default `bf16`;
  Qwen4 and TP>1 accept `bf16` only)
- XE_SERVE_KV_QUANT - `bf16|int8` (default: empty = `bf16`; Qwen4 MoE
  full-attention KV cache, `int8` halves KV VRAM and is lossy)
- XE_SERVE_VRAM_CAP - GiB VRAM budget for the MoE cache planner (default: empty = auto; must be > 0)
- XE_SERVE_MOE_CACHE_SLOTS / XE_SERVE_MOE_CACHE_POLICY /
  XE_SERVE_MOE_HOST_GB - three-tier MoE expert cache
  (default: empty = off; slots `auto|off|5..512`, policy
  `global|per-layer|rrip`, host `GiB|auto`; tp1 only, not with `--loop`; only useful below ~19 GiB total)
- XE_SERVE_TP - tensor-parallel size, Qwen4 only (default 1; needs one
  GPU per rank and `XE_SERVE_DEVICES` if ranks are not `0..TP-1`)
- XE_SERVE_DEVICES - comma-separated Level Zero device indices, or
  `all` for every visible GPU (`all` alone implies `--pp auto`)
- XE_SERVE_PP - pipeline parallelism, Qwen4 MoE only (default: empty =
  off, i.e. `--pp 1`; `1..8` or `auto` for the zero-config topology
  planner; rejects `--tp` > 1, `--loop`, `--dflash`, and `--mtp-k` > 0)
- XE_SERVE_PP_SPLIT - custom pipeline split, first layer of stages
  1..N-1 (default: empty = balanced split; requires numeric PP >= 2)
- XE_SERVE_MAX_CONCURRENT - continuous-batching slots, Qwen4 only,
  1..8 (default 1; `--dflash` needs 1)
- XE_SERVE_MTP_K - built-in MTP speculative decode, Qwen4 only, 0..7
  (default 0 = off; the Qwen4 recipe uses 1)
- XE_SERVE_SUFFIX_DRAFT - suffix drafting, Gemma/Llama families, 0..7
- XE_SERVE_DSPARK - built-in DSpark, Inkling-2-Mini only, 0..7
- XE_SERVE_PREFILL_CHUNK - prefill chunk size, 0 = auto (default 0;
  >128 is Qwen4-only)
- XE_SERVE_DECODE_STEPS_PER_PREFILL - decode steps between two prefill
  chunks while slots are answering (default: empty = server default 1
  = strict alternation; 1..64, values > 1 need MAX_CONCURRENT >= 2)
- XE_SERVE_DEVICE - device index (default 0)
- XE_SERVE_NGRAM_TABLE - explicit Qwen4 N-gram table path (default:
  auto-detected inside the model dir)
- XE_SERVE_DFLASH / XE_SERVE_DFLASH_K - Qwen4 DFlash-2 drafter dir / K
  (1..7; mutually exclusive with `--mtp-k`)
- XE_SERVE_DFLASH2 / XE_SERVE_DFLASH2_LMHEAD / XE_SERVE_DRAFT_K -
  Qwen3.8 DFlash-2 drafter dir, C-INT4 lm_head, draft K (1..7)
- XE_SERVE_DFLASH_VOCAB_MAP - Qwen4 DFlash-2 vocab map (requires XE_SERVE_DFLASH)
- XE_SERVE_LOOP / XE_SERVE_LOOP_DEPTH - experimental Looped-Qwen4
  adapter (default off; otherwise an explicit adapter path passed
  to `--loop`; depth 1..3, default bundle 3; v0.6.0 allows
  `XE_SERVE_MAX_CONCURRENT=2..4` with loop)
- XE_SERVE_VISION - native Qwen4 vision (default: empty = auto;
  `1` = `--vision`, `0` = `--no-vision` to save ~1 GiB VRAM)
- XE_API_KEY - Bearer API key, read by the server from the
  environment (default: unset = no authentication; a whitespace-only
  key makes the server exit). Supply it from a Secret; it is never
  passed on the command line.
- XE_SERVE_MAX_BODY_MB - max HTTP request body in MiB (default 0 =
  server default 64; raise for vision or 256K+ prompts)
- XE_SERVE_SSE_KEEP_ALIVE_INTERVAL - SSE keep-alive heartbeat in
  seconds (default: empty = server default 30; `0` disables)
- XE_SERVE_PREFIX_CACHE_MB / XE_SERVE_NO_PREFIX_CACHE - hybrid
  prefix-cache budget / disable (default: empty/0 = auto;
  mutually exclusive; v0.7.0 fixes the cold-run / Tier-2 parity bug,
  so the default cache is now parity-clean)
- XE_SERVE_BF16_HC / XE_SERVE_BF16_HEAD - legacy BF16
  hyper-connections / lm_head overrides (default 0 = the new
  lossless W8A16 defaults)
- XE_SERVE_SERVED_MODEL_NAME - id reported by `/v1/models`
- XE_SERVE_CORS_ORIGIN - CORS origin (default: none, matching upstream)
- XE_SERVE_NO_THINK - pass `--no-think` (default 0; thinking mode is
  upstream's default and shows up as `reasoning_content`)
- XE_SERVE_FORCE_SPIRV - force the portable SPIR-V kernels instead of
  the AOT `bmg_g21`/`bmg_g31` binaries (default 0)

The server has **no authentication** by default. Keep it on
localhost or a private network, or front it with an authenticating
gateway, or set `XE_API_KEY`.

## Ports

OpenAI-compatible API on port 8000: `GET /health`, `GET /v1/models`,
`POST /v1/chat/completions`, `POST /v1/completions` (SSE streaming
supported).

## Example

```sh
docker run -d --name xe-serve --device /dev/dri \
  -p 8000:8000 \
  -v xe-serve-data:/data \
  -e XE_SERVE_MODEL_REPO=SergiioB/Qwen4-35B-A3B-XeBit4 \
  -e XE_SERVE_MTP_K=1 -e XE_SERVE_MAX_CONCURRENT=8 \
  ghcr.io/dtandersen/xe-serve:0.7.1
```

First start downloads any missing checkpoint files (~20 GiB for
XeBit4), then
serves it. Chat at http://localhost:8000, or point any
OpenAI-compatible app at http://localhost:8000/v1. On the host the
process needs access to `/dev/dri` (render group / `--device`).

## Building

From the repo root:

```sh
docker buildx build ./images/xe-serve -t xe-serve:local \
  --build-arg XE_SERVE_REF=v0.7.1
```

Build args:

- XE_SERVE_REF - upstream release tag to build (default `v0.7.1`).
  Tag pushes to this repo build that release; see
  `.github/workflows/xe-serve.yaml`.
- XE_SERVE_KERNELS_SHA256 - SHA256 of the prebuilt 19-module kernel
  pack `xe-serve-kernels-<XE_SERVE_REF>.tar.gz` (default: the
  `v0.7.1` pack). A new upstream release needs its pack's hash here.
  Each upstream release changes the kernel ABI, so the binary and
  pack must match.
- UBUNTU_RELEASE - base image release (default `26.04`).
