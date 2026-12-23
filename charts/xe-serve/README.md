# xe-serve

Helm chart for deploying [xe-serve](https://github.com/SergiioB/xe-serve),
a native Level-Zero C++20 LLM inference server for Intel Arc Xe2 GPUs
with an OpenAI-compatible API. It is built on the TrueCharts
[`common`](https://truecharts.org/common/) library chart.

xe-serve runs XeBit checkpoints (`XeBit4` / `XeBit3.6m` / `XeBit3`)
of Qwen4-35B-A3B, Qwen3.8-27B, Gemma-4-26B-A4B, and Nanbeige4.3-33B,
plus native NVFP4/MXFP8 Inkling-2-Mini and Muse Glimmer 1.5 30B
(native INT4 `fractional_q4` / EXL3, DFlash-2 assistant with
multi-slot continuous batching, v0.19.0+). v0.14.0 ships a new
26-module Xe2 kernel pack (78 files); v0.11.0 added
opt-in ManifoldKV (`manifold_2b|3b|4b|5b`); v0.9.0 added unified
paged KV, on by default at
`--max-concurrent > 1`, so an older pack is rejected fail-closed —
chart and image must move together. v0.7.1 enables
Qwen3.8-Flash-Next (180B) native vision out of the box. v0.7.0 fixes the
prefix-cache cold-run / Tier-2 parity bug (upstream PR #30 / issue #34)
and adds pipeline parallelism (`--pp`) plus interleaved decode
(`--decode-steps-per-prefill`), both off by default. v0.6.0 added the
three-tier MoE expert cache and int8 KV. v0.5.0 adds the four-tier
Qwen4-35B-A3B W8A16 ladder (`XeBit4.3` / `XeBit4.9` / `XeBit6.1` /
`XeBit8.6`); the legacy `XeBit4` checkpoints remain supported by
the same binary. It is unrelated to [xestrata](../xestrata/) — the
two projects are independent. GGUF and raw BF16 checkpoints are
rejected fail-closed; use llama.cpp or vLLM XPU for those.

## Image

The chart deploys the official upstream container image (published
since v0.7.1); no source build is involved. Its entrypoint is the
`xe-serve` binary itself, so the chart renders the `serve`
invocation directly from the `xeServe` values below (the binary and
its kernel pack live at `/usr/local/bin/xe-serve` and
`/opt/xe-serve/kernels` in the image). The source-built image in
`images/xe-serve/` is retained only for `download-model.py`, used to
pre-populate a checkpoint directory on the host.

```text
ghcr.io/sergiiob/xe-serve:v0.19.0
```

## Values

The server is configured under `xeServe` (each value becomes a
`serve` CLI flag; empty/zero values are omitted):

```yaml
xeServe:
  modelDir: /data/model        # checkpoint dir; must be pre-populated
  maxSeq: 32768
  kvDtype: bf16                # bf16|bf16-shared|int8-shared
  tp: 1                        # Qwen4 only; one GPU per rank
  maxConcurrent: 1             # slots; Qwen4 1..8, Muse 1..32 (upper bound is the binary's)
  mtpK: 0                      # Qwen4 MTP speculative decode (0 = off; upper bound is the binary's)
  mtpWeights: ""               # Qwen4 MTP head file (--mtp-weights, v0.8.1+)
```

The upstream image has no model downloader: the checkpoint
(`config.json` plus safetensors) must already be present in
`modelDir` when the pod starts. Pre-populate it on the host with
`images/xe-serve/download-model.py` (stdlib-only Hugging Face
snapshot top-up; see that README). The server always listens on container port
`8000` — there is no port override — and the Service maps port `80`
to it (`/v1` is the OpenAI-compatible base URL, `/health` is the
probe endpoint). The server has **no authentication** unless
`XE_API_KEY` is supplied from a Secret in the release values; keep
it on a private network or front it with an authenticating gateway. The balanced B70 setup (XeBit4.9, 3x128K slots, BF16 KV) sets only maxSeq/maxConcurrent/mtpK/vision — int8 KV, MoE cache, vram-cap, pp, and decode-steps-per-prefill are off by default and only useful below ~19 GiB total (pp additionally rejects mtp-k > 0, so it stays off with speculative decode). The startup probe allows ~2 hours
for a slow model load. With `prefillChunk: 0` the binary picks the
chunk size itself (4096 when the card has ≥3.5 GiB of headroom,
up to 8192);
`prefillChunk: 0` therefore means the new auto behaviour.

GPU, memory, and placement defaults target a single B70 (32 GB):

```yaml
resources:
  requests:
    cpu: 100m
    memory: 32Gi
    gpu.intel.com/xe: 1
  limits:
    memory: 32Gi
    gpu.intel.com/xe: 1
```

The Qwen4 XeBit4 recipe (MTP + batching) sets `mtpK: 1` and
`maxConcurrent: 8` and needs ~22 GiB of VRAM; `tp: 2` needs two
GPUs (`gpu.intel.com/xe: 2`) and the `bf16` KV dtype. `mtpWeights`
points `--mtp-weights` at a MTP head file for existing
pre-v0.8.1 downloads; fresh HF downloads already include the
`1207` head in the MTP shard, so they can leave it empty. All other
values are supplied by the TrueCharts common chart (see its
[documentation](https://truecharts.org/common/) for `persistence`,
`service`, `ingress`, `certificate`, `extraTpl`, and security
contexts). The flag reference lives in the upstream
[README](https://github.com/SergiioB/xe-serve#essential-flags); the
former `XE_SERVE_*` env mapping is preserved in
`images/xe-serve/entrypoint.sh`.

## Helmfile

The chart is intended to be configured through Helmfile values:

```yaml
releases:
  - name: xe-serve
    chart: ../dockerfiles/charts/xe-serve
    namespace: xe-serve
    values:
      - releases/xe-serve/values.yaml
```

## Upstream

- xe-serve: <https://github.com/SergiioB/xe-serve>
- Qwen4-35B-A3B XeBit4: <https://huggingface.co/SergiioB/Qwen4-35B-A3B-XeBit4>
- Muse Glimmer 1.5 30B INT4: <https://huggingface.co/meta-models/Muse-Glimmer-1.5-30B-INT4>
- Muse Glimmer 1.5 DFlash-2 assistant: <https://huggingface.co/meta-models/Muse-Glimmer-1.5-30B-INT4-assistant>
- TrueCharts common: <https://truecharts.org/common/>
