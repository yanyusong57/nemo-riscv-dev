#!/usr/bin/env bash
# Cross-compile NEMO microbenchmarks for riscv64 Linux as fully static binaries
# (no dependency on the target's glibc/libstdc++ version; usable in a BusyBox initramfs).
#   scripts/riscv/build_microbench.sh            -> $OUT (default build-riscv/microbenchmarks)
# env: CROSS (riscv64-linux-gnu-), MARCH (rv64gc), OUT, JOBS
set -euo pipefail
NEMO=$(cd "$(dirname "$0")/../.." && pwd)
CROSS=${CROSS:-riscv64-linux-gnu-}
MARCH=${MARCH:-rv64gc}
OUT=${OUT:-$NEMO/build-riscv/microbenchmarks}
OBJ=$OUT/obj
mkdir -p "$OBJ"
CFLAGS="-O2 -g -march=$MARCH -mabi=lp64d -I$NEMO/libs/util/include -I$NEMO/libs/util -I$NEMO/microbenchmarks"
LDFLAGS="-static -pthread -lm"
# gcc >= 15 defaults to C23, where `void f()` means f(void); NEMO code relies on the
# older meaning (handlers declared without prototypes), so build C as gnu17.
CSTD="-std=gnu17"

# lib-util
for f in "$NEMO"/libs/util/*.c; do
  ${CROSS}gcc $CSTD $CFLAGS -c "$f" -o "$OBJ/util_$(basename "${f%.c}").o"
done
${CROSS}ar rcs "$OBJ/libutil.a" "$OBJ"/util_*.o
# shared microbenchmark sources (microbenchmarks/*.c)
COMMON=()
for f in "$NEMO"/microbenchmarks/*.c; do
  o="$OBJ/mb_$(basename "${f%.c}").o"; ${CROSS}gcc $CSTD $CFLAGS -c "$f" -o "$o"; COMMON+=("$o")
done

fail=0
for src in "$NEMO"/microbenchmarks/bin/*.c "$NEMO"/microbenchmarks/bin/*.cpp; do
  name=$(basename "${src%.*}")
  if [[ $src == *.cpp ]]; then CC=${CROSS}g++; STD=""; else CC=${CROSS}gcc; STD=$CSTD; fi
  if $CC $STD $CFLAGS "$src" "${COMMON[@]}" "$OBJ/libutil.a" $LDFLAGS -o "$OUT/$name" 2> "$OBJ/$name.err"; then
    echo "OK   $name"
  else
    echo "FAIL $name (see $OBJ/$name.err)"; fail=1
  fi
done
exit $fail
