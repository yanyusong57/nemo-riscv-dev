# llama.cpp on riscv64

Workload: `apps/llama.cpp` (nested submodule, upstream commit `328b83de2`, build 1662,
"ggml : fixed check for _MSC_VER (#4535)", Dec 2023, GGUF v3).

## How NEMO uses llama.cpp

There are no llama run scripts in this tree (`exp_scripts/` has faster, flexkvs, gap, gups,
memcached, redis, silo, but no llama). What exists:

* `CMakeLists.txt` builds `libhemem-llama.so` (= the normal app shim compiled with
  `-DLLAMA -DALLOC_HEMEM`), meant to be `LD_PRELOAD`ed into llama.cpp's `main`.
* `src/app/interpose.c`: under `LLAMA` it calls `mallopt(M_MMAP_THRESHOLD, 0)`, so every
  malloc goes through mmap and gets intercepted/managed; `LLAMA_SIZE` is hard-coded to
  **80 GiB**, and commented-out code reserved that much heap for the model.
* `src/app/ipc.c`: under `LLAMA` the app asks the UCM to zero pages (`add_app_req.zero = true`).

The model is not named anywhere. An 80 GiB reservation suggests a ~70B-parameter model
(e.g. Llama-2-70B Q8_0, ~73 GB) or a 13B–34B model at F16 (26–68 GB). **This needs to be
confirmed with the NEMO authors.** Either way it is far too large for RTL simulation;
for RTL use the tiny models below (stories260K = 1.2 MB, stories15M Q4_0 = 18 MB).

## RISC-V support in this llama.cpp version

ggml only has RVV paths gated on `__riscv_v_intrinsic` (ggml-quants.c, ggml-impl.h). With
`-march=rv64gc` that macro is undefined, so all quantized dot products / F16 conversions use
the scalar C fallback. Nothing riscv-specific needed patching.

With `CMAKE_SYSTEM_PROCESSOR=riscv64` llama.cpp's CMake prints "Unknown architecture" and adds
no arch flags; `build_llama.sh` also sets `LLAMA_NATIVE/AVX/AVX2/F16C/FMA=OFF` explicitly. Verified
the generated flags contain only `-march=rv64gc` (no `-march=native`, `-mavx*`, `-mf16c`, `-mfma`).
The project pins `CMAKE_C_STANDARD 11` / `CXX_STANDARD 11`, so gcc 15's C23 default does not apply;
the build is warning-clean on gcc 15.2.

## Changes

Patch `scripts/riscv/patches/llama.cpp/0001-*.patch` (`apps/llama.cpp` itself stays at upstream `328b83de2`):

* `common/CMakeLists.txt`, `scripts/gen-build-info-cpp.cmake`: generate `build-info.cpp` in the
  CMake binary dir instead of `common/` in the source tree (the script keeps its old default
  when `OUTPUT_FILE` isn't passed). Purely so the out-of-tree build leaves `apps/llama.cpp`
  untouched; no behaviour change on any architecture.

New NEMO files:

* `scripts/riscv/build_llama.sh` – writes a CMake toolchain file and builds static
  `main perplexity llama-bench quantize` (override with `TARGETS=`) into
  `build-riscv/llama.cpp`; binaries are copied to `build-riscv/llama.cpp/riscv-bin/`.
* `scripts/riscv/fetch_llama_models.sh` – downloads `stories260K.gguf` and
  `stories15M-q4_0.gguf` (huggingface.co/ggml-org/models, `tinyllamas/`) into
  `build-riscv/models` (gitignored) and writes `stories15M-q4_0-fixed.gguf`.
* `scripts/riscv/gguf_fix_empty_token.py` – the published `stories15M-q4_0.gguf` has an empty
  string as vocab token 30143, which trips this version's
  `GGML_ASSERT(codepoints_from_utf8(word).size() > 0)` (llama.cpp:2763) on every arch. The script
  rewrites the GGUF with the token replaced by `<empty_30143>` (tensor data copied unchanged,
  re-aligned). stories260K loads as-is.

## Build and run

```sh
scripts/riscv/build_llama.sh            # CROSS=riscv64-linux-gnu- MARCH=rv64gc JOBS=16
scripts/riscv/fetch_llama_models.sh
cd build-riscv
qemu-riscv64 llama.cpp/riscv-bin/main -m models/stories15M-q4_0-fixed.gguf \
    -p "Once upon a time" -n 64 -t 4 --temp 0
qemu-riscv64 llama.cpp/riscv-bin/llama-bench -m models/stories15M-q4_0-fixed.gguf -p 32 -n 32 -t 4
qemu-riscv64 llama.cpp/riscv-bin/perplexity -m models/stories15M-q4_0-fixed.gguf -f <text> -c 128
```

Binaries: ELF 64-bit RISC-V, RVC, double-float ABI, statically linked, ~3.5 MB each.

## Results (qemu-riscv64 user mode on the x86 host)

`main`, stories15M Q4_0, prompt "Once upon a time", greedy:

> Once upon a time, there was a little girl named Lily. She loved to play outside and explore
> the world around her. One day, she went on an adventure in the forest and found a big, shiny
> rock. She picked it up and put it in her pocket. As she continued walking, she saw a beautiful

| model | threads | prompt eval | generation |
|---|---|---|---|
| stories15M Q4_0 | 1 | 38.9 tok/s | 36.2 tok/s |
| stories15M Q4_0 | 4 | 78.9 tok/s | 68.8 tok/s |
| stories260K F32 | 4 | 433 tok/s | 312 tok/s |

`llama-bench` (t=4): pp32 81.0 ± 1.2 t/s, tg32 70.6 ± 1.1 t/s.
`perplexity` (c=128, 4 chunks, repetitive toy text): PPL 7.93, runs to completion.
These numbers are QEMU emulation speed, not representative of real hardware.

## Limitations / notes

* Static binaries cannot be `LD_PRELOAD`ed, so `libhemem-llama.so` can't be interposed into
  these binaries as-is; running under NEMO's shim would need a dynamic build or linking the shim
  in. (Use `-DLLAMA_STATIC=OFF` and drop `-static` from the toolchain file for that.)
* Scalar ggml kernels only (no RVV); the RTL cores are RV64GC, so this is the intended path.
* For RTL, use stories260K (1.2 MB) or stories15M (18 MB) with
  `-n` small, `-t 1`, and `--no-mmap` if the initramfs lacks a file-backed mmap path. The model
  file must be included in the initramfs.
* The model NEMO actually used is unknown (80 GiB reservation in interpose.c); confirm with authors.
* llama.cpp `main` doesn't use MAP_HUGETLB, so the qemu-user hugepage issue doesn't arise.
