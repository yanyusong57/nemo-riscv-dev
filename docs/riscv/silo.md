# Silo on riscv64

Silo (`apps/silo`, nested submodule; sources in `apps/silo/silo`, base commit `90c7cae9`)
is cross-compiled for riscv64 Linux as a fully static `dbtest` binary. This is the same
target NEMO uses (`exp_scripts/silo/build.sh`: `MODE=perf make dbtest`).

Source changes live in `scripts/riscv/patches/silo/` (`apps/silo` itself stays at upstream
`90c7cae9`). Every architecture-specific change is guarded with
`#if defined(__x86_64__)/__x86__ ... #elif defined(__riscv)`, so x86 builds compile the
same code as before. The x86 path was syntax-checked with the host g++.

## Source changes (apps/silo/silo)

| File | Change |
|---|---|
| `amd64.h` | `nop_pause()`: on RISC-V, emits the Zihintpause `PAUSE` through its raw encoding `.4byte 0x0100000f`. `rdtsc()`: on RISC-V, uses `rdtime`. |
| `scopedperf.hh` | `tsc_ctr`/`tscp_ctr` use `rdtime` (`tscp` adds a `fence rw,rw` first). `pmc_ctr` returns 0 because user-mode PMCs are not available. |
| `macros.h` | `COMPILER_MEMORY_FENCE` becomes `fence rw,rw` on RISC-V and stays a compiler barrier on x86. |
| `masstree/compiler.hh` | On RISC-V, `fence()` → `fence rw,rw`, `acquire_fence()` → `fence r,rw`, `release_fence()` → `fence rw,w`, `memory_fence()` → `fence rw,rw` (instead of `mfence`), and `relax_fence()` → PAUSE. The asm for `xchg{b,w,l,q}` is now x86-only; other architectures use `__atomic_exchange_n(SEQ_CST)`. Prefetch uses `__builtin_prefetch`, `ntohq` uses `__builtin_bswap64`, `read_pmc` returns 0 and `read_tsc` uses `rdtime`. |
| `prefetch.h` | `__builtin_prefetch` on targets other than x86. |
| `util.h` | Forward-declares the global `operator<<` for `std::pair` and `std::vector`, so `util::format_list` compiles with GCC 15 (two-phase lookup). This change is not tied to an architecture. |
| `Makefile` | Two opt-in knobs; the defaults are unchanged. `LZ4_STATIC=1` builds and links `third-party/lz4/liblz4.a` instead of `liblz4.so` + rpath. `MASSTREE_CONFIGURE_ARGS` passes extra arguments to masstree's `./configure` (used for `--host=riscv64-linux-gnu CXX=... CC=...`). |

### Why these choices
- **Memory ordering.** Silo and Masstree were written for x86-TSO. At every point where
  they rely on ordering (tuple version read → data → re-validate, lock release by plain
  store, spinlock unlock, Masstree node versions), they use only a compiler barrier
  (`COMPILER_MEMORY_FENCE`, `fence()`, `acquire_fence()`, `release_fence()`). RVWMO allows
  load→load, load→store and store→store reordering, so these points now emit real FENCEs:
  - Silo's generic barrier and Masstree's `fence()` use a full `fence rw,rw`. This is
    conservative because their use sites mix acquire and release roles.
  - Masstree's explicitly named acquire/release fences use the minimal `r,rw` / `rw,w`.
  
  CAS operations (`__sync_*`) are already full barriers on RISC-V, because GCC emits
  `lr/sc.aqrl` or `amo*.aqrl`. Code that already uses `std::atomic` (ticker/RCU) is
  portable as written.
- **No 128-bit CAS.** Silo/Masstree do not use `cmpxchg16b` or `__int128` atomics; the
  widest CAS is 8 bytes, which RV64A supports natively. Masstree's `./configure`
  correctly detects `HAVE___SYNC_*_8` under the cross configure.
- **`rdtime` instead of `rdcycle`.** Linux ≥ 6.6 disables user-mode `rdcycle`, while
  `rdtime` is always readable. `rdtime` runs at the platform timebase (usually 1–10 MHz),
  not at the core clock. Silo uses these counters only for optional scopedperf probes
  (the event counters are off in the `perf` mode); all reported timings use
  `gettimeofday`/`clock_gettime`.
- **PAUSE as `.4byte 0x0100000f`.** `PAUSE` is defined as `FENCE` with pred=W, succ=0.
  Cores without Zihintpause execute it as an ordinary FENCE with an empty successor set,
  which is a legal no-op-like instruction, so the hint is safe on every RV64GC core. Using
  the raw encoding avoids the need for `-march=..._zihintpause`. A plain `nop` would also
  be safe but loses the hint on cores that implement it.

## Build

```sh
# one-time: riscv64 static libs (numa, pmem, db_cxx, aio are in the default set)
scripts/riscv/fetch_debian_libs.sh
scripts/riscv/fetch_debian_libs.sh zlib1g-dev zlib1g libssl-dev libcrypt-dev
# build (copies apps/silo/silo -> build-riscv/silo-src, builds there with -j16)
scripts/riscv/build_silo.sh                       # -> build-riscv/silo/dbtest{,.stripped}
CHECK_INVARIANTS=1 scripts/riscv/build_silo.sh    # -> build-riscv/silo/dbtest.check{,.stripped}
```

- Toolchain: `riscv64-linux-gnu-g++` 15, `-march=rv64gc -mabi=lp64d -static`.
- Sysroot headers are added with `-idirafter`, so they never shadow the cross toolchain's
  headers.
- `apps/silo` stays clean. The Makefile insists on in-tree `out-*` directories,
  `masstree/config.h` and lz4 objects, so the build runs in the rsync copy
  `build-riscv/silo-src`.
- Output: `build-riscv/silo/dbtest`, a statically linked RISC-V ELF of about 28 MB with
  debug info. A stripped copy of about 4.6 MB is written next to it.
- Remaining warnings come from upstream code: deprecated `unary_function`, packed-member
  addresses and unused variables. There is also a glibc static-link note about
  `getaddrinfo`, from the stats server and openssl/libdb; it is not used by the benchmark.

## Run

NEMO's `exp_scripts/silo/run.sh` arguments (bench=tpcc, threads=4, scale=50, runtime=3600,
`--numa-memory 16G`) work unchanged on a RISC-V Linux system with hugepages, for example:

```sh
./dbtest --verbose --bench tpcc --num-threads 4 --scale-factor 50 --runtime 3600 --numa-memory 16G
```

`--numa-memory` pre-faults the allocator arenas with `mmap(MAP_HUGETLB)`. That call needs
reserved 2 MB hugetlb pages, for example `echo N > /proc/sys/vm/nr_hugepages`, plus a
kernel with `CONFIG_HUGETLBFS`. If neither is available, leave out `--numa-memory`, which
falls back to libc malloc. The alternative is to rebuild with `SM_PG=1` (small pages),
which changes allocator behaviour.

## Test results (qemu-riscv64 user mode, x86 host, 16 host CPUs)

| Command (`qemu-riscv64 build-riscv/silo/<bin> --verbose ...`) | Result |
|---|---|
| `dbtest --bench tpcc --num-threads 2 --scale-factor 2 --runtime 10` | rc=0, 8,362 txn/s, 0 aborts, mix D/NO/OS/P/SL = 2722/30245/2666/28648/2638 |
| `dbtest --bench tpcc --num-threads 4 --scale-factor 1 --runtime 15` (contended) | rc=0, 8,774 txn/s, 5,581 aborts/s (expected with 4 threads on 1 warehouse) |
| `dbtest --bench ycsb --num-threads 4 --scale-factor 10000 --runtime 15` | rc=0, 512,569 ops/s, Read 5.33 M / Write 1.33 M |
| `dbtest.check --bench tpcc --num-threads 4 --scale-factor 1 --runtime 15` (CHECK_INVARIANTS) | rc=0, 10,381 txn/s, 6,802 aborts/s, no invariant or assert failures |

All runs completed with no assertion failures. The transaction mix matches the TPC-C
45/43/4/4/4 workload. The numbers measure QEMU emulation speed and say nothing about
RISC-V performance.

With `--numa-memory 1G` under qemu-user, the run aborts with
`mmap: Cannot allocate memory` in `allocator::FaultRegion`. The cause is `MAP_HUGETLB`
with `HugePages_Total: 0` on the host; this is expected and is not a port bug.

## Limitations / open issues
- **Ordering is not validated by QEMU.** qemu-user on an x86 host runs guest memory
  accesses with the host's TSO ordering, so these tests cannot expose a missing RVWMO
  fence. The fences above were placed by analysis. Running contended TPC-C (`--num-threads`
  > `--scale-factor`) with `dbtest.check` on a weakly-ordered RTL core (BOOM, or
  multi-core Rocket) is the real test.
- Only the code paths used by `dbtest` were ported: `benchmarks/`, Silo core and the
  Masstree headers. Masstree's standalone tools (`mtd`, `mttest`, ...) and
  `new-benchmarks` were not built. Their remaining x86 asm (e.g. the 32-bit `mul`
  helpers) is already behind `__x86_64__` guards.
- PMEM mode (`PMEM=1`, hardcoded `/mnt/pmem12/test.txt`) was not exercised. libpmem is
  linked, as in the upstream Makefile, but is unused in the default build.
- `CACHELINE_SIZE` stays at 64, which matches Rocket, BOOM and BlackParrot L1 lines.
