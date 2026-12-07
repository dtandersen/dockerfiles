# xe-serve runtime: upstream SergiioB/xe-serve built from source.
# Upstream ships no container image and no prebuilt binary — only the
# SHA256-verified kernel pack (AOT bmg_g21/bmg_g31 + portable SPIR-V).
# The build stage compiles the C++20 server with CMake; the runtime stage
# carries just the binary, the kernel pack, and the Intel Level Zero
# userspace (same pinned compute-runtime as images/xestrata).

ARG UBUNTU_RELEASE=26.04
# Upstream release tag, e.g. v0.7.0. The kernel pack asset is named
# xe-serve-kernels-<tag>.tar.gz and its SHA256 is pinned below.
# v0.7.1 enables Qwen3.8-Flash-Next (180B) native vision out of the
# box (Battlemage Xe2 XMX DPAS vision kernels + 3D M-RoPE) and ships a
# new 19-module kernel pack, so a v0.7.0 pack is ABI-incompatible
# and rejected fail-closed. The binary and pack must move together;
# this image still builds from source to keep the entrypoint, model
# downloader, and XE_SERVE_* env translation the chart relies on.
ARG XE_SERVE_REF=v0.7.1
ARG XE_SERVE_KERNELS_SHA256=e51ede8161cfae421ef97c84f6d2f834b104772812dc81d273a7fb94ce523a9e

FROM ubuntu:${UBUNTU_RELEASE} AS build
ARG XE_SERVE_REF
ARG XE_SERVE_KERNELS_SHA256
ENV DEBIAN_FRONTEND=noninteractive

# libze-dev provides libze_loader + ze_api.h (CMake links ze_loader only).
RUN apt-get update && apt-get install -y --no-install-recommends \
      build-essential cmake ca-certificates curl libze-dev \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /src
RUN curl -fsSL "https://github.com/SergiioB/xe-serve/archive/refs/tags/${XE_SERVE_REF}.tar.gz" \
      | tar -xz --strip-components=1 \
    && mkdir -p kernels \
    && curl -fsSL -o /tmp/kernels.tar.gz \
      "https://github.com/SergiioB/xe-serve/releases/download/${XE_SERVE_REF}/xe-serve-kernels-${XE_SERVE_REF}.tar.gz" \
    && echo "${XE_SERVE_KERNELS_SHA256}  /tmp/kernels.tar.gz" | sha256sum -c - \
    && tar -xzf /tmp/kernels.tar.gz -C kernels/ \
    && rm /tmp/kernels.tar.gz \
    && test -f kernels/xe2_ops_bmg_g31.bin \
    && test -f kernels/xe2_ops.spv \
    && test -f kernels/qwen4_ops_bmg_g31.bin \
    && test -f kernels/qwen4_moe_kernels_bmg_g31.bin \
    && test -f kernels/qwen4_i8_tiers_bmg_g31.bin \
    && test -f kernels/qwen4_loop_bmg_g31.bin \
    && test -f kernels/qwen4_vision_bmg_g31.bin \
    && test -f kernels/xebit3_kernels_bmg_g31.bin \
    && test -f kernels/qwen4_dflash2_decode128_bmg_g31.bin \
    && cmake -B build -DCMAKE_BUILD_TYPE=Release \
    && cmake --build build -j"$(nproc)" \
    && ./build/xe-serve --version

FROM ubuntu:${UBUNTU_RELEASE}
ARG UBUNTU_RELEASE
ARG XE_SERVE_REF
ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates curl python3 \
      libze1 intel-opencl-icd ocl-icd-libopencl1 \
    && rm -rf /var/lib/apt/lists/*

# Pinned Intel userspace: same pins as images/xestrata. Ubuntu 26.04's
# compute-runtime has a device-memory bug and IGC 2.27-2.30 miscompiles
# on Battlemage.
ARG INTEL_CR=26.35.39758.10
ARG INTEL_IGC=2.41.5
ARG INTEL_IGC_BUILD=22716
ARG INTEL_GMMLIB=22.10.0
RUN cd /tmp \
    && curl -fsSLO "https://github.com/intel/compute-runtime/releases/download/${INTEL_CR}/libze-intel-gpu1_${INTEL_CR}-0_amd64.deb" \
    && curl -fsSLO "https://github.com/intel/compute-runtime/releases/download/${INTEL_CR}/intel-ocloc_${INTEL_CR}-0_amd64.deb" \
    && curl -fsSLO "https://github.com/intel/compute-runtime/releases/download/${INTEL_CR}/libigdgmm12_${INTEL_GMMLIB}_amd64.deb" \
    && curl -fsSLO "https://github.com/intel/intel-graphics-compiler/releases/download/v${INTEL_IGC}/intel-igc-core-2_${INTEL_IGC}+${INTEL_IGC_BUILD}_amd64.deb" \
    && curl -fsSLO "https://github.com/intel/intel-graphics-compiler/releases/download/v${INTEL_IGC}/intel-igc-opencl-2_${INTEL_IGC}+${INTEL_IGC_BUILD}_amd64.deb" \
    && dpkg -i ./*.deb && apt-get install -y -f --no-install-recommends \
    && rm -f ./*.deb \
    && rm -rf /var/lib/apt/lists/* \
    && ldconfig -p | grep -q libze_intel_gpu

COPY --from=build /src/build/xe-serve /opt/xe-serve/xe-serve
COPY --from=build /src/kernels /opt/xe-serve/kernels
COPY entrypoint.sh /entrypoint.sh
COPY download-model.py /opt/xe-serve/download-model.py
RUN chmod +x /entrypoint.sh /opt/xe-serve/download-model.py /opt/xe-serve/xe-serve \
    && /opt/xe-serve/xe-serve --version

LABEL org.opencontainers.image.title="xe-serve" \
      org.opencontainers.image.description="Native Level Zero C++20 LLM inference server for Intel Arc Xe2 (SergiioB/xe-serve, built from source)" \
      org.opencontainers.image.source="https://github.com/SergiioB/xe-serve" \
      org.opencontainers.image.version="${XE_SERVE_REF}"

VOLUME ["/data"]
EXPOSE 8000
ENTRYPOINT ["/entrypoint.sh"]
