#!/usr/bin/env bash
# Cross-compile FASTER's YCSB benchmark (apps/faster/cc/benchmark-dir/pmem_benchmark, the
# target built by exp_scripts/faster/build.sh and run by exp_scripts/faster/ycsb_run*.sh)
# for riscv64 as a fully static binary, output out-of-tree.
#   scripts/riscv/build_faster.sh          -> $OUT (default build-riscv/faster)
# Same compile definitions/flags as apps/faster/cc/CMakeLists.txt in Release mode
# (-std=c++14 -O3 -DNDEBUG -g, VALUE_SIZE=1024, OPT_PAGE_SIZE=2097152). FASTER's CMake is
# not used because it downloads googletest at configure time and links -ltbb (Debian
# riscv64 ships only libtbb.so), so instead:
#   1. oneTBB (same version as Debian trixie's libtbb-dev, 2022.1.0) is built as a static
#      libtbb.a from the upstream tarball (FASTER only needs tbb::concurrent_queue from it).
#   2. libfaster (src/core/*.cc + src/environment/file_linux.cc) and pmem_benchmark.cc are
#      compiled directly and linked against the sysroot's libnuma.a/libuuid.a/libaio.a.
# env: CROSS (riscv64-linux-gnu-), MARCH (rv64gc), OUT, SYSROOT, JOBS (16),
#      FASTER_URING=1 to also build pmem_benchmark_uring (-DFASTER_URING + liburing.a)
set -euo pipefail
NEMO=$(cd "$(dirname "$0")/../.." && pwd)
CROSS=${CROSS:-riscv64-linux-gnu-}
MARCH=${MARCH:-rv64gc}
OUT=${OUT:-$NEMO/build-riscv/faster}
SYSROOT=${SYSROOT:-$NEMO/build-riscv/sysroot}
JOBS=${JOBS:-16}
# patched copy of apps/faster (scripts/riscv/patches/faster), apps/faster stays at upstream
SRC=$("$NEMO/scripts/riscv/prepare_src.sh" faster)/cc
TBB_VER=2022.1.0
TBB_SHA256=ed067603ece0dc832d2881ba5c516625ac2522c665d95f767ef6304e34f961b5
TBB_URL=https://github.com/uxlfoundation/oneTBB/archive/refs/tags/v$TBB_VER.tar.gz
SYSLIB=$SYSROOT/usr/lib/riscv64-linux-gnu
mkdir -p "$OUT/src" "$OUT/obj"

# ---- 1. static oneTBB ------------------------------------------------------------------
TBB_PREFIX=$OUT/tbb-install
if [ ! -f "$TBB_PREFIX/lib/libtbb.a" ]; then
  tgz=$OUT/src/onetbb-$TBB_VER.tar.gz
  [ -s "$tgz" ] || curl -fsSL -o "$tgz" "$TBB_URL"
  echo "$TBB_SHA256  $tgz" | sha256sum -c -
  rm -rf "$OUT/src/oneTBB-$TBB_VER" && tar -C "$OUT/src" -xzf "$tgz"
  cmake -S "$OUT/src/oneTBB-$TBB_VER" -B "$OUT/tbb-build" -G Ninja \
    -DCMAKE_SYSTEM_NAME=Linux -DCMAKE_SYSTEM_PROCESSOR=riscv64 \
    -DCMAKE_C_COMPILER=${CROSS}gcc -DCMAKE_CXX_COMPILER=${CROSS}g++ \
    -DCMAKE_C_FLAGS="-march=$MARCH -mabi=lp64d" -DCMAKE_CXX_FLAGS="-march=$MARCH -mabi=lp64d" \
    -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF \
    -DTBB_TEST=OFF -DTBB_EXAMPLES=OFF -DTBB_STRICT=OFF -DTBBMALLOC_BUILD=OFF \
    -DTBB_DISABLE_HWLOC_AUTOMATIC_SEARCH=ON \
    -DCMAKE_INSTALL_PREFIX="$TBB_PREFIX" -DCMAKE_INSTALL_LIBDIR=lib
  cmake --build "$OUT/tbb-build" -j"$JOBS"
  cmake --install "$OUT/tbb-build"
fi

# ---- 2. FASTER -------------------------------------------------------------------------
# TBB headers come from the matching static build (listed before the sysroot ones).
CXXFLAGS=(-std=c++14 -O3 -DNDEBUG -g -march=$MARCH -mabi=lp64d
          -DVALUE_SIZE=1024 -DOPT_PAGE_SIZE=2097152
          -I"$SRC/src" -I"$SRC/benchmark-dir" -I"$TBB_PREFIX/include" -isystem "$SYSROOT/usr/include")
LIBS=("$TBB_PREFIX/lib/libtbb.a" "$SYSLIB/libnuma.a" "$SYSLIB/libuuid.a" "$SYSLIB/libaio.a"
      -lstdc++fs -lrt -lm -pthread)

build_variant() {  # <suffix> <extra flags...>
  local sfx=$1; shift
  local od=$OUT/obj$sfx objs=() pids=() rc=0 f o
  mkdir -p "$od"
  for f in core/address.cc core/lss_allocator.cc core/thread.cc environment/file_linux.cc; do
    o=$od/$(basename "${f%.cc}").o; objs+=("$o")
    ${CROSS}g++ "${CXXFLAGS[@]}" "$@" -c "$SRC/src/$f" -o "$o" & pids+=($!)
  done
  o=$od/pmem_benchmark.o
  ${CROSS}g++ "${CXXFLAGS[@]}" "$@" -c "$SRC/benchmark-dir/pmem_benchmark.cc" -o "$o" & pids+=($!)
  for p in "${pids[@]}"; do wait "$p" || rc=1; done
  [ $rc = 0 ] || return 1
  rm -f "$od/libfaster.a"; ${CROSS}ar rcs "$od/libfaster.a" "${objs[@]}"
  ${CROSS}g++ -static -march=$MARCH -mabi=lp64d "$o" "$od/libfaster.a" "${LIBS[@]}" "${EXTRA_LIBS[@]}" \
    -o "$OUT/pmem_benchmark$sfx"
}

EXTRA_LIBS=()
build_variant ""
if [ "${FASTER_URING:-0}" = 1 ]; then
  EXTRA_LIBS=("$SYSLIB/liburing.a"); build_variant _uring -DFASTER_URING
fi
file "$OUT"/pmem_benchmark* | sed "s|$OUT/||"
