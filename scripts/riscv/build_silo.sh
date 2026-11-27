#!/usr/bin/env bash
# Cross-compile Silo's dbtest (apps/silo/silo, same target as exp_scripts/silo/build.sh:
# MODE=perf make dbtest) for riscv64 as a fully static binary.
#
# Silo's Makefile builds in-tree (out-perf.masstree/, masstree/config.h, lz4 objects), so the
# source tree is first mirrored to $SRC_COPY and built there; apps/silo stays clean.
#   scripts/riscv/build_silo.sh            -> $OUT/dbtest (default build-riscv/silo)
# env: CROSS (riscv64-linux-gnu-), MARCH (rv64gc), JOBS (16), MODE (perf), SYSROOT, OUT, SRC_COPY,
#      CHECK_INVARIANTS (0; 1 builds Silo's invariant-checking variant -> $OUT/dbtest.check)
# Needs riscv64 static libs in $SYSROOT (numa, pmem, db_cxx, aio, z, crypt, ssl, crypto):
#   scripts/riscv/fetch_debian_libs.sh                       # defaults (numa, pmem, db, aio ...)
#   scripts/riscv/fetch_debian_libs.sh zlib1g-dev libssl-dev libcrypt-dev
set -euo pipefail
NEMO=$(cd "$(dirname "$0")/../.." && pwd)
CROSS=${CROSS:-riscv64-linux-gnu-}
MARCH=${MARCH:-rv64gc}
JOBS=${JOBS:-16}
MODE=${MODE:-perf}
CHECK_INVARIANTS=${CHECK_INVARIANTS:-0}
SFX=; [ "$CHECK_INVARIANTS" = 1 ] && SFX=.check
SYSROOT=${SYSROOT:-$NEMO/build-riscv/sysroot}
OUT=${OUT:-$NEMO/build-riscv/silo}
SRC_COPY=${SRC_COPY:-$NEMO/build-riscv/silo-src}
# patched copy of apps/silo (scripts/riscv/patches/silo), apps/silo stays at upstream
SRC=$("$NEMO/scripts/riscv/prepare_src.sh" silo)/silo
LIBDIR=$SYSROOT/usr/lib/riscv64-linux-gnu

for l in numa pmem db_cxx aio z crypt ssl crypto; do
  [ -f "$LIBDIR/lib$l.a" ] || { echo "missing $LIBDIR/lib$l.a (run fetch_debian_libs.sh)"; exit 1; }
done

mkdir -p "$SRC_COPY" "$OUT"
# mirror sources; keep previous build products in the copy for incremental rebuilds
rsync -a --delete --exclude '.git' --exclude 'out-*' \
  --exclude 'masstree/config.h' --exclude 'masstree/config.status' --exclude 'masstree/config.log' \
  --exclude 'masstree/GNUmakefile' --exclude 'masstree/_masstree_config.d' \
  --exclude 'third-party/lz4/*.o' --exclude 'third-party/lz4/*.a' --exclude 'third-party/lz4/*.so' \
  "$SRC/" "$SRC_COPY/"

ARCHFLAGS="-march=$MARCH -mabi=lp64d"
INC="-idirafter $SYSROOT/usr/include -idirafter $SYSROOT/usr/include/riscv64-linux-gnu"
CXX="${CROSS}g++ $ARCHFLAGS $INC"
CC="${CROSS}gcc $ARCHFLAGS"

make -C "$SRC_COPY" -j"$JOBS" MODE="$MODE" dbtest \
  CXX="$CXX" CC="$CC" AR="${CROSS}ar" \
  CHECK_INVARIANTS="$CHECK_INVARIANTS" LZ4_STATIC=1 \
  CUSTOM_LDPATH="-static -L$LIBDIR" \
  MASSTREE_CONFIGURE_ARGS="--host=riscv64-linux-gnu CXX='$CXX' CC='$CC'"

BIN="$SRC_COPY/out-$MODE$SFX.masstree/benchmarks/dbtest"
cp "$BIN" "$OUT/dbtest$SFX"
${CROSS}strip -o "$OUT/dbtest$SFX.stripped" "$OUT/dbtest$SFX"
file "$OUT/dbtest$SFX" "$OUT/dbtest$SFX.stripped"
