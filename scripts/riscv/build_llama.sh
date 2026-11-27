#!/usr/bin/env bash
# Cross-compile llama.cpp (apps/llama.cpp) for riscv64 as fully static binaries
# (rv64gc, no V extension -> ggml's scalar paths), output out-of-tree.
#   scripts/riscv/build_llama.sh        -> $OUT (default build-riscv/llama.cpp)
#   TARGETS="main" scripts/riscv/build_llama.sh   (default: main perplexity llama-bench quantize)
# With CMAKE_SYSTEM_PROCESSOR=riscv64, llama.cpp's CMake takes the "Unknown architecture"
# branch, so no -march=native/-mavx/-mf16c is added; LLAMA_NATIVE=OFF + AVX/F16C/FMA=OFF are
# also set explicitly as belt and braces.
set -euo pipefail
NEMO=$(cd "$(dirname "$0")/../.." && pwd)
CROSS=${CROSS:-riscv64-linux-gnu-}
MARCH=${MARCH:-rv64gc}
OUT=${OUT:-$NEMO/build-riscv/llama.cpp}
# patched copy of apps/llama.cpp (scripts/riscv/patches/llama.cpp), apps/llama.cpp stays at upstream
SRC=$("$NEMO/scripts/riscv/prepare_src.sh" llama.cpp)
# drop a CMake cache that was configured against a different source dir
if [ -f "$OUT/CMakeCache.txt" ] && ! grep -qx "CMAKE_HOME_DIRECTORY:INTERNAL=$SRC" "$OUT/CMakeCache.txt"; then
  rm -rf "$OUT/CMakeCache.txt" "$OUT/CMakeFiles"
fi
TARGETS=${TARGETS:-main perplexity llama-bench quantize}
JOBS=${JOBS:-16}
mkdir -p "$OUT"

TC=$OUT/riscv64-toolchain.cmake
cat > "$TC" <<TCEOF
set(CMAKE_SYSTEM_NAME Linux)
set(CMAKE_SYSTEM_PROCESSOR riscv64)
set(CMAKE_C_COMPILER   ${CROSS}gcc)
set(CMAKE_CXX_COMPILER ${CROSS}g++)
set(CMAKE_C_FLAGS_INIT   "-march=$MARCH -mabi=lp64d")
set(CMAKE_CXX_FLAGS_INIT "-march=$MARCH -mabi=lp64d")
set(CMAKE_EXE_LINKER_FLAGS_INIT "-static")
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
TCEOF

cmake -S "$SRC" -B "$OUT" \
  -DCMAKE_TOOLCHAIN_FILE="$TC" -DCMAKE_BUILD_TYPE=Release \
  -DBUILD_SHARED_LIBS=OFF -DLLAMA_STATIC=ON \
  -DLLAMA_NATIVE=OFF -DLLAMA_AVX=OFF -DLLAMA_AVX2=OFF -DLLAMA_F16C=OFF -DLLAMA_FMA=OFF \
  -DLLAMA_BLAS=OFF -DLLAMA_CUBLAS=OFF -DLLAMA_METAL=OFF -DLLAMA_MPI=OFF \
  -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_SERVER=OFF
cmake --build "$OUT" -j"$JOBS" --target $TARGETS
mkdir -p "$OUT/riscv-bin"
for t in $TARGETS; do cp -f "$OUT/bin/$t" "$OUT/riscv-bin/"; done
file "$OUT"/riscv-bin/*
