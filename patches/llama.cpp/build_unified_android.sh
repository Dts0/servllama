#!/usr/bin/env bash
# Build the pinned, pre-patched checkout inside the Snapdragon toolchain image.
# The host script validates and installs the staged libraries, including skels.
set -euo pipefail
cd "${1:-/src}"
: "${DEST_JNI:?Set the output directory}"
: "${LLAMA_BUILD_NUMBER:?Set the upstream build number}"
: "${LLAMA_BUILD_COMMIT:?Set the patched build identity}"
: "${ANDROID_NDK_ROOT:?Missing Android NDK}"

build=build-snapdragon
cmake --preset arm64-android-servllama-release -B "${build}" \
    -DGGML_NATIVE=OFF -DANDROID_STL=c++_static -DANDROID_SUPPORT_FLEXIBLE_PAGE_SIZES=ON \
    -DCMAKE_BUILD_WITH_INSTALL_RPATH=ON -DLLAMA_BUILD_APP=OFF -DLLAMA_BUILD_EXAMPLES=OFF \
    -DLLAMA_BUILD_SERVER=ON -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_TOOLS=ON \
    -DLLAMA_BUILD_IS_DEV=OFF -DLLAMA_SUBPROCESS=OFF \
    -DLLAMA_BUILD_UI=OFF -DLLAMA_USE_PREBUILT_UI=OFF \
    -DLLAMA_BUILD_NUMBER="${LLAMA_BUILD_NUMBER}" -DLLAMA_BUILD_COMMIT="${LLAMA_BUILD_COMMIT}"

# ExternalProject builds are independent of llama-server. Avoid compiling every
# CLI utility or using cmake --install, which requires all those targets.
# Limit nested HTP builds to one process per outer Ninja job.
arches=(v73 v75 v79 v81 v85)
CMAKE_BUILD_PARALLEL_LEVEL=1 \
cmake --build "${build}" -j "${BUILD_JOBS:-4}" --target llama-server "${arches[@]/#/htp-}"

mkdir -p "${DEST_JNI}"
# Strip only Android code and leave the build tree untouched. Hexagon
# libraries contain a vendor SWIV section that must be preserved.
strip="${ANDROID_NDK_ROOT}/toolchains/llvm/prebuilt/linux-x86_64/bin/llvm-strip"
"${strip}" --strip-unneeded -o "${DEST_JNI}/libllama-server.so" "${build}/bin/llama-server"
for lib in "${build}"/bin/lib{llama,llama-server-impl,llama-common,mtmd,ggml,ggml-base,ggml-hexagon,ggml-opencl}.so \
           "${build}"/bin/libggml-cpu-*.so; do
    "${strip}" --strip-unneeded -o "${DEST_JNI}/${lib##*/}" "${lib}"
done
for arch in "${arches[@]}"; do
    cp "${build}/ggml/src/ggml-hexagon/libggml-htp-std-${arch}.so" "${DEST_JNI}/"
done
