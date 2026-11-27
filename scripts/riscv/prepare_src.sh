#!/usr/bin/env bash
# Make a patched copy of a NEMO app for the riscv64 build, leaving apps/<app> pristine
# (the submodules stay at the upstream commits NEMO pins).
#   scripts/riscv/prepare_src.sh <app>        # app = faster | llama.cpp | silo
# Copies apps/<app> (without .git) to build-riscv/src/<app> and applies
# scripts/riscv/patches/<app>/*.patch in order. Prints the copy's path.
set -euo pipefail
NEMO=$(cd "$(dirname "$0")/../.." && pwd)
APP=$1
SRC=$NEMO/apps/$APP
DST=${PREPARE_SRC_ROOT:-$NEMO/build-riscv/src}/$APP
PATCHES=$NEMO/scripts/riscv/patches/$APP
[ -d "$SRC" ] || { echo "no such app: $SRC" >&2; exit 1; }
mkdir -p "$DST"
# --checksum: files changed only by our patches are rewritten from pristine and then
# re-patched, everything else keeps its mtime (incremental rebuilds stay cheap)
rsync -a --checksum --delete --exclude .git "$SRC/" "$DST/" >&2
for p in "$PATCHES"/*.patch; do
  [ -e "$p" ] || continue
  patch -s -p1 -d "$DST" --no-backup-if-mismatch < "$p" >&2 \
    || { echo "patch failed: $p" >&2; exit 1; }
done
echo "$DST"
