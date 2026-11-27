#!/usr/bin/env bash
# Download riscv64 .debs from Debian and unpack them into a sysroot (no root needed),
# for cross-linking third-party libraries (static .a preferred) into riscv64 benchmarks.
#   scripts/riscv/fetch_debian_libs.sh [pkg ...]      -> $SYSROOT (default build-riscv/sysroot)
# env: SUITE (trixie), MIRROR (http://deb.debian.org/debian), SYSROOT, CACHE
set -euo pipefail
NEMO=$(cd "$(dirname "$0")/../.." && pwd)
SUITE=${SUITE:-trixie}
MIRROR=${MIRROR:-http://deb.debian.org/debian}
SYSROOT=${SYSROOT:-$NEMO/build-riscv/sysroot}
CACHE=${CACHE:-$NEMO/build-riscv/debs}
PKGS=("$@")
[ ${#PKGS[@]} -gt 0 ] || PKGS=(
  libaio-dev libaio1t64 libnuma-dev libnuma1 uuid-dev libuuid1
  libtbb-dev libtbb12 libtbbmalloc2 libtbbbind-2-5
  libdb5.3++-dev libdb5.3-dev libdb5.3t64
  libpmem-dev libpmem1 liburing-dev liburing2
)
mkdir -p "$SYSROOT" "$CACHE"
IDX=$CACHE/Packages-$SUITE-riscv64
if [ ! -s "$IDX" ]; then
  curl -fsSL "$MIRROR/dists/$SUITE/main/binary-riscv64/Packages.xz" | xz -d > "$IDX"
fi
for p in "${PKGS[@]}"; do
  f=$(awk -v p="$p" '$1=="Package:"{cur=$2} $1=="Filename:" && cur==p {print $2; exit}' "$IDX")
  if [ -z "$f" ]; then echo "MISSING $p (not in $SUITE riscv64)"; continue; fi
  deb=$CACHE/$(basename "$f")
  [ -s "$deb" ] || curl -fsSL -o "$deb" "$MIRROR/$f"
  dpkg-deb -x "$deb" "$SYSROOT"
  echo "OK      $p  ($(basename "$f"))"
done
# make absolute symlinks inside the sysroot relative so they resolve within it
find "$SYSROOT" -type l -lname '/*' | while read -r l; do
  t=$(readlink "$l"); ln -sfn "$SYSROOT$t" "$l"
done
