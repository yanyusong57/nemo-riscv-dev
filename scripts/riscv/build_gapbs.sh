#!/usr/bin/env bash
# Cross-compile GAPBS (apps/gapbs) kernels for riscv64 as static binaries, with the same
# flags as apps/gapbs/Makefile (-std=c++11 -O3 -fopenmp), output out-of-tree.
#   scripts/riscv/build_gapbs.sh        -> $OUT (default build-riscv/gapbs)
set -euo pipefail
NEMO=$(cd "$(dirname "$0")/../.." && pwd)
CROSS=${CROSS:-riscv64-linux-gnu-}
MARCH=${MARCH:-rv64gc}
OUT=${OUT:-$NEMO/build-riscv/gapbs}
SRC=$NEMO/apps/gapbs/src
mkdir -p "$OUT"
KERNELS="bc bfs cc cc_sv pr pr_spmv sssp tc converter"
pids=()
for k in $KERNELS; do
  ${CROSS}g++ -std=c++11 -O3 -Wall -fopenmp -march=$MARCH -mabi=lp64d -static \
    "$SRC/$k.cc" -o "$OUT/$k" &
  pids+=($!)
done
rc=0; for p in "${pids[@]}"; do wait "$p" || rc=1; done
ls -1 "$OUT"; exit $rc
