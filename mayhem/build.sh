#!/usr/bin/env bash
# mayhem/build.sh — build StereoKitC (sanitized + SanCov) and its libFuzzer harnesses, plus, with the
# project's normal flags, the shared libStereoKitC.so and upstream's C# test app (Examples/StereoKitTest)
# that test.sh runs, and the known-answer probe mayhem/sk_oracle.cpp.
# Offline: every CPM dependency resolves from /opt/toolchains/deps and every NuGet package from
# $NUGET_PACKAGES (both pre-fetched by mayhem/Dockerfile).
set -euo pipefail
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH

: "${SANITIZER_FLAGS=-fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer}"
: "${DEBUG_FLAGS:=-g -gdwarf-3}"
: "${CC:=clang}" ; : "${CXX:=clang++}" ; : "${LIB_FUZZING_ENGINE:=-fsanitize=fuzzer}"
: "${MAYHEM_JOBS:=$(nproc)}"
: "${COVERAGE_FLAGS=}"
export SANITIZER_FLAGS DEBUG_FLAGS CC CXX LIB_FUZZING_ENGINE MAYHEM_JOBS COVERAGE_FLAGS

cd "$SRC"
D=/opt/toolchains/deps
# sk_gpu's CMakeLists chmods its bundled skshaderc, which fails on the root-owned read-only cache:
# give the build its own copy of that one dependency, under upstream's gitignored bin/ (outside mayhem/,
# so crash frames in sk_gpu.h are attributed to the library, not to the harness).
SKGPU=bin/mayhem-deps/sk_gpu-2025.6.27
rm -rf "$SKGPU" && mkdir -p bin/mayhem-deps && cp -r $D/sk_gpu-2025.6.27/src "$SKGPU"
DEP_ARGS=(
  -DCPM_SOURCE_CACHE=$D/cpm-0.38.7
  -DCPM_openxr_loader_SOURCE=$D/openxr_loader-1.0.34/src
  -DCPM_meshoptimizer_SOURCE=$D/meshoptimizer-0.20/src
  -DCPM_basis_universal_SOURCE=$D/basis_universal-1.16.4/src
  -DCPM_sk_gpu_SOURCE="$SRC/$SKGPU"
  -DFETCHCONTENT_FULLY_DISCONNECTED=ON
  -DSK_BUILD_TESTS=OFF -DSK_BUILD_SHARED_LIBS=OFF -DSK_PHYSICS=OFF
  # "None": no per-config flags, so upstream's Release-only -O3 -flto stays out of the fuzz build.
  -DCMAKE_BUILD_TYPE=None
)
SYS_LIBS=(-lEGL -lgbm -lX11 -lXfixes -lfontconfig -lpthread -ldl -lm)

sk_libs() {  # static libs of a configured StereoKit build dir, in link order
  local b="$1"
  echo "$b/libStereoKitC.a" "$(find "$b/_deps" -name libopenxr_loader.a | head -1)" \
       "$(find "$b/_deps" -name libmeshoptimizer.a | head -1)"
}

# 1) StereoKitC with sanitizers + SanCov (fuzzer-no-link) + DWARF 3.
# Two UBSan checks are relaxed (ASan and the rest of UBSan stay on and halting):
#  - nonnull-attribute: StereoKitC calls memset(NULL, 0, 0) for empty arrays during sk_init itself
#    (asset_types/material.cpp material_create), which would abort every target before its first input.
#  - null: StereoKitC takes `&arr[0]` of empty array_t's (libraries/array.h operator[] returns a
#    reference) before passing count 0, e.g. model_obj.cpp on an OBJ with no faces; the reference is
#    never read. Real null dereferences still fault and are reported by ASan.
#  - alignment: micro_ply.h packs mixed-width PLY properties into one byte buffer and stores floats at
#    unaligned offsets for any vertex layout with a uchar before a float (e.g. colour + uv), so nearly
#    every PLY input halts there; the store is benign on x86-64.
UBSAN_RELAX=""
case "$SANITIZER_FLAGS" in *undefined*) UBSAN_RELAX="-fno-sanitize=nonnull-attribute,null,alignment" ;; esac
FUZZ_FLAGS="$SANITIZER_FLAGS $UBSAN_RELAX -fsanitize=fuzzer-no-link $DEBUG_FLAGS -O1"
cmake -G Ninja -S . -B mayhem/build-fuzz "${DEP_ARGS[@]}" \
  -DCMAKE_C_FLAGS="$FUZZ_FLAGS" -DCMAKE_CXX_FLAGS="$FUZZ_FLAGS"
cmake --build mayhem/build-fuzz -j"$MAYHEM_JOBS" --target StereoKitC
read -r -a FUZZ_LIBS <<< "$(sk_libs mayhem/build-fuzz)"

# 2) Harnesses: one binary per format, each also as a -standalone reproducer.
$CXX $SANITIZER_FLAGS $DEBUG_FLAGS -c mayhem/lsan_off.cc -o mayhem/build-fuzz/lsan_off.o
$CC $SANITIZER_FLAGS $DEBUG_FLAGS -c "$STANDALONE_FUZZ_MAIN" -o mayhem/build-fuzz/standalone_main.o
build_harness() {  # <name> <defines...>
  local name="$1"; shift
  local common=(-std=c++17 $SANITIZER_FLAGS $DEBUG_FLAGS -O1 -IStereoKitC "$@" mayhem/fuzz_sk_asset.cpp
                mayhem/build-fuzz/lsan_off.o "${FUZZ_LIBS[@]}" "${SYS_LIBS[@]}")
  $CXX $LIB_FUZZING_ENGINE "${common[@]}" -o "/mayhem/$name"
  $CXX mayhem/build-fuzz/standalone_main.o "${common[@]}" -o "/mayhem/$name-standalone"
}
build_harness fuzz_model_obj  -DSK_FUZZ_MODEL '-DSK_FUZZ_EXT="obj"'
build_harness fuzz_model_gltf -DSK_FUZZ_MODEL '-DSK_FUZZ_EXT="glb"'
build_harness fuzz_model_ply  -DSK_FUZZ_MODEL '-DSK_FUZZ_EXT="ply"'
build_harness fuzz_tex        -DSK_FUZZ_TEX
build_harness fuzz_tex_basis  -DSK_FUZZ_KTX2
build_harness fuzz_shader     -DSK_FUZZ_SHADER
build_harness fuzz_sound      -DSK_FUZZ_SOUND '-DSK_FUZZ_EXT="wav"'

build_harness fuzz_model_stl  -DSK_FUZZ_MODEL '-DSK_FUZZ_EXT="stl"' -DSK_FUZZ_STL_PAD_HEADER

# 3) Test suite, with the project's normal flags: StereoKitC as the shared library the C# binding loads,
# configured like upstream's Linux_x64_Release preset (Release, lld; its post-build step copies the .so to
# bin/distribute/bin/Linux/x64/Release/ and skshaderc to tools/skshaderc/, both gitignored).
TEST_ARGS=("${DEP_ARGS[@]/-DSK_BUILD_SHARED_LIBS=OFF/-DSK_BUILD_SHARED_LIBS=ON}")
TEST_ARGS=("${TEST_ARGS[@]/-DCMAKE_BUILD_TYPE=None/-DCMAKE_BUILD_TYPE=Release}")
cmake -G Ninja -S . -B mayhem/build-test "${TEST_ARGS[@]}" \
  -DCMAKE_C_FLAGS="$COVERAGE_FLAGS" -DCMAKE_CXX_FLAGS="$COVERAGE_FLAGS" \
  -DCMAKE_EXE_LINKER_FLAGS=-fuse-ld=lld -DCMAKE_SHARED_LINKER_FLAGS=-fuse-ld=lld \
  -DCMAKE_MODULE_LINKER_FLAGS=-fuse-ld=lld
cmake --build mayhem/build-test -j"$MAYHEM_JOBS" --target StereoKitC
SKLIB_DIR="$SRC/bin/distribute/bin/Linux/x64/Release"
[ -f "$SKLIB_DIR/libStereoKitC.so" ] || { echo "missing $SKLIB_DIR/libStereoKitC.so" >&2; exit 1; }

# Upstream's C# test app (tools/Run-Tests.ps1), offline. StereoKit/BuildStereoKitSDK.targets would
# re-run `cmake --preset` itself (a reconfigure without the offline dependency overrides, which fetches
# from the network), so mayhem/sk_prebuilt_native.targets replaces that one target with a no-op:
# StereoKitC was built just above.
dotnet build Examples/StereoKitTest/StereoKitTest.csproj -c Release --source "$NUGET_PACKAGES" \
  -p:CustomAfterMicrosoftCommonTargets="$SRC/mayhem/sk_prebuilt_native.targets" -p:SKIgnoreMissingBinaries=true

# Known-answer probe over the asset loaders, linked against the same shared library.
$CXX -std=c++17 -O2 $COVERAGE_FLAGS -IStereoKitC mayhem/sk_oracle.cpp -L"$SKLIB_DIR" -lStereoKitC \
  -Wl,-rpath,"$SKLIB_DIR" "${SYS_LIBS[@]}" -o mayhem/build-test/sk_oracle
