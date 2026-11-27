# FASTER on riscv64

FASTER (`apps/faster`, fork vic-lsh/FASTER `ctm-bench`) is used by NEMO through one binary,
`cc/benchmark-dir/pmem_benchmark` (built by `exp_scripts/faster/build.sh`, run by
`exp_scripts/faster/ycsb_run*.sh`):

```
pmem_benchmark <workload> <#load thr> <#run thr> <zipf> <#records> <#ops> <#warmup ops> <max run secs>
```

`workload`: 0 = YCSB-A (50/50 read/upsert), 1 = B (95/5), 2 = C (read only), 5 = F (50/50 read/RMW).

## Source changes (`scripts/riscv/patches/faster/`; `apps/faster` itself stays at upstream `f19d519`)

The only x86-specific code that is compiled for `pmem_benchmark` is in
`cc/src/environment/file_linux.h`: the `SpinLock` used by the io_uring file handler
(`#ifdef FASTER_URING`, not enabled by NEMO's default build) spun on
`__builtin_ia32_pause()`. It is now arch-guarded:

* x86: `__builtin_ia32_pause()`, unchanged (preprocessor-only change, so x86 codegen is identical).
* RISC-V: the Zihintpause `PAUSE` hint, emitted as `.insn i 0x0F, 0, x0, x0, 0x010`
  (= `fence w,0`, 0x0100000f). Using `.insn` means it assembles with plain `-march=rv64gc`.
  On cores without Zihintpause it decodes as an ordinary FENCE with an empty successor set,
  which has no architectural effect, so it is safe on every RV64 core (the plain `pause`
  mnemonic would require `_zihintpause` in `-march`).
* other: compiler barrier.

Nothing else needed changing: no rdtsc/SSE/inline asm elsewhere in the code used by the
benchmark (timing uses `std::chrono`, which goes through the vDSO/`clock_gettime`; on
RISC-V that is `rdtime`, so it works on Linux >= 6.6 where user `rdcycle` is disabled).
Cache-line constants (64 B) are just alignment/padding and are valid on RISC-V.

## Build

```
scripts/riscv/build_faster.sh            # -> build-riscv/faster/pmem_benchmark (static)
FASTER_URING=1 scripts/riscv/build_faster.sh   # also pmem_benchmark_uring (-DFASTER_URING)
```

FASTER's own CMake is not used (it downloads googletest at configure time and links
`-ltbb`, while Debian riscv64 only ships `libtbb.so`). The script instead:

1. Builds **oneTBB 2022.1.0** (same version as Debian trixie's `libtbb-dev` headers) as a
   static `libtbb.a` from the upstream tarball (sha256-checked), cross-compiled with CMake
   into `build-riscv/faster/tbb-install`. FASTER only uses `tbb::concurrent_queue`
   (`core/native_buffer_pool.h`, `device/storage.h`), which needs a few runtime symbols
   (cache-aligned allocation, concurrent-monitor) from libtbb.
2. Compiles libfaster (`core/address.cc lss_allocator.cc thread.cc`,
   `environment/file_linux.cc`) and `pmem_benchmark.cc` with the same flags CMake Release
   uses (`-std=c++14 -O3 -DNDEBUG -g -DVALUE_SIZE=1024 -DOPT_PAGE_SIZE=2097152`) plus
   `-march=rv64gc -mabi=lp64d`, and links `-static` against `libtbb.a` and the sysroot's
   `libnuma.a libuuid.a libaio.a` (+ `liburing.a` for the uring variant).

Linker warnings about `getaddrinfo` (libnuma `affinity_ip`, unused) and `dlopen` (TBB's
optional tbbmalloc/tbbbind loader; it falls back to malloc) are harmless for static binaries.

## Test (qemu-riscv64 user mode, host)

```
cd build-riscv/faster
qemu-riscv64 ./pmem_benchmark 0 1 2 0.99 100000 2000000 0 10
```

| workload | records | run thr | result |
|---|---|---|---|
| A (0) | 100k | 2 | each thread 1M ops (~500k reads / ~500k writes), 991k ops/s/thread |
| B (1) | 100k, 10k warmup | 2 | 475k reads / 25k writes per thread, 1.22M ops/s/thread |
| C (2) | 100k, 10k warmup | 2 | 500k reads / 0 writes per thread, 1.46M ops/s/thread |
| F (5) | 100k, 10k warmup | 2 | ~250k reads / ~250k RMW per thread, 741k ops/s/thread |
| A (0), CI config (`config_ci.sh`) | 1M | 1 | 19.4M ops in 20 s, 971k ops/s/thread, max RSS 1.26 GB |
| C (2), `pmem_benchmark_uring` | 50k | 1 | 500k reads, completes |

Store population, hash-bucket histogram, warm-up and run phases all complete; op mixes match
the workload definitions. (Throughput numbers are qemu-user emulation, not meaningful.)

## Limitations / notes

* **Workload E (`ycsb_run_e.sh`, id 4) is not implemented in upstream `pmem_benchmark.cc`**
  (no Scan support; the `Workload` enum has no 4) – it prints `Unknown workload!` and exits 1
  on x86 too. Not a port issue.
* The benchmark always sleeps until `<max run secs>` even if all threads finished their ops
  (upstream behaviour) – use a small value for short tests.
* Memory: ~1.26 GB RSS for 1M records (1 KB values); the paper config (25M records) needs
  ~30 GB, so size `#records` to the target's DRAM. The 2 TiB log is reserved lazily (page
  pointer table only), which fits in Sv39's 256 GiB user VA space.
* `SetThreadAffinity` pins thread i to CPU i; on targets with fewer harts than run threads
  `sched_setaffinity` silently fails (upstream behaviour, same as x86).
* Optional compile-time modes (`USE_THP`, `USE_OPT`, `USE_HEMEM`) are commented out in
  upstream CMake and were not built; `USE_THP`/`USE_OPT` paths use `huge_mmap`/MAP_FIXED and
  NUMA rebinding, which cannot be exercised under qemu-user (no hugepages, no NUMA).
* io_uring variant built and runs the in-memory benchmark (it uses `NullDisk`, so no real
  io_uring I/O is performed); real io_uring syscalls under qemu-user were not tested.
