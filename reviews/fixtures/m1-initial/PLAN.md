# PLAN

Roadmap for a handwritten AArch64 assembly LLM inference engine (llama2.c / stories15M),
targeting Cortex-A53. See `CLAUDE.md` for the hard constraints every milestone must respect.
Milestones below map to the phases of the original execution mandate; each must pass its
own gate before the next begins.

## Milestone 0 — Environment, toolchain, reference, smoke test (DONE under QEMU, 2026-11-29)

- Verify host/toolchain situation; choose WSL2 Ubuntu as the build+test environment.
- Initialize project skeleton (`src/`, `reference/`, `tools/`, `tests/`, `build/`,
  `Makefile`, docs) and a local git repo.
- Vendor `karpathy/llama2.c` as a pinned git submodule; download and checksum-verify
  `stories15M.bin`; produce one deterministic (greedy, fixed prompt/length) reference
  generation sample.
- Handwritten AArch64 syscall-only smoke test (`write`+`exit`, no libc), assembled/linked
  with direct binutils commands, running correctly under `qemu-aarch64`, provably a
  statically linked AArch64 ELF with no `NEEDED`/`INTERP` entries.
- `make smoke` is the pass/fail gate. See PROGRESS.md for actual results.

## Milestone 1 — Model loading & memory safety (Phase 2 of the mandate) (IN PROGRESS)

> The Codex review workflow (CLAUDE.md) was adopted after Milestone 1 implementation had
> started. This plan records the design as built; it goes to review together with the
> implementation.

### Scope

Production assembly modules (`src/asm/`, shared layout and macros in `include/defs.inc`):

| Module | Responsibility |
| --- | --- |
| `sys.s` | Raw `svc #0` wrappers: openat, close, read, write, fstat, mmap, munmap, exit_group; `llm_last_errno` |
| `io.s` | `llm_write_all` (EINTR retry, partial writes, zero-progress → -EIO), `llm_puts`, `llm_put_u64` |
| `str.s` | `llm_strlen`, `llm_streq`, `llm_parse_u64` (digits only, overflow-checked) |
| `arith.s` | Checked `llm_ck_mul`, `llm_ck_add`, `llm_align_up` |
| `model.s` | `llm_model_parse` (pure header validation + layout), `llm_model_open`, `llm_model_close` |
| `arena.s` | Bump allocator over one anonymous mapping |
| `state.s` | `llm_state_bytes`, `llm_state_alloc`, `llm_state_free`: llama2.c RunState buffers for a context length |
| `main.s` | `_start`, CLI `arm-llm <model.bin> [-c <ctx>]`, error reporting, summary on stderr |

Out of scope: tokenizer, forward pass, sampling, timing (`clock_gettime`), benchmarks.

### Design decisions

- The checkpoint is mapped whole with `PROT_READ`, `MAP_PRIVATE`. Weights are never
  copied, and the fd is closed straight after the `mmap`.
- Header fields are read as signed int32. Every dimension must be > 0. `vocab_size < 0`
  selects an unshared classifier, and its magnitude must be ≤ INT32_MAX (run.c's
  `abs(INT_MIN)` is undefined behaviour).
- Structural checks:
  - `dim % n_heads == 0`
  - `n_kv_heads ≤ n_heads` and `n_heads % n_kv_heads == 0`
  - `head_size` is even (RoPE works on pairs; the legacy table size is
    `seq_len*head_size/2`)
- Every element count, byte size and cumulative offset uses checked 64-bit `umulh`/`adds`
  arithmetic. The tensor order and sizes mirror run.c `memory_map_weights`, including the
  two legacy `freq_cis` tables.
- **The file size must equal the size the config implies.** Smaller is "truncated",
  larger is "trailing data". A file starting with `ak42` (newer llama2.c export formats)
  is rejected as unsupported.
- Only the 28 header bytes are dereferenced during validation, and only after
  `st_size ≥ 28` has been checked. Non-regular files are rejected after `fstat`.
- Context length `ctx` is set with `-c` and defaults to `seq_len`; it must satisfy
  `1 ≤ ctx ≤ seq_len`. The KV-cache takes `2 × n_layers × ctx × kv_dim × 4` bytes.
- All run-state buffers come from one zero-filled anonymous arena. Each buffer is
  64-byte aligned (the A53 cache-line size) and sized with checked arithmetic.
- Status codes are positive integers (defs.inc). Syscall failures also record the errno.
  Exit status is 0 on success, 1 on runtime/model errors, 2 on usage errors.
  Diagnostics go to stderr only.
- Every exported function follows AAPCS64 and is callable from C.

### Acceptance criteria and tests (`make test`)

1. `make smoke` still passes (Milestone 0 gate).
2. `make isa`: a disassembly denylist scan of the production binary finds nothing:
   - no SDOT/UDOT/I8MM/BF16/FP16FML, SVE/SME, LSE atomics, RDM, crypto, v8.3+ or FP16
     arithmetic
   - no undecodable words
   - no `.arch`, `.cpu`, `.arch_extension` or `.inst` directives in the sources
   - the scan itself rejects a planted SDOT
3. `make unit`: a C harness (dev-only, static AArch64, run under QEMU) linked against the
   production objects covers:
   - checked arithmetic, parse_u64, streq/strlen, write_all/put_u64 edge cases
   - header validation for every malformed class listed in this plan
   - tensor offsets for several valid configs (stories15M, GQA, MQA, unshared, minimal),
     compared against run.c's own `memory_map_weights`
   - loading stories15M and synthetic models with both the asm loader and run.c's
     `build_transformer`: identical config, offsets and mapped bytes
   - open-path errors (missing file, directory, empty, truncated, trailing)
   - run-state sizes and bounds: alignment, no overlap, zero-filled, writable, KV formula
   - an ABI probe checking that x19–x29, d8–d15 and sp are preserved by every exported
     function
4. `make cli`: integration tests of the production binary under QEMU check exit status,
   exact stderr and empty stdout for:
   - a valid model, with and without `-c`
   - each malformed-file class
   - usage errors
   - no run may end in a signal
5. `make rss`: peak RSS measured under QEMU with every weight page and every state page
   touched. The result is reported as an upper bound for the 256 MiB target; native
   measurement stays pending.

## Milestone 2 — Scalar numerical kernels + differential testing (Phases 3–4)

- Scalar AArch64 implementations of matmul, RMSNorm, RoPE, softmax, SiLU/SwiGLU,
  attention + causal masking, MHA/GQA, KV-cache update, residual add, classifier
  projection — each independently differential-tested against the pinned C reference
  before moving to the next.
- Math primitives without libm (exp, rsqrt, reciprocal, sin/cos or precomputed RoPE
  tables), with documented approximation method and measured max abs/rel error.
- Justified tolerances, not bit-exactness; numerically stable (max-subtracted) softmax.

## Milestone 3 — Tokenizer & generation (Phase 5)

- llama2.c tokenizer format: vocab scores/lengths, BPE merge, UTF-8 + byte fallback,
  BOS/EOS, safe decoding, prompt/context-boundary validation.
- Deterministic greedy decoding first, then temperature/top-k/top-p sampling with a
  seedable PRNG and a CLI (model path, tokenizer path, prompt, length, temperature, seed,
  benchmark mode).

## Milestone 4 — Syscalls & error handling hardening (Phase 6)

- Direct `svc #0` wrappers for openat/read/write/lseek or fstat/mmap/munmap/close/
  clock_gettime/exit; correct handling of negative returns, EINTR, partial I/O; stderr for
  diagnostics, stdout for generated text; no root required; every recoverable failure →
  message + non-zero exit.

## Milestone 5 — Cortex-A53 NEON optimization (Phase 7)

- Independent SIMD accumulators, scheduling, unrolling, register pressure, cache-friendly
  traversal, alignment, prefetching — each optimization measured independently and kept
  only if it has a measurable benefit without an accuracy regression.

## Milestone 6 — Benchmarking (Phase 8)

- Three implementations compared on identical workloads: optimized C reference, scalar
  asm, NEON asm. **Build the C reference twice for this**: an accuracy-focused build (no
  fast-math) for correctness comparison, and a separate performance-focused build
  (`-O3`/`-ffast-math` or similar) for the speed comparison — don't conflate the two.
- Measure load time, time-to-first-token, prompt throughput, generation tok/s, peak RSS,
  binary size, CPU utilization, page faults/cache misses where measurable, and (on real
  hardware only) temperature/throttling. Multiple iterations, fixed prompts/tokens/seeds,
  cold vs. warm distinguished. No fabricated numbers.

## Milestone 7 — Future INT8 quantization (Phase 9, design/document only until Milestone 6 passes)

- Shared high-level pipeline for FP32 and future INT8 kernels; document per-channel/group
  quantization, scale factors, weight packing, INT32 accumulation, dequantization,
  Cortex-A53-compatible integer NEON, and quality evaluation. Do not implement until the
  FP32 engine fully passes.

## Acceptance criteria (Phase 10, final release)

- Statically linked AArch64 ELF, no interpreter/shared-lib deps (`readelf` confirms it).
- No unsupported Cortex-A53 instructions anywhere in the binary.
- stories15M + matching tokenizer load and run correctly; all differential/integration
  tests pass; coherent text from an arbitrary prompt; deterministic generation reproduces
  under fixed settings; malformed model files rejected safely.
- Memory and performance documented (BENCHMARKS.md, once created). Builds from a clean
  checkout using documented commands (README.md).
- If physical Raspberry Pi hardware is unavailable when this is assessed, native-hardware
  validation is explicitly marked **pending**, never claimed as passed.
