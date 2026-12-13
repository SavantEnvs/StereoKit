# syntax=docker/dockerfile:1.7
#
# StereoKit commit image. Builds StereoKitC (the C/C++ engine core) with ASan+UBSan and links
# libFuzzer harnesses over its public asset loaders (models, textures, shaders, sounds, fonts).
FROM ghcr.io/savantenvs/base:20261023

ARG COMMIT
ARG REPO_URL
ARG SOURCE_DATE_EPOCH
ARG SANITIZER_FLAGS
ARG COVERAGE_FLAGS=
ARG MAYHEM_JOBS=

# StereoKitC on Linux links EGL/gbm/X11/Xfixes/fontconfig; headless runs use Mesa's llvmpipe EGL.
USER root
RUN [ -n "$SOURCE_DATE_EPOCH" ] && repro-sources-list.sh || true ; \
    apt-get update && apt-get install -yq --no-install-recommends \
      cmake ninja-build git unzip ca-certificates curl \
      libfontconfig-dev libgl-dev libegl-dev libgbm-dev libx11-dev libxfixes-dev mesa-common-dev \
      libegl1 libgl1-mesa-dri libgbm1 libegl-mesa0 \
 && rm -rf /var/lib/apt/lists/*

# Upstream's CMake fetches these with CPM at configure time. Pre-fetch each at the exact pin the
# upstream CMakeLists.txt names, so build.sh configures offline via CPM_<name>_SOURCE (SPEC §6.2 item 19).
ARG OPENXR_SHA=288d3a7ebc1ad959f62d51da75baa3d27438c499
ARG MESHOPT_SHA=c21d3be6ddf627f8ca852ba4b6db9903b0557858
ARG BASISU_SHA=900e40fb5d2502927360fe2f31762bdbb624455f
ARG SKGPU_VER=2025.6.27
ARG SKGPU_SHA256=d08b5eba1372ab131fa6c489ca86088d2d38a552d602161aa5ecb2b63f87c4fd
ARG CPM_VER=0.38.7
ARG CPM_SHA256=83e5eb71b2bbb8b1f2ad38f1950287a057624e385c238f6087f94cdfc44af9c5
RUN set -eux; D=/opt/toolchains/deps; \
    fetch() { mkdir -p "$1" && cd "$1" && git init -q && git fetch -q --depth 1 "$2" "$3" \
              && git checkout -q FETCH_HEAD && rm -rf .git && cd /; }; \
    fetch $D/openxr_loader-1.0.34/src https://github.com/KhronosGroup/OpenXR-SDK $OPENXR_SHA; \
    fetch $D/meshoptimizer-0.20/src https://github.com/zeux/meshoptimizer $MESHOPT_SHA; \
    fetch $D/basis_universal-1.16.4/src https://github.com/BinomialLLC/basis_universal $BASISU_SHA; \
    curl -fsSL -o /tmp/skgpu.zip https://github.com/StereoKit/sk_gpu/releases/download/v${SKGPU_VER}/sk_gpu.v${SKGPU_VER}.zip; \
    echo "${SKGPU_SHA256}  /tmp/skgpu.zip" | sha256sum -c -; \
    mkdir -p $D/sk_gpu-${SKGPU_VER}/src && unzip -q /tmp/skgpu.zip -d $D/sk_gpu-${SKGPU_VER}/src && rm /tmp/skgpu.zip; \
    mkdir -p $D/cpm-${CPM_VER}/cpm; \
    curl -fsSL -o $D/cpm-${CPM_VER}/cpm/CPM_${CPM_VER}.cmake https://github.com/cpm-cmake/CPM.cmake/releases/download/v${CPM_VER}/CPM.cmake; \
    echo "${CPM_SHA256}  $D/cpm-${CPM_VER}/cpm/CPM_${CPM_VER}.cmake" | sha256sum -c -; \
    chmod -R a+rX $D; chmod a+x $D/sk_gpu-${SKGPU_VER}/src/tools/linux_x64/skshaderc

# Upstream's real test suite is the C# Examples/StereoKitTest app (`-test`, tools/Run-Tests.ps1), so the
# image carries a pinned .NET 8 SDK; its NuGet packages are restored below into a baked-in package folder
# that build.sh then uses as its only (offline) package source.
ARG DOTNET_SDK_VER=8.0.428
ARG DOTNET_SDK_SHA512=33212bb99a2bf003973d41106c7e8fe94208a12958ff601d4a476be379403c85a7dc9183a6ec64dfb44ded7102965be09f35add1758e68e9251bae7891d7b7bf
ENV DOTNET_ROOT=/opt/toolchains/dotnet \
    NUGET_PACKAGES=/opt/toolchains/deps/nuget-packages \
    DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1 DOTNET_SKIP_FIRST_TIME_EXPERIENCE=1 \
    DOTNET_SYSTEM_GLOBALIZATION_INVARIANT=1
ENV PATH=/opt/toolchains/dotnet:$PATH
RUN set -eux; \
    curl -fsSL -o /tmp/dotnet.tgz https://builds.dotnet.microsoft.com/dotnet/Sdk/${DOTNET_SDK_VER}/dotnet-sdk-${DOTNET_SDK_VER}-linux-x64.tar.gz; \
    echo "${DOTNET_SDK_SHA512}  /tmp/dotnet.tgz" | sha512sum -c -; \
    mkdir -p $DOTNET_ROOT && tar -xzf /tmp/dotnet.tgz -C $DOTNET_ROOT && rm /tmp/dotnet.tgz; \
    chmod -R a+rX $DOTNET_ROOT; mkdir -p $NUGET_PACKAGES && chown 2000:2000 $NUGET_PACKAGES

USER mayhem
WORKDIR /mayhem
COPY --chown=2000:2000 . /mayhem

# Restore the test app's NuGet packages (and StereoKit.csproj's, by reference) while the network is up.
RUN dotnet restore Examples/StereoKitTest/StereoKitTest.csproj

RUN if [ -x /opt/mayhem/ccache/prefill ]; then /opt/mayhem/ccache/prefill bash mayhem/build.sh; \
    else bash mayhem/build.sh; fi

RUN if [ -f mayhem/test.sh ]; then bash mayhem/test.sh; else echo "no mayhem/test.sh — repo ships no functional tests"; fi

LABEL org.opencontainers.image.source="${REPO_URL}" \
      org.opencontainers.image.revision="${COMMIT}" \
      rlenv.tier="commit" \
      rlenv.source_date_epoch="${SOURCE_DATE_EPOCH}" \
      rlenv.user="mayhem"

USER mayhem
WORKDIR /mayhem
