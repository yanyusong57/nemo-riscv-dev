# NEMO benchmarks on riscv64

All benchmarks are cross-compiled on an x86 host into **fully static riscv64 binaries**
(`riscv64-linux-gnu-gcc` 15, `-march=rv64gc`), so the same binary runs on Debian riscv64
(QEMU) and inside a BusyBox initramfs on the RTL cores. Outputs go to `build-riscv/` (gitignored).

| Workload | Build | Notes |
|---|---|---|
| microbenchmarks | `scripts/riscv/build_microbench.sh` | arch-guarded `rdtscp`/`rdtsc` (→ `rdtime`), SSE2 NT store |
| GAPBS | `scripts/riscv/build_gapbs.sh` | no source changes |
| FASTER | `scripts/riscv/build_faster.sh` | [faster.md](faster.md); builds static oneTBB |
| Silo | `scripts/riscv/build_silo.sh` | [silo.md](silo.md); RVWMO fences |
| llama.cpp | `scripts/riscv/build_llama.sh` | [llama.md](llama.md); scalar (no RVV) |

Third-party static libraries: `scripts/riscv/fetch_debian_libs.sh` (Debian trixie riscv64
`.deb`s unpacked into `build-riscv/sysroot`, no root needed).

## Patches to nested submodules

`apps/faster`, `apps/silo` and `apps/llama.cpp` are third-party repos we cannot push to, so they
stay at the upstream commits NEMO pins and our changes live as patch files in
`scripts/riscv/patches/<app>/`. `scripts/riscv/prepare_src.sh <app>` copies `apps/<app>` to
`build-riscv/src/<app>` and applies the patches there; the build scripts call it automatically,
so `apps/` is never modified.

To change a patch: make a branch in the submodule, apply the existing patches with
`git am scripts/riscv/patches/<app>/*.patch`, edit + commit, then regenerate with
`git format-patch <upstream-commit>..HEAD -o scripts/riscv/patches/<app>/` and check the
submodule back out at the upstream commit.
