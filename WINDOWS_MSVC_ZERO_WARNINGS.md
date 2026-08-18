# Windows / MSVC: a warning-free build, and a CUDA `ROUND` correctness fix

This branch does two things on Windows with MSVC and CUDA 13.x:

1. Fixes a real correctness defect in the CUDA backend: `ROUND` produced wrong
   results for `f16` tensors.
2. Removes the compiler-warning suppressions the build carried, and repairs at
   the root everything they were hiding — taking the build from **13478
   diagnostic lines to zero**.

## Attribution

**These changes were produced by Claude (Anthropic).** They are offered as-is
under the repository's existing MIT licence. Nothing outside the diff on this
branch is claimed.

## 1. Correctness: `ROUND` was wrong for `f16`

`ggml/src/ggml-cuda/unary.cu` defined the rounding and truncation ops using the
**double-precision** functions, while their immediate neighbours used the
single-precision ones and the CPU reference (`ggml/src/ggml-cpu/unary-ops.cpp`)
uses `roundf`:

```c
static __device__ __forceinline__ float op_floor(float x) { return floorf(x); }  // float
static __device__ __forceinline__ float op_ceil (float x) { return ceilf(x);  }  // float
static __device__ __forceinline__ float op_round(float x) { return round(x);  }  // double
static __device__ __forceinline__ float op_trunc(float x) { return trunc(x);  }  // double
```

`test-backend-ops` reported, on the CUDA backend:

```
[ROUND] ERR = 0.000002902 > 0.000000100   ROUND(type=f16,ne_a=[128,2,2,2],v=0): FAIL
[ROUND] ERR = 0.000003864 > 0.000000100   ROUND(type=f16,ne_a=[5,7,11,13],v=0): FAIL
[ROUND] ERR = 0.000271887 > 0.000000100   ROUND(type=f16,ne=[7,1,5,3]):         FAIL
[ROUND] ERR = 0.000052923 > 0.000000100   ROUND(type=f16,ne=[1024,1024,1,1]):   FAIL
```

Four observations narrowed it down:

- `ROUND` failed only for `f16`; every `f32` case passed. `f16` has a coarse
  enough grid that exact `.5` values occur often in random data, whereas in
  `f32` they are rare — so a tie-breaking difference only becomes visible in
  `f16`.
- `TRUNC` used the same double-precision function and never failed. Truncation
  has no tie-breaking; rounding does.
- `FLOOR` and `CEIL`, which use the single-precision functions, always passed.
- One of the failing cases behaved differently between the two CUDA
  architectures that were built, so the generated code was not identical
  across targets.

Changing both ops to the single-precision functions — matching the CPU
reference and the neighbouring ops — makes every case pass:

```
Backend CUDA0: OK    10/10 tests passed
Backend CUDA1: OK    10/10 tests passed
3/3 backends passed
OK
```

This also removes an unintended FP64 path from a hot device function, which on
consumer GPUs runs at a small fraction of the FP32 rate.

## 2. A build with no warnings and no suppressions

The build previously silenced three groups of diagnostics:

| location | suppression | applied to |
| --- | --- | --- |
| `ggml/CMakeLists.txt` | `/wd4005 /wd4244 /wd4267 /wd4305 /wd4566 /wd4996 /wd4702` | `ggml-base`, `ggml`, `ggml-cpu*` |
| `vendor/cpp-httplib/CMakeLists.txt` | `/w` | `cpp-httplib` |
| `vendor/cpp-httplib/CMakeLists.txt` | `/w` | `ssl`, `crypto`, `ssl_obj`, `bs_obj`, `compat_obj`, `crypto_obj` |

All three are removed on this branch. Everything they were hiding is repaired
in the source. There is **no** `#pragma warning(disable)`, **no** `/wd####`,
**no** `-diag-suppress`, and no change to any warning level anywhere in this
diff.

Measured on clean builds from an empty build directory:

| | before | after |
| --- | --- | --- |
| ninja steps | 1133 / 1133 | 1133 / 1133 |
| `FAILED` lines | 0 | 0 |
| diagnostic lines | **13478** | **0** |
| unique diagnostic sites | 25 | 0 |

### The 13478 lines came from 25 sites

**nvcc `#177-D`, unused variable — 13376 emissions from 10 sites.** A block of
`constexpr` declarations is shared between branches of the same template; in
the MMA branches `ntx` is derived from `tile_C::I` rather than from the local
`I`, leaving it unreferenced. In `quantize.cu`, `blocks_per_col` is genuinely
used, but only in the branch that `if constexpr (scatter)` discards. Nothing was
deleted: each declaration is kept and marked with `GGML_UNUSED`, the idiom this
codebase already uses in both files (`mmq.cuh`, `quantize.cu`).

**`tests/test-gguf.cpp` — a 32-bit truncation.** `alignment` was `uint32_t`, so
in `GGML_PAD(x, n)` the mask `~(n - 1)` was computed in 32 bits and then
zero-extended when combined with a `size_t`, forcing the upper half of the
result to zero. Any row size above 4 GiB got the wrong offset. Fixed at the
declaration: an alignment in bytes is a `size_t`.

**`src/llama.cpp` — an exception crossing the C ABI.** `llama_load_mode_from_str`
is declared `LLAMA_API` inside `extern "C"`, yet threw `std::invalid_argument`.
Its sibling `llama_load_mode_name` already handled the invalid case with
`GGML_ABORT`; the asymmetry was the defect. The diagnostic message is preserved
verbatim, with the offending string included.

**`src/llama-model.cpp` — narrowing in five places, reported as two.**
`head_ratio` was `int64_t` while the destination field is `uint32_t`. The
compiler reported two instantiations, but five call sites narrowed. Fixing the
variable's type closes all five; fixing only the two reported sites would have
left the rest to reappear.

**`ggml/src/ggml-common.h` — an ordering problem, not a missing guard.** The
`#ifndef static_assert` guard was already present, but the macro was defined
before `<assert.h>` had been included, so the guard had nothing to see and the
CRT's later definition collided. The header now includes `<assert.h>` first.

**`vendor/cpp-httplib` — a header-order collision with WinCrypt.** cpp-httplib
already resolves the conflict itself by undefining the four colliding macros
after including `<wincrypt.h>`. The problem was that `<wincrypt.h>` arrived
first — pulled in by `<winsock2.h>` via `<windows.h>` — so the TLS headers were
processed with the collision already in scope and announced it on every
translation unit. Two complementary changes fix it: `NOCRYPT` closes the
`windows.h` path, and the direct include is moved after the TLS headers. The
Windows root-certificate store remains available; nothing is disabled.

**LibreSSL — four unreachable-code diagnostics.** These are in third-party
source fetched at configure time, so an edit in the build tree would not
survive. `FetchContent_Declare` now runs a small CMake patch script
(`vendor/cpp-httplib/libressl-patch.cmake`) that is idempotent by construction,
needs no `git` or `patch` binary, and fails loudly if the pattern it expects is
absent. The patch removes a redundant `default:` label so the function's
existing trailing `return 0;` becomes the path for an unrecognised value —
semantics unchanged, and the fallback is preserved rather than removed.

The remaining sites are narrowing conversions raised inside the standard
library but caused by call sites in this repository:
`tools/mtmd/clip.cpp`, `tools/mtmd/mtmd-audio.cpp`, `src/llama-graph.cpp`,
`src/llama-quant.cpp`, and `examples/diffusion/diffusion.cpp`. Each is made
explicit at the call site.

## Verification

The full test suite passes:

```
100% tests passed, 0 tests failed out of 45
Total Test time (real) = 459.14 sec
```

`test-backend-ops` alone accounts for 336 s of that and exercises every op on
the CUDA backend against the CPU reference.

## Building

From a Developer Command Prompt:

```
cmake -S . -B build -G Ninja ^
  -DCMAKE_BUILD_TYPE=Release ^
  -DGGML_CUDA=ON ^
  -DCMAKE_CUDA_ARCHITECTURES="<compute-capabilities>" ^
  -DCMAKE_CUDA_COMPILER="%CUDA_PATH%/bin/nvcc.exe" ^
  -DCUDAToolkit_ROOT="%CUDA_PATH%"
cmake --build build
```

`CMAKE_CUDA_ARCHITECTURES` takes a semicolon-separated list of the compute
capabilities you want to target, for example `"80;90"`. CUDA 13.x dropped
everything below `75`. `nvidia-smi --query-gpu=compute_cap --format=csv` reports
what a given machine needs.

Toolchain used for the measurements above: CUDA 13.3 with MSVC 19.5x as the host
compiler, Ninja, and a Python 3 interpreter for the device-code generator. CUDA
13.x is required for a current MSVC toolset: `crt/host_config.h` in 13.3 accepts
host compilers in `[1920, 1960)`, whereas 12.9 accepts `[1910, 1950)` and
therefore rejects it.

Note that `ggml/CMakeLists.txt` still adds `/utf-8` — that is a source-encoding
flag, not a warning suppression, and it stays.
