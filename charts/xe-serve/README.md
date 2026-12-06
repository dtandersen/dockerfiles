# xe-serve

Helm chart for deploying [xe-serve](https://github.com/SergiioB/xe-serve),
a native Level-Zero C++20 LLM inference server for Intel Arc Xe2 GPUs
with an OpenAI-compatible API. It is built on the TrueCharts
[`common`](https://truecharts.org/common/) library chart.

xe-serve runs XeBit checkpoints (`XeBit4` / `XeBit3.6m` / `XeBit3`)
of Qwen4-35B-A3B, Qwen3.8-27B, Gemma-4-26B-A4B, and Nanbeige4.3-33B,
plus native NVFP4/MXFP8 Inkling-2-Mini. v0.7.0 removes the dead v1
`qwen4_qsa_xmx_prefill` kernel (101 → 100 kernels, 57 files across 19
modules), so the kernel ABI changed again and a v0.6.0 pack is rejected
fail-closed — chart and image must move together. v0.7.0 also fixes the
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

Upstream publishes source and a kernel pack only — there is **no
upstream container image and no prebuilt binary**. The image lives in
the dockerfiles repo at `images/xe-serve/`: a multi-stage build that
compiles the server with CMake and ships the binary plus the
SHA256-verified prebuilt 19-module kernel pack (AOT `bmg_g21` +
`bmg_g31` + portable SPIR-V) and the Intel Level Zero userspace
(pinned to the same compute-runtime as `xestrata`). The build
workflow tags by branch (`main`) and commit SHA; upstream releases
are selected by the Dockerfile `XE_SERVE_REF` build arg, and a
release tag (`xe-serve-v0.7.0`) publishes image tag `0.7.0`.
`appVersion` in `Chart.yaml` and the default `image.tag` track
that release.

```text
ghcr.io/dtandersen/xe-serve:0.7.0
```

## Values

The server is configured under `xeServe` (all values forward to the
image entrypoint as `XE_SERVE_*` env vars):

```yaml
xeServe:
  modelRepo: SergiioB/Qwen4-35B-A3B-XeBit4  # missing files downloaded on start
  hfToken: ""                    # optional HF Bearer token for the download
  modelDir: /data/model        # must match persistence.data.mountPath + /model
  maxSeq: 32768
  kvDtype: bf16                # bf16|bf16-shared|int8-shared
  tp: 1                        # Qwen4 only; one GPU per rank
  maxConcurrent: 1             # Qwen4 only, 1..8
  mtpK: 0                      # Qwen4 MTP speculative decode, 0..7
```

`modelRepo` files missing from the `data` volume are downloaded on
every start (~20 GiB for XeBit4); files already in place are skipped,
so a populated volume only costs one listing request. If Hugging
Face is unreachable the download warns and the server starts from
whatever is already in the volume, failing only when no
`config.json` is present at all. Set it empty to
mount a pre-downloaded checkpoint instead. The server always listens on container port
`8000` — there is no port override — and the Service maps port `80`
to it (`/v1` is the OpenAI-compatible base URL, `/health` is the
probe endpoint). The server has **no authentication** unless
`XE_API_KEY` is supplied from a Secret in the release values; keep
it on a private network or front it with an authenticating gateway. The balanced B70 setup (XeBit4.9, 3x128K slots, BF16 KV) sets only maxSeq/maxConcurrent/mtpK/vision — int8 KV, MoE cache, vram-cap, pp, and decode-steps-per-prefill are off by default and only useful below ~19 GiB total (pp additionally rejects mtp-k > 0, so it stays off with speculative decode). The startup probe allows ~2 hours
to cover a first-start download of missing files. v0.5.0 auto-selects
`prefillChunk=2048` when `maxSeq >= 2048` (`+0.43 GiB` arena);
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
GPUs (`gpu.intel.com/xe: 2`) and the `bf16` KV dtype. All other
values are supplied by the TrueCharts common chart (see its
[documentation](https://truecharts.org/common/) for `persistence`,
`service`, `ingress`, `certificate`, `extraTpl`, and security
contexts). The full `XE_SERVE_*` env list lives in
[images/xe-serve/README.md](../images/xe-serve/README.md).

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
- TrueCharts common: <https://truecharts.org/common/>
