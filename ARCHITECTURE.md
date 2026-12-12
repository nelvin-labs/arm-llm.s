# ARCHITECTURE

How the engine is built. Scope is current through Milestone 5: loader, run state, the
forward pass (AdvSIMD `matmul`, everything else scalar), tokenizer, sampling,
generation and the system-interface policy. See `CLAUDE.md` for the hard constraints
and `PLAN.md` for the roadmap.

## Production vs. development code

| Path | What | Linked into `build/arm-llm`? |
| --- | --- | --- |
| `src/asm/*.s`, `src/asm/include/defs.inc` | Handwritten AArch64 assembly | **Yes, only these** |
| `src/asm/smoke/` | Milestone 0 syscall smoke test | No (separate binary) |
| `tests/harness/*.c`, `abi_probe.s` | Unit, differential, fault-injection and RSS tests | No |
| `tests/cli/` | CLI integration tests (bash) | No |
| `tools/` | Model download, fixtures, model generator, ISA scan, RSS, mutation test | No |
| `reference/llama2.c` | Pinned numerical reference (submodule) | No |

The production binary is linked with
`aarch64-linux-gnu-ld -static -z separate-code -z noexecstack` from the assembly objects
alone: no C runtime and no libraries.
- `separate-code` puts `.rodata` in its own non-executable segment, so `.text` is the
  only executable section.
- `noexecstack` marks the stack non-executable.
- The default 64 KiB segment alignment keeps the binary loadable on 4K-, 16K- and
  64K-page kernels. The cost is file size. The Milestone 5 binary is 211,712 bytes
  (about 207 KiB); at Milestone 1 it was about 156 KB, against 28 KB without
  separate-code.

`make isa` checks that the binary contains only Cortex-A53 instructions.

## Modules

| Module | Exports | Notes |
| --- | --- | --- |
| `sys.s` | `sys_openat`, `sys_close`, `sys_read`, `sys_write`, `sys_fstat`, `sys_mmap`, `sys_munmap`, `sys_exit_group`, `llm_last_errno` | Raw `svc #0`; returns the kernel result (`-errno` on failure). No policy. |
| `io.s` | `llm_write_all`, `llm_puts`, `llm_put_u64` | `write_all` retries EINTR, resumes partial writes, and maps a zero-byte write to `-EIO`. |
| `str.s` | `llm_strlen`, `llm_streq`, `llm_parse_u64` | `parse_u64` accepts digits only and is overflow-checked. |
| `arith.s` | `llm_ck_mul`, `llm_ck_add`, `llm_align_up` | Return `(value, overflow)` in `(x0, x1)`. The same checks exist as `CKMUL`/`CKADD` macros. |
| `model.s` | `llm_model_parse`, `llm_model_open`, `llm_model_close`, `llm_model_struct_bytes` | Checkpoint validation and mapping. |
| `arena.s` | `llm_arena_init`, `llm_arena_alloc`, `llm_arena_free` | Bump allocator over one anonymous mapping. |
| `state.s` | `llm_state_bytes`, `llm_state_alloc`, `llm_state_free`, `llm_state_struct_bytes` | llama2.c `RunState` buffers for a chosen context length. |
| `main.s` | `_start` | CLI, error reporting, summary. |

Symbol prefixes: `sys_` for raw syscalls and `llm_` for everything else exported. Labels
local to a module use `.L`.

## ABI conventions

- **AAPCS64 throughout.** Every exported function preserves x19–x28, x29, sp and d8–d15.
  sp stays 16-byte aligned. Every non-leaf function has a frame record (`stp x29, x30`).
  The test harness checks this on every call into the assembly through `abi_call`
  (`tests/harness/abi_probe.s`), and the probe itself is shown to catch clobbers.
- **All integer arguments are 64-bit.** AAPCS64 leaves the upper half of a register
  unspecified when a 32-bit value is passed, so C prototypes use `int64_t`/`uint64_t`.
- **Status codes** are `0` for success and a positive `LLM_E_*` for failure
  (`defs.inc`, mirrored in `tests/harness/llm_api.h`). When the failure is a syscall,
  its errno is also stored in `llm_last_errno`.
- **Struct layouts** live in `defs.inc` as `.equ` offsets and are mirrored by C structs.
  `_Static_assert`s and the exported `llm_*_struct_bytes` constants catch drift.
- x16/x17 (IP0/IP1) are used as scratch only inside leaf code that makes no calls, since
  linker veneers may clobber them across a call. x18 (platform register) is never used.

## Checkpoint format (legacy llama2.c FP32, version 0)

```
offset 0   int32 dim, hidden_dim, n_layers, n_heads, n_kv_heads, vocab_size, seq_len
offset 28  float token_embedding [vocab × dim]
           float rms_att         [L × dim]
           float wq              [L × dim × dim]
           float wk, wv          [L × dim × kv_dim]  each
           float wo              [L × dim × dim]
           float rms_ffn         [L × dim]
           float w1, w2, w3      [L × dim × hidden]  each
           float rms_final       [dim]
           float freq_cis_real   [seq_len × head_size / 2]   legacy, skipped
           float freq_cis_imag   [seq_len × head_size / 2]   legacy, skipped
           float wcls            [vocab × dim]       only if vocab_size < 0
```

`head_size = dim / n_heads` and `kv_dim = n_kv_heads × head_size`. A positive
`vocab_size` means the classifier shares the token-embedding table. The order and sizes
are taken from `run.c` `memory_map_weights` at the pinned commit, and the harness checks
them against that function directly.

### Validation (`llm_model_parse`)

Checks run in order, and the first failure is reported:

1. `file_size ≥ 28`, else `TOO_SMALL`. Nothing is dereferenced before this check; the
   harness passes a NULL base to prove it.
2. The first word is not `0x616b3432` (`"ak42"`, the magic of newer llama2.c export
   formats), else `FORMAT`.
3. All seven fields are read as signed int32. Every dimension must be > 0, and
   `vocab_size ≠ 0` with `|vocab_size| ≤ INT32_MAX`; otherwise `BAD_VALUE`. run.c's
   `abs(INT_MIN)` would be undefined behaviour.
4. `dim % n_heads == 0`, else `HEADS`.
5. `n_kv_heads ≤ n_heads` and `n_heads % n_kv_heads == 0`, else `KV_HEADS`.
6. `head_size` is even, else `HEAD_ODD`. RoPE rotates pairs, and the legacy table size
   `seq_len × head_size / 2` is only exact for even `head_size`.
7. Every element count, byte size and running offset is computed with checked 64-bit
   arithmetic (`umulh` for products, carry for sums); any overflow → `OVERFLOW`.
   Because every input is < 2³¹, each individual product needs at most three factors.
8. **`file_size` must equal the computed size exactly**: smaller → `TRUNCATED`,
   larger → `TRAILING`. A legacy export writes exactly this layout, so any other size
   means the wrong format or a corrupted file. The expected size is kept so the error
   message can report both numbers.

### Loading (`llm_model_open`)

`openat(AT_FDCWD, path, O_RDONLY|O_CLOEXEC|O_NONBLOCK|O_NOCTTY)` is retried on EINTR.
`O_NONBLOCK` means a FIFO cannot block the open; it does nothing for regular files.
Then:

1. `fstat` (also retried on EINTR) rejects any non-regular file (`NOT_REGULAR`) and
   any file under 28 bytes. The check runs on the opened fd, not the path, so the file
   cannot be swapped between the check and the use.
2. The whole file is mapped with `mmap(PROT_READ, MAP_PRIVATE)`. Weights are used in
   place and never copied.
3. The mapping is parsed. On failure it is unmapped and `map_base` set to 0.
4. The fd is closed on every path after a successful open, exactly once. A failed
   `close(2)` is not retried, because on Linux the fd is gone either way.

Fault-injection tests cover each of these paths.

### Contracts: file lifetime, "corrupt", ownership

**Mapped-file lifetime.** `MAP_PRIVATE` with `PROT_READ` prevents this process from
writing to the weights, but it does not snapshot the file. If another process truncates
or rewrites the checkpoint while it is mapped, later accesses can see changed bytes or
take SIGBUS past the new end of file (see mmap(2)).

**Contract: the model file must not be modified or truncated while the engine runs.**
Validation is a static check made at load time. Resilience to concurrent mutation is a
non-goal; it would need a private copy (doubling RSS) or SIGBUS handling. On the Pi the
model is a read-only artifact, so the contract is cheap to meet.

**What "corrupt" means here.** Loading rejects *structural* corruption: a bad header,
impossible dimensions, overflow, and wrong size or format. It does **not** inspect weight
values. NaN, Inf or altered FP32 bytes with a valid layout load successfully. Content
integrity is covered by the pinned SHA-256 (`tools/fetch_stories15m.sh`,
`tools/reference_fixture.sh`), not by the loader. A full NaN/Inf scan of 60 MB on every
start was judged not worth its cost. It can be added later as an explicit `--check`
mode if needed.

**Ownership and reuse.**

| Call | On success | On any failure |
| --- | --- | --- |
| `llm_model_open(path, m)` | `m` owns one read-only mapping (`map_base`, `file_size`); no fd is held | Nothing is mapped and the fd (if opened) is closed exactly once. **Every field is 0** except `file_size` and `expected_size`, kept as diagnostics for the error message. No tensor pointer dangles into the unmapped file |
| `llm_model_close(m)` | Unmaps and sets `map_base = 0`; idempotent | — |
| `llm_state_alloc(model, ctx, s)` | `s` owns one anonymous arena; all buffer pointers set | **The whole struct is 0**, including `total_bytes` |
| `llm_state_free(s)` | Unmaps and zeroes the arena; idempotent | — |
| `llm_arena_alloc(a, size, align)` | Returns an **address** aligned to `align`, inside the arena | Returns 0 if `align` is not a nonzero power of two, the arena is unmapped, or the request does not fit; `used` is unchanged |

- `open` and `alloc` never read their output struct's previous contents. They zero it
  on entry, and on failure they zero it again, as stated above.
- **Reusing a struct that still owns a resource leaks it, so callers must `close`/`free`
  before reusing one.** The engine has exactly one model and one state, so it never
  reuses them.
- `llm_model_parse` (pure; used by `open` and by tests) only guarantees `map_base`,
  `file_size` and `expected_size` on failure. Callers outside the tests go through
  `open`.
- `close` and `free` are always safe on a struct that came back from a failed `open`
  or `alloc`.
- EINTR is retried for `openat`, `fstat` and `write`. `close` and `mmap` are never
  retried.

The fault-injection suite verifies every row of this table, plus the absence of fd and
mapping leaks in one long-lived process.

Tensor pointers are only 4-byte aligned, because the 28-byte header leaves the weights
at offset 28 ≡ 12 (mod 16). AdvSIMD `ldr`/`ldp q` tolerate this.
- **Measured in Milestone 5 on the Pi:** a NEON streaming read from a 4-mod-16 start
  is as fast as from a 16-byte-aligned one. Pass 1 of `bench/m5/step0-roofline.txt`:
  best 2.52 against 2.48 GB/s, median 2.44 against 2.40. Realigning would gain
  nothing and would cost RSS, so the weights stay in place.
- The AdvSIMD `matmul` requires no alignment of `x`, `w` or `xout`.

## Memory layout

```
 read-only, file-backed, MAP_PRIVATE        read-write, anonymous, zero-filled (one arena)
┌──────────────────────────────────┐        ┌──────────────────────────────────────────┐
│ header │ weights (in place)      │        │ x │ xb │ xb2 │ q │ hb │ hb2 │ key_cache │
│  28 B  │ 60,816,000 B stories15M │        │ value_cache │ att │ logits               │
└──────────────────────────────────┘        └──────────────────────────────────────────┘
                                              each buffer starts on a 64-byte boundary
```

| Buffer | floats |
| --- | --- |
| x, xb, xb2, q | dim each |
| hb, hb2 | hidden_dim each |
| key_cache, value_cache | n_layers × ctx × kv_dim each |
| att | n_heads × ctx |
| logits | vocab_size |
| rope_cos, rope_sin (Milestone 2) | ctx × head_size/2 each |

- These are run.c's `malloc_run_state` sizes with `seq_len` replaced by the configured
  context length `ctx` (`-c`, default `seq_len`, which must satisfy `1 ≤ ctx ≤ seq_len`).
- The FP32 KV-cache takes `2 × n_layers × ctx × kv_dim × 4` bytes.
- All sizes are computed with checked arithmetic and rounded up to 64 bytes (the A53 L1
  line). Everything is allocated once, up front, so token generation will never allocate.

### stories15M figures

| Quantity | Value |
| --- | --- |
| Config | dim 288, hidden 768, 6 layers, 6 heads, 6 KV heads, vocab 32000, seq_len 256 |
| Derived | head_size 48, kv_dim 288, shared classifier |
| File / weights | 60,816,028 B (58.0 MiB) |
| KV-cache at ctx 256 | 3,538,944 B (3.4 MiB) |
| All state buffers at ctx 256 | 3,732,992 B (3.6 MiB), including 49,152 B of RoPE tables |
| Measured peak RSS under QEMU, every page touched | 70.2 MiB, including ~8 MiB of QEMU's own baseline (upper bound) |
| Peak RSS on the Raspberry Pi 3 Model A+ (`/usr/bin/time -v`, Milestone 5 round 2) | **62.30 MiB maximum** (63,800 KiB), on the full 255-position workload; 59.84 MiB (61,276 KiB) for 64 tokens (`bench/m5/round2-native-rss.txt`) |
| Target RAM / engine budget | 512 MB, shared with the kernel, OS and GPU split / **≤ 128 MiB** peak RSS (`make rss` gate under QEMU) |

## Numerical engine (Milestone 2, scalar)

### Modules

| Module | Exports |
| --- | --- |
| `mathf.s` | `llm_exp` (double), `llm_expf`, `llm_sincos` (double) |
| `kernels.s` | `llm_matmul`, `llm_rmsnorm`, `llm_softmax`, `llm_swiglu`, `llm_add`, `llm_rope` |
| `attention.s` | `llm_attention(model, state, layer, pos)` |
| `rope.s` | `llm_rope_tables(model, state)`, called by `llm_state_alloc` |
| `forward.s` | `llm_forward(model, state, token, pos)`, which returns `LLM_OK`, `LLM_E_TOKEN` or `LLM_E_POS`; on error the state is untouched |

### Exactness policy

Every kernel reproduces run.c's arithmetic **operation for operation**:
- same accumulation order (sequential, index ascending)
- same expression shapes: `w*(ss*x)`, `score / sqrtf(head_size)`,
  `val * (1/(1+expf(-val)))`, then `* hb2`
- every multiply-add fused into one `fmadd`/`fnmsub`, which is what GCC's default
  contraction produces from run.c on AArch64

The test harness holds C references that perform exactly these IEEE operations (`fmaf`
where the assembly fuses, built with `-ffp-contract=off`). The assembly must match
them **bit for bit**: every kernel, the attention block, and the whole forward pass
(logits and KV-cache at every position).

**Since Milestone 5, `llm_matmul` is the one exception;** see the next section. Every
other kernel still follows run.c operation for operation.

## AdvSIMD `llm_matmul` (Milestone 5)

### The kernel

`llm_matmul` is one parameterised AdvSIMD kernel in `kernels.s`, built from macros:
- **Parameters:** A accumulators per row, U vectors per loop, R rows per block, PF
  prefetch bytes. The Makefile sets them through `as --defsym`, and illegal values
  stop the assembly.
- **Production values:** A=2, U=2, R=1, PF=0. Each was chosen by A/B timing on the Pi
  (PROGRESS.md, "Milestone 5, step 2"):
  - A=2 gave +19.9 % over A=1.
  - More accumulators and longer unrolls gave under 3 %.
  - Row blocking and software prefetch were 23–78 % slower.
- **Registers:**
  - x vectors in v0–v7, weight vectors in v8–v15, accumulators in v16–v31
  - d8–d15 are callee-saved, so they are saved and restored
  - no alignment required; no byte outside `x[0..n)`, `w[0..n·d)` or `xout[0..d)`
    is read or written (guard-page tests)

### Its order of operations

| Step | Operation |
| --- | --- |
| 1 | vector k of a row (floats 4k..4k+3) goes into accumulator k mod A, lane by lane, by `fmla` |
| 2 | the accumulators combine as a0 (A=1), a0+a1 (A=2) or (a0+a1)+(a2+a3) (A=4) |
| 3 | the four lanes combine as (l0+l1)+(l2+l3) (two `faddp`) |
| 4 | the n mod 4 leftover floats are added in order by `fmadd` |

Only A changes the result. Unrolling, row blocks and prefetch do not.

### Exactness policy for the AdvSIMD build

The assembly can no longer match run.c bit for bit, so the tests hold it to three
things instead:
1. **Bit for bit against its exact model.** `neon_matmul` in `kernel_test.c` performs
   the table above with `fmaf`. A full C forward pass built on it (the "exact model of
   the build") must equal the assembly's logits and KV cache at every position.
2. **Against the scalar engine and the double oracle,** per tensor and per position:
   `e_neon ≤ 2·e_scalar + 2⁻¹⁶·max|value|`. That is the Milestone 2 rule, with the
   scalar engine in place of run.c.
3. **Greedy choices.** On identical token histories, the argmax may differ from the
   scalar engine's only where the two chosen tokens are indistinguishable against the
   double reference (`argmax_equiv`). This applies over 16 + 8 + 64 + 256 positions.

**The scalar-reference build** (`make scalar`) keeps the original kernels:
- They are frozen in `tests/oracle/` and checked byte-identical to the Milestone 4
  sources.
- With them, the whole original suite still proves run.c equivalence, and the scalar
  CLI reproduces the pinned fixture.

**The floor, reassessed.** The 2⁻¹⁶ floor is kept unchanged. These are the maximum
absolute errors against the double oracle in the full `make kernels` run:

| Run | Logits (AdvSIMD / scalar) | KV | Attention rows |
| --- | --- | --- | --- |
| stories15M, 64 positions | 1.36e-5 / 3.65e-5 | 4.75e-6 / 8.59e-6 | 1.32e-6 / 1.23e-6 |
| stories15M, 256 positions | 1.74e-5 / 5.37e-5 | 6.02e-6 / 1.11e-5 | 1.36e-6 / 2.11e-6 |
| GQA synthetic, 16 positions | 1.03e-5 / 1.75e-5 | 5.55e-6 / 1.21e-5 | 4.07e-6 / 9.45e-6 |
| MQA synthetic, 8 positions | 2.40e-6 / 2.57e-6 | 4.79e-7 / 5.46e-7 | 2.05e-7 / 3.25e-7 |

- **Logits and KV:** lower than the scalar engine everywhere. Splitting a row into
  lanes and accumulators shortens each sequential chain.
- **Attention rows:** lower in three runs. At 64 positions the maximum is 7 % higher
  (1.32e-6 against 1.23e-6), within the rule's 2× factor.
- Every per-tensor, per-position check passes.

**Overflow,** the one documented behavioural difference: a row whose products include
both `+inf` and `-inf` gives NaN in the AdvSIMD order, because they meet in the final
combine. The scalar order gives `+inf`, because `fmaf` adds the exact `-1e60` to an
accumulator that is already infinite. Both are pinned by tests.

**The greedy output of stories15M is unchanged:** byte-identical to the pinned
fixture at 64 tokens, and identical to the scalar build at 255, both under QEMU and
on the Pi.

### Math without libm

| Function | Method | Measured accuracy (vs glibc, under QEMU) |
| --- | --- | --- |
| `sqrt`, division | `fsqrt` / `fdiv` instructions (IEEE-754 correctly rounded) | exact |
| `llm_exp` | n = round(x/ln2); r = x − n·ln2_hi − n·ln2_lo (fdlibm split); degree-13 Taylor (truncation < 5e-18); 2^n applied as two exact power-of-two scalings, so only the final product rounds (correct subnormals); overflow above ln(DBL_MAX), zero below −745.13 | ≤ **1 ulp** on 1.2M inputs over [−745.2, 709.79] |
| `llm_expf` | `(float) llm_exp((double) x)`: one final rounding | **0 ulp against `(float)glibc exp((double)x)`** on 16.7M inputs (every 257th float bit pattern, all specials). This is agreement with that oracle, not a proof of correct rounding: glibc's own error and double rounding are not ruled out |
| `llm_sincos` | k = round(x·2/π); r = x − k·P1 − k·P2 − k·P3 (fdlibm 33-bit parts, products exact for \|k\| < 2^20); Taylor to r^17 / r^18 on \|r\| ≤ π/4 (truncation < 1e-19); quadrant from k mod 4. Domain \|x\| < 2^20, otherwise NaN | ≤ **1.1e-16** absolute on 1.5M inputs, including near k·π/2 |

### RoPE tables

`llm_state_alloc` precomputes `cos`/`sin` for every (pos < ctx, j < head_size/2) into
the arena. Each entry is the **mathematical** value, rounded once:

```
theta_j = exp(-(2j / head_size) * ln 10000)     double
angle   = (double)pos * theta_j                 double (pos exact)
table   = (float) cos(angle), (float) sin(angle)
```

**Policy (changed after review M02-01).** The first version imitated run.c's
single-precision steps (float exponent, `powf`, reciprocal, `pos * freq`). It cannot
match glibc's `powf` rounding everywhere: on a valid head_size-150 model it was 3 ulp
off run.c, and further off near zero at long contexts, while actually being *closer*
to the true power. run.c's float steps leave an angle error of up to about
12·2⁻²⁴·|angle|:
- the exponent's rounding, magnified by ln(10⁴)·e ≤ 9.21 through the power
- `powf`'s own error, ≤ 1 ulp
- the reciprocal and the product, ½ ulp each

That error grows with position. The tables now carry ~1e-9 rad of angle error instead,
and are checked with phase-aware absolute bounds, not ulps (ulps near zero say nothing
about phase):

| Criterion | Bound | Measured maximum |
| --- | --- | --- |
| Accuracy vs binary128 `powl`/`sinl`/`cosl` | ≤ 2⁻²⁵ + \|angle\|·2⁻⁴⁵ (float rounding + double angle error) | 2.98e-8, i.e. the float rounding limit, on every shape tested |
| Compatibility with run.c's formula (glibc `powf`/`cosf`/`sinf`) | ≤ 12·2⁻²⁴·\|angle\| + 2⁻²² (run.c's own angle error, derived above) | ≤ 0.54 of the bound |

The test shapes are:
- stories15M (hs 48, ctx 256)
- the review's head_size-150 checkpoint (ctx 112), loaded through the real loader
- hs 150 at ctx 28,621
- a Llama-2 shape (hs 128, ctx 4096)
- hs 2 at ctx 2^20, the largest angle in the declared domain

With these tables the forward pass moved closer to the double model: stories15M KV
error went from 1.11e-5 to 8.6e-6, below run.c's. Greedy output is unchanged.

- The tables cost 2·ctx·(head_size/2)·4 bytes: 49,152 bytes for stories15M at ctx 256.
- They remove every transcendental from the per-token path.
- `ctx ≤ MAX_CTX = 2^20` keeps every angle inside `llm_sincos`'s domain, because
  freq ≤ 1. A larger context gives `LLM_E_CTX`.
- The checkpoint's legacy `freq_cis` tables are skipped, not trusted, since run.c
  ignores them too.

### Forward pass

`llm_forward` is run.c `forward()`, with `seq_len` replaced by the run state's `ctx`
in the KV-cache and attention-buffer strides:

```
x = embedding[token]
for each layer l:
    xb = rmsnorm(x, rms_att[l])
    q = wq[l]·xb;  k = wk[l]·xb -> key_cache[l][pos];  v = wv[l]·xb -> value_cache[l][pos]
    rope(q, k, cos[pos], sin[pos])            q fully; k only for i < kv_dim
    attention(l, pos)                         per head h, kv head h / kv_mul;
                                              keys and values 0..pos only (causal)
    x += wo[l]·xb
    xb = rmsnorm(x, rms_ffn[l])
    hb = w1[l]·xb;  hb2 = w3[l]·xb;  hb = silu(hb)·hb2
    x += w2[l]·hb
x = rmsnorm(x, rms_final);  logits = wcls·x
```

Each kernel call is a separate AAPCS64 function. Per-layer weight pointers are
`base + layer·stride`, computed with plain multiplies, because every tensor's size was
validated at load.

### Tolerances against run.c and the double model

Bit-exactness is checked against the operation-identical references. Against the
pinned run.c (default GCC contraction) and glibc, the tests use justified bounds:

| Comparison | Bound | Reason |
| --- | --- | --- |
| matmul | \|Δᵢ\| ≤ 2·n·u·Σⱼ\|wᵢⱼxⱼ\| | Worst-case error of two float dot products of any summation order (sequential or the Milestone 5 lane/accumulator tree); u = 2⁻²⁴ |
| rmsnorm | 2(n+8)·u·\|r\| | Sum-of-squares error, halved by the square root, plus four operations |
| softmax | 2(n+4)·u·\|r\| | Sum error plus 1-ulp exp and the division |
| SwiGLU | 8u·\|r\| | Same operations, only the exp implementation differs |

For the forward pass, a double-precision C oracle of the same model is the arbiter.
The check is applied **locally**, to each position's logit vector, each (position,
layer) K row and V row, and each (position, head) attention row. Every value on all
three sides must be finite, and

  e_asm ≤ 2·e_run.c + 2⁻¹⁶·max|value|

Errors are never pooled across positions or layers, because one place's large
reference error could then hide another's failure (review M02-02). The floor 2⁻¹⁶
(256u, about 15.26 ppm of the row's max |value|) is a fixed, **deliberate local error
budget**. It is an engineering policy accepted for this scalar baseline (review
M02-02, round 2), not a derived bound:
- On a single row, run.c's error is one draw of rounding noise. On 4 of 512 rows it was
  ~10× below its usual level, so a pure "2× run.c" rule fails by chance.
- The heuristic behind the size: 256u is above the typical float32 error of one
  length-n dot product (√n·u, 17–28u for n = 288–768, under random-rounding
  assumptions). It is not a rigorous transformer-wide bound, and n·u is not a universal
  relative bound for a dot product with cancellation.
- **Reassess the floor** when the model, precision or reduction order changes. Done
  for the Milestone 5 AdvSIMD `matmul`: the floor is unchanged, with the measured
  errors in "AdvSIMD `llm_matmul`".
- Negative controls prove the comparator rejects NaN/Inf from each side, Codex's
  masked-later-position case, and a 1e-3 relative error. At unit scale with an exact
  reference, 1.52588e-5 is accepted and the next float step is rejected.

The argmax must match run.c at every position.

Measured (maxima reported only; acceptance is per row):

| Model | Positions | Logits err: asm / run.c | KV err: asm / run.c | Attention err: asm / run.c | Largest local relative err (logits, KV, att): asm / run.c |
| --- | --- | --- | --- | --- | --- |
| stories15M | 64 | 3.65e-5 / 3.45e-5 | 8.6e-6 / 1.11e-5 | 1.23e-6 / 1.11e-6 | 2.8e-6 / 2.8e-6, 2.9e-6 / 2.1e-6, 4.2e-6 / 3.5e-6 |
| GQA unshared | 16 | 1.75e-5 / 2.19e-5 | 1.21e-5 / 1.28e-5 | 9.45e-6 / 9.03e-6 | 3.1e-6 / 3.6e-6, 1.8e-6 / 1.8e-6, 1.7e-5 / 1.6e-5 |
| MQA shared | 8 | 2.57e-6 / 3.03e-6 | 5.5e-7 / 5.5e-7 | 3.3e-7 / 3.3e-7 | 1.1e-6 / 1.0e-6, 3.0e-7 / 3.0e-7, 5.4e-7 / 5.1e-7 |

All 1,480 local checks passed, with 0 non-finite values and 0 argmax mismatches.

Per model and tensor type, the two separately computed *maxima* of local relative
error differ by at most a factor of about 1.4. That compares maxima only; it is **not**
a per-row ratio. On individual rows the asm error can be several times run.c's: the
review measured up to 10.99×, on a row where run.c happened to be very accurate. Such
rows remain inside the local budget above.

## Tokenizer, sampling and generation (Milestone 3)

### Modules

| Module | Exports |
| --- | --- |
| `mapfile.s` | `llm_map_file(path, min_size, out)`: the open → fstat → mmap sequence shared by the model and tokenizer loaders (it was factored out of `llm_model_open`) |
| `tokenizer.s` | `llm_tok_load`, `llm_tok_free`, `llm_tok_lookup`, `llm_tok_encode`, `llm_tok_decode`, `llm_piece_printable` |
| `sampler.s` | `llm_rng_u32`, `llm_rng_f32`, `llm_argmax`, `llm_sample_mult`, `llm_sample_topp`, `llm_sample_topk`, `llm_sampler_init`/`_free`, `llm_sample` |
| `generate.s` | `llm_generate(model, state, tok, sampler, prompt, steps)` |
| `str.s` / `io.s` | `llm_parse_f32` (decimal → float, as `atof` for `digits[.digits]`); `llm_put_fixed6` |

`llm_map_file` keeps every Milestone 1 property: `O_NONBLOCK`, an fstat on the fd, EINTR
retry, exactly one close, `{0,0}` on failure. The Milestone 1 unit, fault and CLI suites
re-verify it.

### Tokenizer

`tokenizer.bin` is `int32 max_token_length`, then per token `{f32 score, int32 len,
len bytes}`. It is mapped read-only. Each token is a `(file offset | len << 48)` entry
pointing into the mapping; scores are copied into an aligned array.

**The loader rejects** (status codes 4, 11, 12, 18–21):
- a file under 4 bytes
- `max_token_length` outside 1..65535
- a `len` outside 0..max_token_length
- a record running past the end of the file
- trailing data after `vocab_size` records
- NUL bytes inside a token
- duplicate token strings

The last two guarantee that length-delimited comparison equals run.c's `strcmp`, and
that run.c's `bsearch` result is unambiguous. The stories tokenizer passes them all (no
NULs, no duplicates, no trailing bytes, longest token 27).

**Lookup** is a binary search over token ids heapsorted by unsigned-byte lexicographic
order.

**Encode** follows run.c `encode` step for step:
- BOS
- the `" "` dummy prefix for non-empty text
- UTF-8 grouping: a leading byte resets the group; continuation bytes are appended up to
  4 bytes
- group lookup, with byte fallback `byte + 3`
- best-pair merges: strict `>`, first index wins, start at −1e10f
- EOS

Divergences, where run.c has undefined behaviour:
- Non-empty text with no `" "` token gives `LLM_E_TOK_SPACE`, where run.c would store
  −1.
- An id outside the vocabulary gives `LLM_E_TOKEN`; run.c reads past its arrays. This
  happens with a byte fallback `byte + 3` in a vocabulary under 259 tokens, or with BOS
  or EOS in a vocabulary of 2 or fewer. Every id is checked before the merge loop reads
  `vocab[id]`.

**Decode** follows run.c: after BOS a leading space is dropped. A piece of `<0x`
followed by one or two hex digits maps to that raw byte. Divergence: only hex digits
are accepted; sscanf would also skip whitespace or accept a sign. No vocabulary uses
those forms. The printable filter mirrors `safe_printf` in the C locale (`isprint ||
isspace` for single bytes).

### Sampling

The sampler is run.c's, operation for operation in float:
- the xorshift* PRNG (`>>12`, `<<25`, `>>27`, `× 0x2545F4914F6CDD1D`, `>>32`), and
  `random_f32 = (u32 >> 8) / 2²⁴`
- argmax with strict `>`
- `logits /= temperature`, then `llm_softmax`
- multinomial: `coin < cdf`
- top-p: cutoff `(1−topp)/(n−1)`, candidates `≥ cutoff`, cumulative `> topp`,
  `r = coin·cumulative`

Float comparisons use the condition codes with C's NaN semantics (`b.mi` for `<`).

Documented differences from run.c:
- Candidates are sorted by an explicit order: higher probability first, then lower id.
  glibc `qsort` leaves tie order unspecified.
- When no candidate reaches the cutoff, the argmax is returned; run.c reads
  `probindex[-1]`.
- A one-token vocabulary returns token 0.

**Top-k** (`-k`, an extension): keep the k most probable tokens in that order, apply
top-p inside them when 0 < topp < 1, then run run.c's cumulative/cdf walk.

### Generation and CLI

```
arm-llm <model.bin> [-n steps] [-i prompt] [-t temperature] [-p topp] [-k topk]
                    [-s seed] [-z tokenizer] [-c context] [--info]
```

- **Defaults** are run.c's: `-t 1.0 -p 0.9 -n 256 -z tokenizer.bin`, empty prompt,
  seed 0 → `(unsigned) CLOCK_REALTIME` seconds.
- `-c` sets the context length (default seq_len).
- `--info` is the Milestone 1 summary mode: no tokenizer, no generation.
- **Steps:** `-n 0` or `-n` larger than ctx means ctx.
- **Prompt length (a policy choice):** a prompt with more tokens than ctx is rejected
  (`LLM_E_PROMPT`). run.c's generate mode is memory-safe there: its prompt buffer is
  `strlen + 3` tokens and its loop stops at the clamped `steps`. But it silently stops
  partway through the prompt. We report that instead of truncating the prompt.
- **Loop:** prompt tokens are forced, sampling follows, and BOS ends the sequence. Each
  printable piece is written straight to stdout with `write_all`, then a final `\n`.
- **stderr** gets `achieved tok/s: X.XXXXXX`, timed from the end of the first step on
  `CLOCK_MONOTONIC` (run.c uses `CLOCK_REALTIME` in milliseconds).
- **Clock failures** (review M03-01). Every `clock_gettime` result is checked, and a
  failed read is never used.
  - Timing is diagnostic. If the start or the end read fails, no rate is computed, and
    stderr gets `arm-llm: warning: cannot read the monotonic clock (errno=E); tok/s
    not reported`. The text and the exit status are unaffected, and the clock is not
    retried. Both timespecs are zeroed on entry as well.
  - The default seed is not diagnostic. If `CLOCK_REALTIME` fails with no `-s` given,
    `llm_clock_seed` returns `LLM_E_CLOCK`, and the CLI exits 1 with
    `cannot read the clock to choose a random seed (use -s to set one) (errno=E)`.
  - `tests/harness/gen_test.c` covers both. It routes every clock read through a link
    wrapper that can succeed, return fixed times, fail leaving the output untouched,
    or fail after writing garbage.
- **Floats:** `-t`/`-p` accept `digits[.digits]` (≤ 15 significant, ≤ 22 fractional
  digits), producing the same float as run.c's `atof`. Negative values, exponents and
  top-p > 1 are usage errors; run.c silently clamps them.
- **Errors:** `arm-llm: error: [model: |tokenizer: ]<reason>[ (expected N bytes, file
  has M bytes)][ (errno=E)][: <path>]` with exit status 1. Usage errors print a specific
  message plus the usage text and exit 2. Diagnostics only ever go to stderr.

## System interface and failure policy (Milestone 4)

### Syscall inventory

Every syscall goes through a raw wrapper in `sys.s`, which returns `-errno` as the
kernel gives it. Every policy below lives in the callers.

| Syscall (nr) | Call sites | Error handling | Retried on |
| --- | --- | --- | --- |
| `openat` (56) | `llm_map_file` (model, tokenizer) | `LLM_E_OPEN`, errno kept | EINTR |
| `fstat` (80) | `llm_map_file` | `LLM_E_FSTAT` with errno; not a regular file → `LLM_E_NOT_REGULAR`; too short → `LLM_E_TOO_SMALL` | EINTR |
| `mmap` (222) | `llm_map_file` (`PROT_READ`, `MAP_PRIVATE`); `llm_arena_init` (anonymous, read-write) | `LLM_E_MMAP` / `LLM_E_NOMEM`, errno kept | — (no EINTR case) |
| `munmap` (215) | model close and open failure, tokenizer free and load failure, `llm_arena_free` | result ignored; nothing useful can be done in cleanup | — |
| `close` (57) | `llm_map_file`, exactly once per opened fd | result ignored | never (Linux releases the fd even on EINTR) |
| `write` (64) | `llm_write_all` (stdout text, stderr diagnostics); the SIGBUS handler (raw) | partial writes resumed; 0 bytes → `-EIO`; `EAGAIN` → `ppoll`; any other error returned. A stdout failure is `LLM_E_WRITE`; stderr failures are ignored, as there is nowhere to report them | EINTR, EAGAIN |
| `ppoll` (73) | `llm_write_all`, on `EAGAIN`: `{fd, POLLOUT}`, no timeout | error returned as the write's result | EINTR |
| `clock_gettime` (113) | generation timing (`CLOCK_MONOTONIC`), `llm_clock_seed` (`CLOCK_REALTIME`) | see "Clock failures" (M03-01) | — |
| `rt_sigaction` (134) | `llm_signals_init` | `LLM_E_SIGNAL`, errno kept | — |
| `rt_sigprocmask` (135) | `llm_signals_init`: `SIG_UNBLOCK` of SIGBUS alone (M04-01) | `LLM_E_SIGNAL`, errno kept | — |
| `exit_group` (94) | `main.s`, the SIGBUS handler | does not return | — |

`read` (63) has a wrapper but no production caller: files are mapped, not read.

Every munmap length comes from the engine's own records. `own_test` checks that each
munmap matches a live `(addr, len)` exactly.

None of these syscalls needs privileges. All files are opened `O_RDONLY | O_CLOEXEC`.

### Signals (`signal.s`, installed first in `_start`)

| Signal | Disposition | Why |
| --- | --- | --- |
| SIGPIPE | ignored | A reader that has gone away (`arm-llm … \| head`) becomes `EPIPE`, reported as `cannot write generated text to stdout (errno=32)` with exit 1, not a silent death |
| SIGBUS | `llm_sigbus_handler`, and **unblocked** | Touching a page of a mapped file that was truncated or became unreadable. The handler writes a fixed message to fd 2 and calls `exit_group(1)`. It is async-signal-safe and never returns. A launcher can pass a blocked SIGBUS through exec, and a fault-generated SIGBUS while blocked is undefined behaviour (under QEMU it hangs), so `llm_signals_init` clears the SIGBUS bit with `rt_sigprocmask(SIG_UNBLOCK)` (review M04-01) |
| all others | inherited, unchanged | The engine does not touch any other disposition or mask bit; they stay as the launching process left them through exec (review M04-02). From a normal shell that means the defaults: SIGSEGV, SIGILL and the like stay loud, and SIGINT and SIGTERM terminate. A parent that ignores or blocks, say, SIGINT passes that on, as for any other program |

### Exit statuses and diagnostics

| Status | Meaning |
| --- | --- |
| 0 | success |
| 1 | runtime error. One `arm-llm: error: …` line goes to stderr; a SIGBUS also exits 1 |
| 2 | usage error: a specific message plus the usage text |

`(errno=E)` is appended only for statuses that come from a syscall: OPEN, FSTAT,
MMAP, NOMEM, WRITE, CLOCK and SIGNAL. It is never appended for a format, validation
or policy error, even if `llm_last_errno` were stale. `LLM_ERRNO_STATUSES` in
`defs.inc` is that set.

No current path leaves a stale errno, so this rule is a guarantee for later changes
rather than a behaviour change.

If fds 0–2 are closed at start, `openat` may hand out one of them. It is closed again
straight after `mmap`, so a later write to it fails with `EBADF`, which is reported
as exit 1. The file is opened read-only, so nothing can be written to it.

### Ownership tests (`tests/harness/own_test.c`, review M03-04)

The harness links the production objects with `--wrap` on `sys_mmap`, `sys_munmap`,
`sys_openat`, `sys_close`, `sys_clock_gettime`, `sys_rt_sigaction` and
`sys_rt_sigprocmask`. It keeps live tables of mappings and fds.

- **Exact release.** A munmap must match a live `(addr, len)`, and a close a live fd.
  Each API pair must leave both tables empty. This is checked for:
  - every model and tokenizer manifest file, valid or malformed
  - a healthy stories15M pipeline
  - `LLM_E_PROMPT`, `LLM_E_TOKEN` and `LLM_E_WRITE` (stdout `/dev/full`)
  - clock failure
- **Failure sweep.** A healthy run of the full CLI pipeline counts its 6 mmaps and 2
  opens. It is then rerun with each one failing in turn. Every run must report the
  failing stage's status with that errno and leave nothing live. Together the runs
  reach all five stages (model, state, tokenizer, sampler, generation).
- **Signals.** Each case runs in a child process, with a negative control:
  - a truncated mapping dies of SIGBUS without the policy, and exits 1 with the message
    with it
  - a closed pipe dies of SIGPIPE without the policy, and returns `-EPIPE` with it
  - (M04-01) with SIGBUS blocked before the policy is installed, a truncated mapping
    still exits 1 with the exact message. A child that does not finish in 10 s is
    killed and fails the check, so a hang is caught by an assertion
  - (M04-01/02) a child that starts with SIGBUS and SIGUSR1 blocked and SIGINT ignored:
    after init SIGBUS is unblocked, SIGUSR1 is still blocked and SIGINT is still
    ignored. The single `rt_sigprocmask` call is exactly
    `(SIG_UNBLOCK, {SIGBUS}, NULL, 8)`
  - each of the three policy syscalls (both `rt_sigaction`s, then `rt_sigprocmask`)
    is failed in turn: `LLM_E_SIGNAL` with that errno, and no later call is made

## Instruction-set policy (`tools/check_isa.sh`)

The target is the Pi 3 Model A+ and its BCM2837B0, which uses the same Cortex-A53
cores as the BCM2837 that the checker's messages name. It is ARMv8.0-A with AdvSIMD
and CRC32, but **no crypto extension**.
Three layers enforce that:

1. **Assembler.** `as -mcpu=cortex-a53` rejects later extensions, including crypto,
   LSE, RDM, FP16 and dot product.
2. **Source scan.** `.arch`, `.arch_extension`, `.cpu` and `.inst` directives are
   forbidden in `src/`.
3. **Loader-view scan of the linked binary.** The kernel maps executable memory from
   *program headers*; section names and flags play no part. So for every executable
   `PT_LOAD` segment, the scan requires:
   - `memsz == filesz`, so there is no zero-filled executable memory
   - every byte lies inside a section flagged `X` (SHF_EXECINSTR)
   - no non-executable section overlaps the segment

   It then disassembles the segment's **raw bytes**
   (`objdump -D -z -b binary -m aarch64`), ignoring section headers and mapping symbols.
   `-z` matters: without it `objdump` collapses runs of zero words into `...` and never
   decodes them. Any remaining `...` fails the check.
   Section headers are only cross-checked; they never exempt a byte.
   This replaced a section-name check that round 2 showed could be bypassed: an SDOT in
   a non-`X` section named `.text_payload`, placed inside the `R E` segment.
4. **Denylist** applied to every decoded instruction:
   - forbidden mnemonics: dot product, I8MM, BF16, FHM, crypto/SHA3/SM, LS64, LSE,
     RDM, FCMA, JSCVT, RCpc, FRINTTS, SME, `.inst`/`.word`/undefined, `udf`
   - SVE/SME register operands
   - 64-bit PMULL
   - FP16 arithmetic

   Relocatable objects (`.o`) get the same denylist, applied to a symbol-stripped copy.

Any failure of `objcopy`, `objdump`, `readelf` or `dd` fails the check.

`--self-test` proves the scan flags:
- 27 planted forbidden forms, including a 64-byte zero run in an object file
- 9 executables that each plant exactly one defect, each of which must be reported
  **for the right reason**:
  - zero words at the end of `.text` (round 3)
  - unreachable SDOT
  - SDOT or AESE as `.word` data in `.text`
  - a nop in a non-`X` section inside the executable segment
  - the round-2 `.text_payload` SDOT
  - SDOT in an `X` payload section
  - the ELF header inside the executable segment
  - `.rodata` inside the executable segment

It also proves none of a set of allowed look-alikes is flagged: 8-bit PMULL, FP16
*conversions*, `ldaxr`/`stlxr`, CRC32, and non-executable data containing an SDOT
encoding.

QEMU `-cpu cortex-a53` is a fourth, partial layer. Executing SDOT there raises SIGILL,
but only code paths that actually run are covered.
