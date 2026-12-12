# PLAN

Roadmap for a handwritten AArch64 assembly LLM inference engine (llama2.c / stories15M),
targeting Cortex-A53. See `CLAUDE.md` for the hard constraints every milestone must respect.

**Target hardware: Raspberry Pi 3 Model A+** (BCM2837B0, quad-core Cortex-A53 at
1.4 GHz, 512 MB RAM). This was corrected on 2026-11-30; milestones written before then
say "Pi 3 Model B".
- The instruction set is identical, so no completed milestone is affected.
- What changes: the memory budget (≤ 128 MiB peak RSS; `make rss` tightened from
  256 MiB) and the benchmark protocol (Milestone 6).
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

## Milestone 1 — Model loading & memory safety (Phase 2 of the mandate) (DONE at `2a914e8`; Codex approval waived by the user, see PROGRESS.md)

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

1. `make smoke` still passes (Milestone 0 gate). `make gate` (its regression tests) and
   `make fixture` (verify-only reference check) also pass. Both were added in response
   to reviews/milestone-00.md.
2. `make isa`: a disassembly denylist scan of a symbol-stripped copy of the production
   binary finds nothing:
   - no SDOT/UDOT/I8MM/BF16/FP16FML, SVE/SME, LSE atomics, RDM, crypto, v8.3+ or FP16
     arithmetic
   - no undecodable or `.word` instruction words
   - only `.text` in executable segments (production is linked with
     `-z separate-code -z noexecstack`)
   - no `.arch`, `.cpu`, `.arch_extension` or `.inst` directives in the sources

   The scan's self-test must flag planted forbidden forms, including unreachable and
   data-encoded ones.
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
   touched. It **fails at ≥ 256 MiB** (128 MiB since the 2026-11-30 hardware
   correction) and is part of `make test`. The result is
   reported as an upper bound for the target; native measurement stays pending.

The full gate is `make test` = `smoke gate fixture isa unit cli rss`.
`tools/mutation_test.py` (one deliberate bug per mutant) checks that the suite is strong
enough to catch real defects. It must kill every mutant.

Contracts on mapped-file lifetime, what "corrupt" means, ownership and reuse are in
ARCHITECTURE.md (M1-P1, M1-P2).

## Milestone 2 — Scalar numerical kernels + forward pass (Phases 3–4) (DONE; Codex APPROVED at `cbbc95b`)

### Scope

Scalar (non-NEON) AArch64 implementations of every computation in run.c `forward()`,
composed into `llm_forward(model, state, token, pos)`. That function produces the logits
for one token at one position and updates the KV-cache. Out of scope: tokenizer and
sampling (Milestone 3), NEON (Milestone 5), benchmarks (Milestone 6). Greedy decoding
is exercised only from the test harness, using run.c's tokenizer.

| Module | Functions | Mirrors run.c |
| --- | --- | --- |
| `mathf.s` | `llm_exp` (double), `llm_expf`, `llm_sincos` (double) | `expf`, `powf`/`cosf`/`sinf` |
| `kernels.s` | `llm_matmul`, `llm_rmsnorm`, `llm_softmax`, `llm_swiglu`, `llm_add`, `llm_rope` | `matmul`, `rmsnorm`, `softmax`, FFN SiLU loop, residual adds, RoPE loop |
| `attention.s` | `llm_attention(model, state, layer, pos)` | Attention loop (scores, causal softmax over 0..pos, weighted sum, MHA/GQA/MQA via `kv_mul`) |
| `forward.s` | `llm_forward(model, state, token, pos)` | `forward()` |
| `state.s` (extended) | RoPE cos/sin tables built in `llm_state_alloc` | the per-position `powf`/`cosf`/`sinf` |

### Design decisions

- **Operation order mirrors run.c exactly:** sequential accumulation, same expression
  structure, `score / sqrtf(head_size)` as a division. Every multiply-add uses `fmadd`,
  a single rounding. GCC contracts run.c's `a += b*c` the same way on AArch64 by
  default.
- **No libm.** Square root and division use the base A64 `fsqrt`/`fdiv` instructions,
  which IEEE-754 defines as correctly rounded. No approximation is needed.
- **exp:** computed in double, then rounded to float for `llm_expf`.
  - Reduction: `n = round(x/ln2)`, `r = x − n·ln2_hi − n·ln2_lo`, the fdlibm split.
  - Polynomial: degree-13 Taylor on |r| ≤ ln2/2. The truncation error is below 5e-18
    relative.
  - Scaling: 2^n built from exponent bits, in two steps near the limits.
  - Overflow → +inf, underflow → 0 or subnormal, NaN propagates.
- **RoPE tables precomputed** into the state arena at allocation, `ctx × head_size/2`
  each for cos and sin, so no per-token transcendental cost.
  - Each entry follows run.c's *float* steps: `e = (float)hd/(float)hs`, `p = powf`
    (computed as `exp(e·ln 10000)` in double, then rounded), `freq = 1.0f/p`,
    `val = (float)pos·freq`.
  - `cos`/`sin` are evaluated in double: 3-part Cody–Waite reduction by π/2, then
    degree-17/18 Taylor polynomials on |r| ≤ π/4, rounded to float.
  - Precondition |val| < 2^20, guaranteed by a new limit **ctx ≤ 2^20** (E_CTX beyond).
    That exceeds every legacy llama2.c model (Llama-2's seq_len is 4096).
  - The legacy `freq_cis` tables in the file are **not** used. run.c ignores them, so
    their contents are not trusted.
- **KV-cache layout** is `[layer][ctx][kv_dim]`. It is run.c's layout with seq_len → ctx.
- **New status codes:** `LLM_E_TOKEN` (token ≥ vocab) and `LLM_E_POS` (pos ≥ ctx).
  `llm_forward` validates both before touching the state.

### Acceptance criteria and tests (new `make kernels`, part of `make test`)

1. **Operation-identical references (bit-exact).** For each kernel there is a C
   reference doing the same IEEE operations in the same order (`fmaf` for fused steps,
   `llm_expf` where exp is needed). Its output must be **bit-identical**, on random
   inputs and edge cases:
   - sizes 0/1/odd/tails, and the stories15M shapes
   - zeros, large magnitudes, ±inf where meaningful
   - output aliasing (`rmsnorm(x, x, …)`)
2. **Differential vs pinned run.c**, with justified tolerances:
   - matmul: |Δᵢ| ≤ 2·n·u·Σⱼ|wᵢⱼxⱼ| (u = 2⁻²⁴), the standard worst-case bound for two
     sequential float dot products
   - other kernels: the corresponding per-element bounds, written down in the test
   - max ulp and abs/rel differences are reported
3. **Math functions vs glibc (dev-only):**
   - `llm_expf`: ≤ 1 ulp over a dense sweep of the float range and every special value
   - `llm_exp`: ≤ 2 ulp
   - `llm_sincos`: ≤ 2⁻⁵⁰ absolute on |x| < 2^20
   - every sweep fails on unexpected non-finite results
   - RoPE tables (revised after review M02-01), phase-aware absolute bounds:
     - accuracy against a binary128 oracle: ≤ 2⁻²⁵ + |angle|·2⁻⁴⁵
     - compatibility with run.c's float formula: ≤ 12·2⁻²⁴·|angle| + 2⁻²²
     - shapes: stories15M, the review's head_size-150 checkpoint, and larger shapes up
       to the 2^20 angle limit
4. **Attention:**
   - MHA, GQA (kv_mul 2 and 4) and MQA
   - pos 0 and pos = ctx−1
   - **causal masking:** NaN poisoned into cache rows after `pos` must not affect the
     output
5. **Forward pass** on stories15M and the synthetic GQA-unshared and MQA-shared
   models. At every position, asm, run.c and a double-precision C oracle are compared
   on logits, every layer's K/V cache rows, and the final-layer attention weights.
   Criterion (revised after review M02-02), checked **locally** for each position's
   logits, each (position, layer) K and V row, and each (position, head) attention row:
   - all values finite on every side
   - asm error ≤ 2 × run.c's error + 2⁻¹⁶·max|value|
   - the argmax matches run.c

   Aggregates are for reporting only. Negative controls prove the comparator rejects
   NaN/Inf and a masked local failure.
6. **Greedy decoding** (harness-driven: run.c tokenizer + asm forward + argmax),
   64 steps from "Once upon a time". The token sequence must equal run.c's on AArch64,
   and is also compared with the committed x86-64 fixture.
7. ABI probe on every call; mutation test extended to the new kernels; `make test` and
   `make isa` stay green.

## Milestone 3 — Tokenizer & generation (Phase 5) (DONE — Codex APPROVED at `d20f00f`, round 2)

### Scope

After this milestone the production binary generates text on its own, matching run.c's
`generate` mode. Chat mode and the detailed benchmark mode (Milestone 6) are out of
scope. The binary does print run.c's `achieved tok/s` line on stderr.

| Module | Responsibility | Mirrors run.c |
| --- | --- | --- |
| `tokenizer.s` | Load `tokenizer.bin`; sorted-vocabulary binary-search lookup; BPE `encode`; `decode`; printable-piece filter | `build_tokenizer`, `str_lookup`, `encode`, `decode`, `safe_printf` |
| `sampler.s` | xorshift* PRNG; argmax; temperature + softmax; multinomial; top-p; top-k (extension) | `random_u32`, `random_f32`, `sample_argmax`, `sample_mult`, `sample_topp`, `sample` |
| `generate.s` | The generation loop, timing, output | `generate` |
| `main.s` | New CLI | `main`, `error_usage` |
| `str.s` | `llm_parse_f32` (decimal → float) | `atof` for plain decimals |
| `sys.s` | `clock_gettime` | — |

### Design decisions

**Tokenizer file.** The file is `int32 max_token_length`, then per token: `f32 score`,
`int32 len`, `len` bytes. It is mapped read-only, like the model. The loader rejects a
file (status code plus message) when:
- `max_token_length` is outside 1..65535
- any `len` is outside 0..max_token_length, or a record runs past the end of the file
- there is trailing data after `vocab_size` records (stricter than run.c, for the same
  reason as the model loader)
- a token contains a NUL byte (C-string semantics would diverge)
- two tokens have the same string (run.c's `bsearch` result would be ambiguous). This
  is detected for free after sorting.

The stories tokenizer passes every check.

**Lookup.** Token ids are sorted by unsigned-byte lexicographic order with heapsort; for
NUL-free strings this is `strcmp` order. Lookup is a binary search over that order.

**Encode** follows run.c exactly:
- BOS if requested
- the dummy-prefix `" "` token if the text is non-empty
- UTF-8 grouping: a leading byte starts a new group, continuation bytes are appended up
  to 4 bytes
- lookup of each group, falling back to one token per byte (`byte + 3`)
- then repeated best-score pair merges: strict `>`, first index wins, start at −1e10f
- EOS if requested

The token buffer holds `strlen(prompt) + 3` entries. Two divergences, both where
run.c's behaviour is undefined:
- When the vocabulary has no `" "` token and the prompt is non-empty, run.c pushes −1.
  We return an error instead.
- An id outside the vocabulary gives `LLM_E_TOKEN`. This covers a byte fallback in a
  vocabulary under 259 tokens, and BOS/EOS in a vocabulary of 2 or fewer. It was added
  during implementation after a synthetic-model crash.

**Decode** follows run.c: after BOS, strip a leading space. A piece beginning `<0x`
followed by one or two hex digits (sscanf `"<0x%02hhX>"` semantics) maps to that raw
byte. The printable filter skips empty pieces and lone bytes that are neither `isprint`
nor `isspace` in the C locale.

**Sampling** follows run.c, operation for operation in float:
- `temperature == 0` → argmax
- otherwise `logits[q] /= temperature`, then `llm_softmax`, then `coin = random_f32`
- `topp` outside (0,1) → `sample_mult`; otherwise `sample_topp`, using run.c's cutoff
  `(1−topp)/(n−1)`, sorted descending, cumulative `> topp`, `r = coin·cumulative`
- ties in probability are ordered by ascending token id; glibc `qsort` leaves tie
  order unspecified
- PRNG: run.c's xorshift* exactly. A seed of 0 or no seed means
  `CLOCK_REALTIME` seconds, mirroring `time(NULL)`.
- **Top-k** (an extension; run.c has none): keep the k most probable tokens, then apply
  top-p within them if 0 < topp < 1, then sample over the kept set.

**Generation loop** follows run.c `generate`:
- prompt tokens are forced
- generation stops at BOS
- each step writes its piece to stdout (unbuffered `write_all`); a final `"\n"` follows
- stderr gets `achieved tok/s: N`, with the timer started after the first step
- `steps`: 0 or more than ctx → ctx
- a prompt with more tokens than ctx → error. This is a policy choice: run.c is
  memory-safe there, because its loop stops at the clamped `steps`, but it silently
  stops partway through the prompt (corrected after review M03-03).
- every clock read is checked (review M03-01). A failed timer read suppresses the rate
  and prints a warning; a failed seed read is an error.

**CLI:**

```
arm-llm <model.bin> [-n steps] [-i prompt] [-t temp] [-p topp] [-k topk] [-s seed]
                    [-z tokenizer] [-c ctx] [--info]
```

- Defaults follow run.c: temperature 1.0, top-p 0.9, 256 steps, tokenizer
  `tokenizer.bin`, empty prompt.
- `--info` is the Milestone 1 summary mode: load, validate, print the summary, exit.
- Floats accept `digits[.digits]` (or `.digits`) only, converted as `atof` does for
  those forms (decimal → double → float). Negative numbers and top-p > 1 are usage
  errors; run.c silently clamps them.
- Error messages become generic, `arm-llm: error: <model|tokenizer>: <reason>…`, so
  both files share one message table.

### Acceptance criteria and tests

1. **Tokenizer vs run.c** (harness `tok_test.c`):
   - every token's bytes and score equal run.c's
   - lookup of every vocabulary string returns its id; non-vocabulary strings return −1,
     matching run.c's `str_lookup`
   - `encode` token sequences identical to run.c's for: a fixed corpus (ASCII,
     punctuation, the fixture prompt, multi-byte UTF-8 up to 4 bytes, emoji), random
     printable strings, random bytes including invalid UTF-8, empty text, and every BOS
     and EOS combination
   - `decode` and the printable filter identical to run.c's for every token after BOS
     and after another token
   - a malformed-tokenizer corpus is rejected with the right status
2. **Sampler vs run.c:**
   - PRNG `u32`/`f32` streams bit-identical for 10⁶ draws
   - `sample_mult` and `sample_topp` choose the same index on random probability
     vectors and coins, with ties measured and reported separately
   - the temperature path bit-identical to an operation-identical C reference
   - top-k checked against a C reference implementation of the documented semantics
3. **End-to-end, production binary under QEMU:**
   - `-t 0 -n 64 -i "Once upon a time"` produces stdout **byte-identical to the
     committed fixture**. This is the milestone's acceptance gate.
   - sampled runs (several seeds, temperatures and top-p values) match the pinned
     run.c built for AArch64 and run under the same QEMU
   - non-ASCII and empty prompts, `-n 0`, and steps clamping all work
   - prompt-too-long, tokenizer errors and malformed flags each give the right
     message and exit status, with no signals
4. ABI probe on every harness call into asm; `make isa` clean; the mutation test is
   extended to the tokenizer and sampler; all earlier suites stay green.

## Milestone 4 — Syscalls & error handling hardening (Phase 6) (DONE — Codex APPROVED in round 2 at `3a5e8c8`)

### Starting point (audit of the Milestone 3 code)

Already in place, with tests:
- direct `svc #0` wrappers for openat/close/write/fstat/mmap/munmap/clock_gettime/
  exit_group
- negative-return checks at every call site
- EINTR retry on openat, fstat and write
- partial writes resumed at the correct offset
- zero-progress writes reported as `-EIO`
- fds closed exactly once
- O_NONBLOCK|O_NOCTTY opens, so FIFOs and ttys cannot hang the loader
- clock failures checked (M03-01)
- stdout used only for text, stderr only for diagnostics
- no privileged syscall

Gaps found:

| # | Gap | Effect today |
| --- | --- | --- |
| G1 | SIGPIPE has its default action | `arm-llm … \| head` is killed by the signal (status 141) with no message |
| G2 | `EAGAIN` from write is a hard error | a non-blocking stdout (a parent's `O_NONBLOCK` on a shared pipe or tty) fails as soon as it is full |
| G3 | SIGBUS has its default action | if the model or tokenizer file is truncated while mapped, the process dies with no message |
| G4 | `errno=` is printed whenever `llm_last_errno` ≠ 0 | a stale errno could be attached to a non-syscall error |
| G5 | no committed mapping-ownership test (review M03-04) | a leaked or mismatched unmap would go unnoticed |
| G6 | each allocation/open failure point is tested in isolation | no sweep fails every mmap and open in turn across the whole pipeline |

### Design decisions

1. **New module `signal.s`, `llm_signals_init()`**, called first in `_start`.
   - It uses `rt_sigaction` (134).
   - **SIGPIPE → SIG_IGN.** A closed reader then shows up as `EPIPE`. That gives the
     existing `LLM_E_WRITE` path: `cannot write generated text to stdout (errno=32)`,
     exit 1. The mandate requires a message and a non-zero exit for every recoverable
     failure, so this is preferred to the quiet "killed by SIGPIPE" convention.
   - **SIGBUS → a handler.** It writes the fixed text `arm-llm: error: bus error
     (SIGBUS): a mapped model or tokenizer file was truncated or became unreadable
     while in use` to fd 2, then calls `exit_group(1)`. The handler only does a raw
     `write` and `exit_group`, so it is async-signal-safe, and it never returns, so no
     restorer is needed. MAP_PRIVATE does not protect against this: pages not yet
     copied still come from the file.
   - **SIGBUS is then unblocked** (review M04-01) with `rt_sigprocmask` (135),
     `SIG_UNBLOCK` of the SIGBUS bit alone. A handler does not change the mask, a
     launcher can pass a blocked SIGBUS through exec, and a fault-generated SIGBUS
     while blocked is undefined behaviour.
   - Every other disposition and mask bit is inherited unchanged (review M04-02).
   - If `rt_sigaction` or `rt_sigprocmask` fails, which is not expected with constant
     arguments, the new `LLM_E_SIGNAL` (26) is reported with errno, exit 1.
2. **`llm_write_all` waits on `EAGAIN`** with `ppoll` (73), `{fd, POLLOUT}`, no timeout.
   - EINTR from `ppoll` is retried.
   - A `ppoll` error is returned as its `-errno`.
   - After `ppoll` returns, the write is retried, so POLLERR/POLLHUP surface as the
     write's own error (EPIPE, EBADF). The wait blocks rather than spins.
3. **errno is printed only for statuses that come from a syscall:** OPEN, FSTAT,
   MMAP, NOMEM, WRITE, CLOCK, SIGNAL. It is printed only when it is non-zero; NOMEM
   can also come from a size of 0 with no syscall. The set is the bitmask
   `LLM_ERRNO_STATUSES` in `defs.inc`.
   - This is defensive. The audit found no current path where a stale errno reaches a
     non-syscall error, so the "errno printed for every status" mutant would be
     equivalent and is not registered, and there is no CLI case for it.
4. **No new retries elsewhere.**
   - `close` is not retried: on Linux the fd is released even on EINTR.
   - `munmap` and `close` failures during cleanup cannot be acted on, and are
     documented as ignored.
   - `mmap` and `clock_gettime` do not return EINTR.
5. **Documentation.** ARCHITECTURE.md gets a syscall inventory: each syscall, its call
   sites, how each error is handled, and the retry policy. It also gets the exit-status
   table (0 / 1 runtime / 2 usage; no signal deaths for the cases above).

### Acceptance criteria and tests

1. **Signals** (`tests/harness/own_test.c`, new; real `sys.o`). Each case runs in a
   forked child:
   - After `llm_signals_init`, SIGPIPE is ignored and SIGBUS has the handler (checked
     with `sigaction` queries).
   - A file mapped with `llm_map_file`, then truncated with `ftruncate`, makes the
     child exit with status 1, with the exact SIGBUS message on stderr and no core or
     signal status.
   - (M04-01) The same holds when SIGBUS was blocked before `llm_signals_init`; a
     child still running after 10 s is killed and fails the check.
   - (M04-01/02) Starting with SIGBUS and SIGUSR1 blocked and SIGINT ignored, init
     leaves SIGBUS unblocked, SIGUSR1 blocked and SIGINT ignored, through exactly one
     `rt_sigprocmask(SIG_UNBLOCK, {SIGBUS}, NULL, 8)`.
   - Each of the three policy syscalls failed in turn gives `LLM_E_SIGNAL` with that
     errno and stops there.
2. **EAGAIN** (`fault_test.c`):
   - scripted `-EAGAIN` followed by a ready `ppoll`: all bytes delivered, in order
   - EINTR from `ppoll` retried
   - a `ppoll` error returned
   - EAGAIN mixed with partial writes and EINTR
   - a real-kernel case: 256 KiB written to a non-blocking pipe that a child drains
     after a delay. Every byte arrives intact, and at least one real `EAGAIN` is
     observed.
3. **Ownership** (review M03-04; `own_test.c`). `--wrap` on `sys_mmap`, `sys_munmap`,
   `sys_openat` and `sys_close` keeps a table of live mappings and fds.
   - Every `munmap` must match a live `(addr, len)` exactly, and every close a live fd.
   - After each API pair (model open/close, tokenizer load/free, state alloc/free,
     sampler init/free, generate) the live table is back to its starting state. This
     is checked on success and on every failure in the model and tokenizer manifests,
     plus `LLM_E_PROMPT`, `LLM_E_TOKEN`, `LLM_E_WRITE` and the clock failures.
4. **Failure sweep** (`own_test.c`). The full CLI pipeline (open, state, tokenizer,
   sampler, generate, free) runs once healthy to count its mmap and openat calls.
   Then it reruns with the Nth call failing (`-ENOMEM` for mmap, `-EACCES` for openat)
   for every N. Each run must:
   - return the error status of the stage that failed, with that errno
   - not crash
   - end with an empty live table
5. **CLI:**
   - stdout to `/dev/full` → `errno=28`, exit 1
   - stdout a pipe whose reader is already closed → `errno=32`, exit 1, not a signal
     death
   - stderr closed and an error → exit 1, no signal
   - stdout and stderr both closed → exit 1
6. **Mutants (13):**
   - SIGPIPE left at its default
   - SIGBUS handler not installed
   - SIGBUS handler exits 0
   - the signal policy never installed
   - EAGAIN treated as an error
   - `ppoll` EINTR not retried
   - `ppoll` error ignored
   - leaks: generation prompt arena (Codex's M03-04 NOP), `tok_free` mapping, failed
     `tok_load` mapping, `model_close` mapping, `sampler_free` arena
   - an arena unmapped with the used length instead of the mapped length
   - round 2 (review M04-01), 5 more: the inherited SIGBUS block not cleared;
     `SIG_SETMASK` instead of `SIG_UNBLOCK`; the wrong sigset bit; an
     `rt_sigprocmask` failure ignored; a first `rt_sigaction` failure ignored
7. ABI probe on every harness call; `make isa` clean; all earlier suites green; no
   change to generated text (the greedy fixture is byte-identical).
8. **Hardware correction (2026-11-30).** The target is the Pi 3 Model A+ with 512 MB,
   so the `make rss` gate drops from 256 MiB to **128 MiB**. That is the only test
   change: the current peak is 70.5 MiB, including about 8 MiB of QEMU.

Out of scope: multithreading, chat mode, NEON, and handlers for SIGSEGV and other
program-bug signals. Those are left as inherited (the defaults from a normal shell),
so that bugs stay loud.

## Milestone 5 — Cortex-A53 NEON optimization (Phase 7) (DONE — Codex APPROVED in round 3 at `f1387f1`)

**Outcome** (details in PROGRESS.md):
- **Step 0:** `matmul` was latency-bound (one `fmadd` chain); the roofline showed
  headroom.
- **Step 1:** the scaffolding is in place: scalar-reference build, criteria against the
  scalar engine, guard pages, 256-position run.
- **Step 2:** AdvSIMD `matmul`, A=2, U=2, R=1, no prefetch. 14 further variants were
  measured and dropped.
- **Step 3:** AdvSIMD attention, dropped. It measured +1.89 % on the capped workload
  and **+2.37 % on the full 255-position workload** (round 2).
- **Step 4:** nothing reached its screen.
- **Step 5:** on the Pi, **2.16×** at 64 tokens and **2.04× over all 255 positions**,
  with output byte-identical to Milestone 4.
- **Plan deviations:**
  - The step-3 keep rule (decide on 255-token runs) was written into this section
    before that A/B was run. Round 1's "255-token" workload stopped at BOS after 222
    positions, so it did not meet "every position 0..254" (review M05-04). Round 2
    reran the decision and the final comparison on a workload verified to execute all
    255 positions.
  - The cool-down ran at 48 °C, not 45 °C (review M05-07).

Goal: make generation on the Raspberry Pi 3 Model A+ faster with AdvSIMD (NEON),
keeping only the changes that measurably help on the board, with no loss of
correctness. Today (Milestone 4, one unrepeated run, indicative only): 15.8 tok/s.

### Starting point

- Per generated token the forward pass streams all the weights once: about 58 MiB for
  stories15M. At 15.8 tok/s that is about 0.96 GB/s, so the scalar kernels may already
  be near the memory-bandwidth limit, or far from it. **Nobody knows yet; step 0
  measures it** before any kernel is written.
- `llm_matmul` is a scalar `ldr`/`fmadd` loop with one accumulator. It is almost all
  of the arithmetic and all of the weight traffic. The other kernels
  (`attention`, `softmax`, `swiglu`, `rmsnorm`, `rope`, `add`) touch far less data.
- Every kernel today matches run.c's accumulation order exactly, so logits are
  bit-identical to the reference. **NEON reorders the sums (4 lanes and several
  accumulators), so this property is lost for the kernels that are vectorised.** That
  is a deliberate trade and needs a new oracle strategy (decision 1).
- The A53 NEON datapath is 64 bits wide, so a 128-bit operation takes two cycles. The
  gain from vectorising may therefore be below 4×, and the load/FMA balance matters.
  These are expectations to test, not facts to rely on.

### Design decisions

1. **Two test builds, so no regression coverage is lost.**
   - **Scalar-reference build (test-only).** The current scalar kernels are kept as
     `tests/oracle/scalar_kernels.s`, assembled with their **original symbol names**
     into separate test binaries only: `kernel_test_scalar` (the whole Milestone 2
     suite, unchanged, including its bit-identity checks against run.c, logits and KV
     cache) and a scalar CLI build (`build/test/arm-llm-scalar`). They are never
     linked into the production executable. They keep proving that the pipeline
     around the kernels still matches the pinned reference exactly.
   - **Production build.** `kernel_test` links the real (NEON) kernels. Its
     operation-order assertions that no longer hold are replaced as described below;
     the numerical, integration, ABI, malformed-input and failure-path checks stay.
2. **Numerical criteria, fixed before any kernel is written.**
   - *Kernel level:* each vectorised kernel has an *operation-matched C oracle*
     (test-only) that follows its exact order (lane-wise `fmaf`, the same accumulator
     count, the same final combine order). The assembly must match it **bit for bit**
     at every size.
   - *Against the scalar kernel:* the dot-product bound is derived from the sum
     length (a few `n · 2^-24` relative to `Σ|w·x|`) and applies to identical inputs
     only. It does not bound what is propagated through normalisation, attention and
     later layers, so it is not used for the forward pass.
   - *Forward pass:* the **existing Milestone 2 acceptance rule is reused unchanged**
     (`err_ok` in `tests/harness/kernel_test.c`), with the NEON engine in the place
     of the "asm" result and the **scalar engine** in the place of run.c:
     for one tensor at one position, every value finite on all three sides
     (NEON, scalar, double reference), and
     `e_neon <= 2 * e_scalar + 2^-16 * max|double|`, where each error is the
     maximum absolute difference from the double-precision reference over that
     tensor. The floor is additive, relative to the tensor's own maximum, and is zero
     where the true values are all zero, so zeros and subnormals need no special
     case. It is applied separately to the logits, to each layer's K row and V row,
     and to each head's attention row, never pooled across positions or layers.
     Step 1 records the scalar engine's errors first, so the margins are known
     before any kernel changes.
   - *Greedy decoding:* for identical token histories (teacher-forced from the
     scalar output) over the 64 fixture positions plus a larger prompt set (at least
     256 positions), the NEON argmax must equal the scalar argmax. A difference is
     accepted only if the scalar winner A and the **NEON-chosen token** C are
     indistinguishable against the double reference:
     `|double_logit[A] - double_logit[C]| <= e_scalar + e_neon`, using that
     position's measured logit-vector errors. A small gap between A and some other
     token B does not excuse choosing C. The forward-pass rule above stays
     mandatory regardless.
   - *Fixture:* **`tests/fixtures/reference/greedy_stdout.txt` stays as it is.** It is
     pinned to run.c, `make fixture` regenerates it from the reference and requires
     an exact match, and the scalar CLI build must still reproduce it. If the NEON
     CLI's free-running output differs from it, a **separate**
     `tests/fixtures/neon/greedy_stdout.txt` is added, with provenance (the
     candidate SHA, the tool, the divergence position, the logit margins), and the
     production CLI test compares against that file. Each such step is called out
     for the reviewer; nothing is re-recorded silently.
3. **Interfaces do not change.** `llm_matmul(xout, x, w, n, d)` and the others keep
   their signatures. No alignment or multiple-of-4 requirement is added: weights are
   mapped from the file at only 4-byte alignment, and repacking them would cost RSS
   (limit 128 MiB). Unaligned `ldr q` is legal on AArch64 normal memory; every kernel
   gets a scalar tail for the sizes that are not a multiple of the vector width.
4. **Only changes the Pi shows to help are kept.** Each candidate is a separate commit,
   built as an A/B pair against the kernel before it.
   - Keep rule: median end-to-end generation speed improves by **≥ 3 %**, at least
     8 of 10 interleaved A/B pairs favour the candidate, and no accuracy bound is
     exceeded.
   - Anything else is dropped. The numbers and the reason go in PROGRESS.md, but the
     code is not kept in production.
   - QEMU decides correctness only, never speed.
5. **Order of work follows the profile, not a guess.** The expected order, to be
   confirmed or reordered by step 0:
   1. `llm_matmul`: lane accumulators, loop unrolling, rows processed together so the
      `x` loads are shared, and software prefetch distance. Each of these is its own
      measured variant.
   2. `llm_attention` dot product and weighted sum (cheap to vectorise; the work grows
      with the position, so measure at positions 0, 128 and 255).
   3. `llm_rmsnorm`, `llm_add`, `llm_rope`, `llm_swiglu`: attempted only if the profile
      gives the kernel **at least 6 % of the time**. Removing a kernel's whole cost
      at 3 % of the time would give only about 3 %, so a realistic 2× on it needs
      about 6 % just to reach the 3 % keep threshold. Below that, it is not worth the
      added review surface.
   4. Vectorised `expf`: **out of scope** unless the profile shows softmax/swiglu at
      above 10 %. A polynomial `expf` changes the numerics more than reordering a sum
      does, and would need its own error analysis.
6. **Register and ABI rules.** AAPCS64 keeps the low 64 bits of `v8`–`v15` callee-saved.
   Kernels either avoid them or save and restore `d8`–`d15`. The ABI probe already
   checks this on every call from the harness.
7. **ISA.** Only ARMv8.0 AdvSIMD forms. `make isa` already allows NEON and forbids
   SDOT/UDOT, SVE, SME, I8MM, crypto and the later FP16/BF16 forms. It gets new
   self-test cases that prove the forbidden look-alikes (for example `fmlal`, `bfdot`,
   `sdot` by element) are still rejected while the NEON forms the kernels use pass.
8. **No change** to the model format, the tokenizer, the sampler, memory use or the
   CLI. Multi-core and INT8 stay out of scope.

### Steps

**Step 0: baseline on the board (no kernel changes).**
- *Session setup, recorded with every result:*
  - the governor set to `performance`, and set back to `ondemand` after the session
  - clock, temperature and `get_throttled` before and after each run
  - a cool-down to below 45 °C between runs. **As run (deviation, review M05-07):**
    48 °C, at most 180 s. The bare board idles at about 45 °C, so a 45 °C target made
    every wait run to its limit. Every run still records its temperature, clock and
    `get_throttled`; all stayed at 1.4 GHz with 0x0, at or below 53.2 °C.
  - `gpu_mem=16` (already set)
  - nothing else running, and the network idle
  - runs with a clock change or `get_throttled` ≠ 0x0 are flagged and excluded
- *Roofline (diagnostic only):* a small test-only NEON streaming-read program, run on
  the board, gives the bandwidth that one simple loop reaches, with and without
  `prfm`. It is an indication of the headroom, not an absolute ceiling: a different
  access pattern can do better, and the other kernels are independent of it.
- *Profile:* the debug build with symbols under `perf record`/`perf stat`, or
  per-kernel counters if the PMU is not usable. Output: the share of time in
  `llm_matmul`, `llm_attention` and the rest, at positions 0, 128 and 255.
- *Variance:* the same binary run 10 times, to know the noise floor before any
  A/B comparison is believed.
- Commit the scripts (`tools/pi_bench.sh`, a deploy helper) and the raw logs under
  `bench/m5/`. There is **no automatic stop**: if the roofline suggests `matmul` is
  already bandwidth-bound, the plan narrows to what the A/B runs show can still
  help (prefetching, memory-access order, the other kernels), and the finding is
  reported to the user before more kernels are written.

**Step 1: test scaffolding, before any kernel changes.**
- Create the scalar-reference build (decision 1): the existing kernels as the
  test-only object with their original names, `kernel_test_scalar`, and the scalar CLI
  build. Prove that the whole Milestone 2 suite and the CLI fixture test pass
  against it, unchanged, so nothing is lost when the production kernels change.
- Measure the scalar engine's own error against the double reference (decision 2) and
  write the resulting bounds into the tests.
- Add the operation-matched C oracle for each vectorised kernel as it is written.
- Extend the kernel tests: every size 0..70 and every residue modulo 16, large `n`,
  all four 4-byte alignment offsets (0, 4, 8, 12) at both ends, aliasing where the
  kernel allows it (`rmsnorm` with `o == x`), NaN/Inf/denormal inputs, and
  cancellation-heavy data.
- **Overread detection.** Padding and sentinels cannot see a load past the end of a
  buffer when the neighbouring memory is readable. Inputs and outputs are placed
  with their **end flush against a `PROT_NONE` guard page**, in a child process whose
  fault is caught. With the end fixed at a page boundary, the buffer's length
  decides where it starts, so the sweep runs over lengths, which gives every tail
  size and every alignment residue (0, 4, 8, 12) at the protected end. A second
  placement puts the buffer's **start** just after a guard page, to catch reads
  before it. Zero dimensions and row-block remainders are included. Alignment of
  the unprotected side is covered by the separate ordinary alignment sweep. A mutant
  that reads one vector too far must fail it.

**Step 2: `llm_matmul` variants**, one commit each, each built, tested and measured:
accumulators (1, 2, 4 quad registers) → unroll (16/32 floats per iteration) → rows
processed together (2 or 4) → prefetch distance (none, 128, 256, 512 bytes ahead).
The best passing variant becomes the baseline for the next. Rejected variants are
recorded with their numbers.

**Step 3: attention.** The dot product and the weighted value sum, with the same A/B
rule, at the three positions.
- *Rule fixed before measuring (2026-11-30).* Attention's cost grows with the position,
  so the A/B uses **255-token generations** (every position 0..254). The keep rule
  is applied there. The 64-token workload is run too, and its median must not drop
  by more than 0.5 %, the measured noise.
- *Numerics.*
  - The score dot product uses the matmul order with A = 2, so its exact model is
    `neon_matmul(…, n = head_size, d = 1, A = 2)`.
  - The weighted value sum is vectorised across elements i. Each element still
    accumulates over t in order with one fused multiply-add, so it stays
    **bit-identical to the scalar loop**.

**Step 4: the small kernels**, only those that the profile and the keep rule justify.

**Step 5: integration.** Full `make test` on the final set, the mutation test extended
to the NEON kernels, the greedy fixture, native checks on the Pi, and the final
before/after table (same session, interleaved, 10+ runs, with the clock and
temperature of each).

### Acceptance criteria

1. Every kept kernel is bit-identical to its operation-matched oracle at all tested
   sizes, passes the guard-page overread tests, and meets the forward-pass criteria
   of decision 2 (error ≤ 2× the scalar engine's against the double reference, and
   argmax equal on identical histories except for explained near-ties).
2. The scalar-reference build still reproduces the pinned reference fixture exactly. The
   production CLI reproduces it too, in QEMU **and on the Pi**, or the separate NEON
   fixture of decision 2 exists with its provenance and has been called out to the
   reviewer. The pinned fixture is never overwritten.
3. `make isa` clean, with the new self-test cases. The production executable is still
   entirely handwritten assembly, static, with no undefined symbols.
4. The ABI probe finds no violation on any call. Native peak RSS stays ≤ 128 MiB
   (measured on the Pi now that `/usr/bin/time` is installed).
5. Each kept change satisfies the keep rule, with raw logs committed. The final
   report states the end-to-end before/after on the board, with the clock,
   temperature and throttle state, and it does not claim anything that was measured
   only under QEMU.
6. The mutation test covers the new kernels: wrong tail length, an accumulator dropped
   from the final combine, a wrong combine order, an off-by-one in unrolling, a
   clobbered callee-saved register, and a wrong row stride. All are killed by
   assertions.
7. All earlier suites stay green, and `kernel_test_scalar` and the scalar CLI build
   stay in `make test`.
8. Add to the mutants: a read one vector past the end (caught by the guard page).

### Risks

- **Bandwidth-bound:** the biggest risk, and the reason step 0 comes first.
- **Noise:** thermal throttling and under-voltage corrupt timings, so every run records
  them and flagged runs are excluded.
- **A fixture change** from reordered sums: handled by decision 1, never by silently
  re-recording.
- **A53 scheduling** differs from what generic guides assume; the in-order
  dual-issue pipeline needs measuring, which is why each variant is separate.
- **Hardware dependence:** the board must stay reachable (hotspot or home Wi-Fi) during
  step 0 and the A/B runs. Pausing is fine; nothing is lost.

## Milestone 6 — Benchmarking (Phase 8) (DONE — Codex APPROVED in round 2 at `1a33c69`)

Goal: a reproducible, honest benchmark of the engine on the Raspberry Pi 3 Model A+,
against the pinned C reference, with every number traceable to a raw record. This is a
**measurement milestone: no production source changes.** The approved Milestone 5
executable (`4dfcd6d5…`) is the one benchmarked.

### What is compared

Four single-threaded executables, all static AArch64, all run on the same board in the
same session:

| Label | What it is | How it is built |
| --- | --- | --- |
| `c-acc` | run.c, accuracy build | the existing `REF_A64` recipe: the pinned blob, `-O2 -mcpu=cortex-a53 -static`, default FP contraction. This is the build the pinned fixture matches |
| `c-fast` | run.c, performance build | the same blob, `-Ofast -mcpu=cortex-a53 -static` (llama2.c's own `runfast` recipe plus the CPU flag). GCC may vectorise and reorder sums; its output is recorded, not required to match |
| `asm-scalar` | this engine, frozen scalar kernels | `make scalar`'s `build/test/arm-llm-scalar` (Milestone 4 kernels, current pipeline) |
| `asm-neon` | this engine, production | `build/arm-llm`, which must hash to `4dfcd6d5…` |

The C builds use the same cross compiler (GCC 13.3, WSL) and are never linked into the
production executable. Their flags, compiler version and SHA-256 are recorded.
**Out of scope:** OpenMP or any multi-threaded run. The engine is single-threaded, so
a 4-thread C row would not be a like-for-like comparison; multicore is its own later
milestone.

### Workloads

All greedy (`-t 0`), fixed prompt files, explicit `-n`, model and tokenizer SHA-256
verified on the board before the session.

| Name | Prompt | `-n` | Purpose |
| --- | --- | --- | --- |
| W1 short | "Once upon a time" | 64 | the fixture workload |
| W2 full | "Lily and Tom went to the big forest" | 255 | certified to run all 255 positions (Milestone 5) |
| W3 long prompt | a committed TinyStories-style prompt of about 120 tokens (`bench/m6/prompts/w3.txt`, 506 bytes, 129 prompt tokens including BOS; review M06-07 corrected the file name) | 255 | separates prompt processing from generation at deep positions |

Sampling is not benchmarked separately: it is under 1 % of the time (Milestone 5
profile), and greedy keeps the token sequences identical across builds, so the work is
the same. Each build's executed position count N is measured, never assumed: the
engine counter (`count_engine_calls.sh`) for the assembly builds, and the traced run.c
below for the C builds.

**Comparable runs only (Codex plan review).** Attention cost grows with the position,
so a run that stops at BOS early has skipped the most expensive work, and dividing by
N does not fix that. A speed ratio between two builds is reported **only when they
executed the same positions** (same N on that workload). If `c-fast` diverges and its
N differs, its own end-to-end result and N are reported as observed, with no ratio
against the others; a separately labelled **common-prefix** comparison (positions
0..min(N)−1, from the traced per-forward times) is given instead.

### Metrics and how each is obtained

Headline numbers come from the **unmodified** executables; the breakdown comes from
**test-only traced builds**, checked against the unmodified ones.

- **From every timing run (unmodified binary under `/usr/bin/time -v`):** wall time,
  the engine's own `achieved tok/s` (same definition in both engines: positions after
  the first, timed from the end of the first step), peak RSS, minor and major page
  faults, user and system CPU time, % CPU, context switches. Plus clock, temperature
  and `get_throttled` before and after.
- **Breakdown (traced builds):** CLOCK_MONOTONIC timestamps at program entry, before
  and after every forward call, and on return from every sampling call, written to
  stderr at exit.
  - Both engines run the same step: forward → (forced prompt token, or sample) → BOS
    check → decode → write. Sampling is called only at positions ≥ P−1, where P is
    the number of prompt tokens including BOS. So **P is the number of forward calls
    before the first sampling call**, observed directly in both engines rather than
    taken from the tokenizer; the summary also checks it against the reference
    tokenizer's count for the workload.
  - *Load* = entry → start of the first forward (mmap, tokenizer, state allocation).
    Both engines map the model lazily, so a cold page cache costs time in the first
    forwards, not in load; that is why time to first token is reported as well.
  - *Time to first token (TTFT)* = entry → **return of the first sampling call**:
    the first generated token has been chosen. Decoding and writing its piece
    (microseconds) are not included; that is stated with the result. The endpoint
    does not depend on whether the piece is printable. A run whose first sampled
    token is BOS has generated nothing, has no TTFT and is rejected by the summary
    (the three workloads are checked not to do this).
  - *Prompt rate* = P / (end of forward P−1 − start of forward 0).
  - *Generation rate* = (N − P) / (end of forward N−1 − end of forward P−1); it
    includes sampling, decoding and output between forwards.
  - *Per-position forward time* for the curve over positions 0..254.
  - How the traces are made:
    - `asm-*-trace`: the unchanged production (or scalar) objects linked with a new
      test-only `tests/bench/trace_forward.s` using `ld --wrap=llm_signals_init`
      (the first call in `main`), `--wrap=llm_forward`, `--wrap=llm_sample` and
      `--wrap=sys_exit_group`, as `count_forward.s` does. Fixed 256-entry buffers; a
      run with more calls sets an overflow flag that the summary rejects. Return
      values and arguments pass through untouched; callee-saved registers are
      preserved (checked by linking the numerical harness through it, as was done
      for the counter).
    - `c-*-trace`: a committed patch (`tests/bench/run_trace.patch`) applied to a copy
      of the pinned run.c blob in `build/`, never to the submodule. It adds the same
      timestamps at the start of `main`, around `forward()` and after `sample()` in
      `generate()`. The build checks that the patch applies to the exact pinned blob.
  - **Checks on the traces:** each traced build's stdout equals its unmodified build's
    on every workload (QEMU and Pi), and its median `achieved tok/s` is within 1 % of
    the unmodified median in the same session; if not, the overhead is reported next
    to the breakdown.
- **Counters (separate pass, warm only, 3 runs per build and workload):** `perf stat`
  with cycles, instructions (IPC), and the Cortex-A53 cache events the board's PMU
  driver exposes (L1D refill, L2D access/refill, bus access, by raw code where needed).
  Step 0 does not trust `perf list` alone: it runs `perf stat` with each planned group
  to confirm permission and that every event is actually counted. Groups are kept
  within the A53's six counters, so nothing is multiplexed, and the running
  percentage `perf` prints is kept; a group showing under 100 % is not reported as a
  count. Anything not available is stated as such. Counters are never mixed into the
  timing runs.
- **Static:** file size and `size` (text/data/bss) of each executable. The C builds
  include static glibc; that is stated, not hidden.
- **Accuracy:** on the board, `c-acc`, `asm-scalar` and `asm-neon` must reproduce the
  pinned fixture on W1 byte for byte. On W2 and W3 their outputs are compared with each
  other.
  - **Workload-specific replay (Codex plan review).** The existing long-context test
    covers a different prompt, and `argmax_equiv` depends on the exact history and
    position, so it cannot excuse a divergence on a new workload. Step 1 therefore
    extends `test_long_context` in `tests/harness/kernel_test.c` to replay **W2 and
    W3 themselves**: teacher-forced along the scalar engine's history over every
    executed position, with the per-tensor `err_ok` rule and the argmax rule
    (measured errors, double-reference logits) at every position. It runs in the
    full kernel suite for both the production and the scalar build.
  - A free-running difference between `asm-neon` and `asm-scalar` is accepted only
    if its **first** differing token is at a position where that replay recorded an
    explained near-tie on the identical common history; everything after it is
    reported as a consequence, not checked token by token. Any other difference
    fails.
  - Each build's board output must equal its own QEMU output on every workload
    (determinism across the two environments).
  - `c-fast`'s output hash and first divergence position against `c-acc` are
    recorded, not judged.

### Board protocol (as in Milestone 5, plus)

- Snapshot once per session (`bench/m6/env-<date>.txt`): `/proc/device-tree/model`,
  `uname -a`, `/etc/os-release`, `vcgencmd version` (firmware), `free -m`,
  `vcgencmd get_mem arm`/`gpu`, governor, `timedatectl` (clock synchronised), the
  cooling and power supply as stated by the user, `perf list`, and the SHA-256 of every
  binary, the model, the tokenizer and the prompt files.
- Governor `performance` for the session, restored afterwards; cool-down to below
  48 °C (at most 180 s) before every run, as in Milestone 5; clock, temperature and
  `get_throttled` before and after each run; a clock change or `get_throttled` ≠ 0x0
  flags the run. The network stays idle while a cell runs (the script runs on the
  board under `nohup`; the host only polls between cells).
- **Warm:** the model file is in the page cache. All four builds read the same
  `stories15M.bin`, so one untimed warm-up run at the start of each warm block warms
  it for everyone.
- **Cold:** `sync; echo 3 | sudo tee /proc/sys/vm/drop_caches` before each run.
  Cold runs measure the SD card too, so their spread is reported, and they are a
  separate table.
- **Order:** rounds; each round runs every build once per cell, with the starting
  build rotated each round (a 4×4 Latin-square order), so drift does not favour one
  build.
- **Counts:** 10 runs per (build, workload, cache state) for the unmodified binaries;
  5 per cell for the traced binaries (warm and cold, all three workloads). A cell
  needs at least 8 of 10 (or 4 of 5) unflagged runs, otherwise it is rerun. Results
  are median, min, max and spread; ratios are of medians. No keep/drop rule: nothing
  is being decided, only measured.
- Data is written per cell, so a lost connection or reboot loses at most one cell,
  which is rerun.

### Tooling (dev-only, held to the round-2 standard)

Milestone 5's helper-script findings (M05-08 … M05-11) set the bar for this tooling
from the start:
- `tools/pi_m6_bench.sh` (runs on the board), `tools/pi_m6_run.sh` (host launcher:
  scp of binaries, prompts and the board script; one cell or a full schedule),
  `tools/m6_summary.py` (validation and tables), Makefile target `bench-bins` (builds
  and hashes all four plus the traced builds into `build/bench/m6/`).
- Every step's status is checked; no status-hiding pipelines; prompts travel as files
  and are read with `read -r -d ''`; every value placed in a remote command is
  validated against `[A-Za-z0-9._-]+` before any remote action.
- `m6_summary.py` refuses incomplete or malformed data (missing runs, duplicate run
  numbers, non-numeric fields, NA rates, unknown labels, mismatched stdout hashes within
  a build and workload, trace overflow, P mismatch between builds) and has a
  `--self-test` with a control for each refusal.
- `tools/check_pi_m6.sh`: the launcher and board script against a fake board (fake
  `ssh`/`scp`/`vcgencmd`/`sudo`/`perf`/`time`, fake engines), proving status
  propagation, hostile prompts arriving byte for byte, label validation before any
  remote call, and a `--mutants` mode with planted defects that must be caught.
- All of these run in `make devtools`, so `make test` covers them.

### Steps

**Step 0: board snapshot and dry run.** Environment snapshot, `perf list`, passwordless
`sudo` for `drop_caches` confirmed, model/tokenizer hashes on the board. Nothing is
timed.

**Step 1: tooling and builds (WSL/QEMU only).** `bench-bins`, the two trace
mechanisms, the long prompt (token count measured with the reference), the scripts,
the summary tool and the fake-board checks, and the W2/W3 replay in the kernel suite.
Under QEMU: every build runs every workload; position counts measured; no workload's
first sampled token is BOS; traced stdout equals unmodified stdout and the traced P
equals the tokenizer's; the numerical harness linked through the trace wrapper
passes with the ABI probe; `make test` passes. Commit.

**Step 2: pilot on the board.** 2 runs per cell, to check the plumbing and estimate the
session length. Not reported as results; kept under `bench/m6/pilot/`.

**Step 3: the benchmark.** Timing pass (warm, then cold), traced pass, counter pass.
Raw CSVs, traces, `perf stat` output and `time -v` output under `bench/m6/`.

**Step 4: report.** `bench/m6/summary.txt` from `m6_summary.py`; PROGRESS.md gets the
results tables (warm, cold, breakdown, counters, sizes, accuracy) with the board state
and every limitation; README.md gets a short results table pointing to it. Then the
candidate commit and the review request.

### Acceptance criteria

1. All four executables (plus traced builds) are rebuilt reproducibly by `make
   bench-bins`, with flags, compiler and SHA-256 recorded; `asm-neon` is `4dfcd6d5…`.
   No production source changes; `make isa` and the production scan still pass.
2. On the board, `c-acc`, `asm-scalar` and `asm-neon` reproduce the pinned fixture on
   W1; every build's board output equals its QEMU output; on W2/W3 the outputs agree,
   or the first divergence is explained by the workload-specific replay; the replay
   passes in the production and scalar kernel suites; `c-fast` divergence recorded.
   Speed ratios appear only between runs that executed the same positions.
3. Every reported number comes from a Pi run with its board state recorded; flagged
   runs are excluded and counted; every cell meets the run-count rule. Nothing measured
   under QEMU is presented as a performance number.
4. The table covers, per build and workload, warm and cold: wall time, achieved tok/s,
   load, TTFT, prompt rate, generation rate, peak RSS, page faults, CPU time and %;
   plus counters (warm), sizes, and the accuracy result. Anything not measurable is
   stated as not measured, with the reason.
5. The traced builds' stdout equals the unmodified builds', and their rate is within
   1 % of the unmodified median, or the overhead is reported with the breakdown.
6. `asm-neon` and `asm-scalar` native peak RSS ≤ 128 MiB on every workload.
7. `make test` passes from a clean build, including the new self-tests and fake-board
   checks with every planted defect caught.

### Risks

- **SD-card variance** dominates cold runs; reported with its spread, never mixed with
  warm results.
- **`c-fast` divergence** changes its token sequence; whole-run ratios only at equal
  N, otherwise the common-prefix comparison from the traces.
- **run.c times with CLOCK_REALTIME.** NTP slewing is bounded at 500 ppm (0.05 %); a
  step would show as an outlier. The session checks the clock is already synchronised,
  and the traced builds use CLOCK_MONOTONIC.
- **Session length:** about 360 timed runs plus counters; estimated 4–5 hours with
  cool-downs, measured in the pilot. Per-cell files make interruption cheap.
- **PMU coverage** on this kernel may be partial; step 0 establishes what is available.

## Milestone 7 — Future INT8 quantization (Phase 9, design/document only until Milestone 6 passes)

- Shared high-level pipeline for FP32 and future INT8 kernels; document per-channel/group
  quantization, scale factors, weight packing, INT32 accumulation, dequantization,
  Cortex-A53-compatible integer NEON, and quality evaluation. Do not implement until the
  FP32 engine fully passes.
- On the 512 MB target, INT8 is also how models larger than stories15M could fit. FP32
  stories42M (about 160 MiB) would exceed the 128 MiB budget, and stories110M (about
  420 MiB) would not fit the board at all.

## Acceptance criteria (Phase 10, final release)

- Statically linked AArch64 ELF, no interpreter/shared-lib deps (`readelf` confirms it).
- No unsupported Cortex-A53 instructions anywhere in the binary.
- stories15M + matching tokenizer load and run correctly; all differential/integration
  tests pass; coherent text from an arbitrary prompt; deterministic generation reproduces
  under fixed settings; malformed model files rejected safely.
- Memory and performance documented (BENCHMARKS.md, once created). Builds from a clean
  checkout using documented commands (README.md).
- If the physical Raspberry Pi 3 Model A+ is unavailable when this is assessed,
  native-hardware validation is explicitly marked **pending**, never claimed as passed.
- Native peak RSS on the Pi 3 Model A+ is ≤ 128 MiB.
