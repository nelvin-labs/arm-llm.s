# Milestone 2 — Scalar kernels and transformer forward pass

**Verdict: REVISE. Round 1.**

- Review date: 2026-11-29 (UTC+10).
- Reviewed commit: `3d4ef84475abbd17cf62bf407b13d2d33849cf99`.
- Request: [milestone-02-review-request.md](milestone-02-review-request.md).
- Reviewer role: independent systems, numerical, and QA review under `AGENTS.md`.
- Two medium findings require correction before approval. No critical or high defect was verified.

The complete committed test suite and all 42 mutation tests passed independently.
Additional checks confirmed that the supplied forward workloads satisfy the numerical
criterion at each position, with finite outputs. However, a valid additional model
violates the stated RoPE compatibility bound, and the committed accuracy checker can
accept NaNs or pool errors across positions in a way that conceals a local failure.
These are reproducible findings, not assumptions about untested generation quality.

## Scope and environment

Reviewed repository instructions, plan, progress, architecture, README, Makefile,
Git history and numerical implementation diff, the test harnesses, and the pinned
llama2.c reference. The numerical work follows `19de44b`; this candidate also includes
the ISA zero-word regression correction and fixture-comment correction. Scope covers
`mathf.s`, `kernels.s`, `attention.s`, `rope.s`, `forward.s`, the expanded state layout
and allocator, build/ISA tooling, numerical tests, and M0/M1 regression checks.

The repository was clean at the requested commit before review artifacts were added.
All builds and generated checkpoints were made in an offline local clone at
`/tmp/arm-llm-m02-review-6nfd5ova/checkout`, under Ubuntu WSL2. The reviewed working
tree's production sources, existing tests, Git configuration and history were not
changed. New review scripts and logs are separately identified below. No network
access, commit, push, or publication was performed.

Environment: Linux `6.6.87.2-microsoft-standard-WSL2`, GNU binutils 2.42,
`aarch64-linux-gnu-gcc` 13.3.0, QEMU AArch64 8.2.2, `-cpu cortex-a53`.
The local reference clone was detached at
`350e04fe35433e6d2941dce5a1f53308f87058eb`. The existing model was copied only after
verifying SHA-256
`cd590644d963867a2b6e5a1107f51fad663c41d79c149fbecbbb1f95fa81f49a`.
Reference compilation uses the pinned Git blob rather than relying on working-tree
line endings. Production remains assembled with `-mcpu=cortex-a53` and linked
directly with `ld -static -z separate-code -z noexecstack`.

## Commands executed and actual results

The scripts retain the exact compiler/QEMU commands and temporary paths in their
output. To reproduce from the Windows repository, enter WSL Ubuntu and run the
following sequentially. `m02_validate.py` creates its own temporary clone; `make
clean` operates there. Subsequent probes locate that clone through the saved logs.
The scripts intentionally depend on this exact commit and the existing local model
and reference repository; no fetch is needed.

```bash
cd /mnt/c/.../arm-llm.s
set -o pipefail
python3 reviews/m02_validate.py 2>&1 | tee reviews/m02-candidate-evidence.txt
python3 reviews/m02_numeric_probes.py 2>&1 | tee reviews/m02-numeric-probe-evidence.txt
python3 reviews/m02_rope_repro.py 2>&1 | tee reviews/m02-rope-short-evidence.txt
python3 reviews/m02_rope_repro.py --long 2>&1 | tee reviews/m02-rope-evidence.txt
python3 reviews/m02_finite_audit.py 2>&1 | tee reviews/m02-finite-evidence.txt
```

Personally executed primary commands included, in order, `make clean`, `make test`,
`make debug`, `aarch64-linux-gnu-readelf -h -lW -d build/arm-llm`,
`aarch64-linux-gnu-nm -u build/arm-llm`, `make BUILD=build/repro build`, and
`python3 tools/mutation_test.py . build/test/models /tmp/arm-llm-m02-review-6nfd5ova/mutants`.
Every command exited zero. Running clean and test as separately checked sequential
commands has the same failure-stop behavior as `make clean && make test`.

| Check | Independently observed result |
| --- | --- |
| Smoke / gate regressions | Pass / 20 passed, 0 failed |
| Reference fixture | Pinned inputs verified; greedy stdout identical |
| ISA self-test / production scan | 27 forbidden forms and 9 single-defect executables detected; allowed set and production pass |
| Unit | 766 passed, 0 failed; 200,553 ABI-checked calls |
| Fault injection | 39 passed, 0 failed |
| Kernels / forward | 405 passed, 0 failed; 208 ABI-checked calls |
| CLI | 48 passed, 0 failed |
| Touched peak RSS | 72,184 KiB including QEMU; below 262,144 KiB gate |
| Debug build | Pass |
| Separate production rebuild | Byte identical |
| Full mutation suite | 42/42 mutants killed, with no setup/build errors |
| Isolated candidate Git status | Clean after primary checks |
| Additional finite / per-position audit | 1,004 passed, 0 failed; 208 ABI-checked calls |

The last audit used a temporary strengthened harness, kept all 64 stories15M forward
positions and the 16/8 synthetic GQA/MQA positions, and checked 4,570,016 comparison
entries for finite assembly, run.c and double values. This counts comparison visits,
not distinct state elements. Math sweeps in this additional audit used quick mode;
the primary `make test` used full mode. The 1,004 checks are a separate run, not
additional committed test-suite coverage.

Production executable: 171,208 bytes, SHA-256
`cfd6528996e9ea8158e0c9e6b62a39a45279f7dd0bde2b354aa3945ffd916751`.
`readelf` showed AArch64 `EXEC`, no interpreter or dynamic section, separate R, RX,
R and RW load segments, and an RW/non-executable GNU stack. `nm -u` printed nothing.
The link uses only the 13 handwritten assembly objects; dev-only C/libm are confined
to tests. A second output directory produced the same executable bytes. This proves
repeatability with this toolchain, not reproducibility across arbitrary toolchains.

### Numerical evidence

- `llm_expf`: 16,711,936 inputs, every 257th float bit pattern, maximum 0 ULP
  relative to `(float)glibc exp((double)x)`; special-value checks pass.
- Double `llm_exp`: 1.2 million sampled inputs, maximum 1 ULP relative to glibc;
  acceptance is at most 2 ULP.
- `llm_sincos`: 1.5 million sampled inputs including near quadrant boundaries,
  maximum absolute difference `1.11e-16`; acceptance is `2^-50`.
- Supplied RoPE table test: 12,288 entries, maximum 1 ULP from the run.c formula.
  M02-01 demonstrates why this result cannot be generalized to all accepted shapes.
- Operation-identical C comparisons: logits and KV bit-identical at all 16 GQA,
  8 MQA and 64 stories15M positions. These C references deliberately share production
  exponential/table operations, so they test operation ordering rather than provide
  an independent oracle for those math functions.
- Against pinned run.c: zero argmax mismatches. For stories15M, maximum absolute
  error versus the double oracle was `3.97e-5` assembly / `3.45e-5` run.c for logits,
  `1.11e-5` / `1.11e-5` for KV, and `1.65e-6` / `1.11e-6` for attention.
  The separate strengthened audit also passed the criterion locally at each position
  and for each layer's K and V rows.
- Greedy generation: all 64 steps reproduced the committed reference output,
  SHA-256 `32680de023a55d9eda57ec35c0a134eac7907285edf9b83827a946e2afaadfb5`.

## Verified findings

### M02-01 — Medium, blocking: RoPE compatibility bound fails on a valid model

**Locations:** `src/asm/rope.s:5`, `src/asm/rope.s:37` through the frequency and angle
calculation at line 54; `tests/harness/kernel_test.c:402` (table checker, bound at
line 413); acceptance requirement `PLAN.md:183`.

The plan requires each table entry to be within 2 ULP of run.c's float formula.
Replacing `powf(10000,e)` with float-rounded `exp(double(e)*ln(10000))` can choose
an adjacent float. The resulting frequency and phase differences are not bounded
by 2 ULP in the final sine/cosine for every accepted model.

**Reproduction:** `python3 reviews/m02_rope_repro.py` creates a valid legacy FP32
checkpoint with `(dim, hidden, layers, heads, kv_heads, vocab, seq_len)` equal to
`(150,1,1,1,1,1,112)`. Both actual assembly `llm_model_open` and `llm_state_alloc`
return zero. The file is 431,428 bytes and allocated state is 204,800 bytes. At
position 111, pair index 32, the sine table contains `0x1.a3996p-1`; run.c's formula
gives `0x1.a39966p-1`: **3 ULP**, absolute difference `1.78814e-7`.

The `--long` variant increases context to 28,621, still well inside the documented
domain. It is also accepted: file size 17,536,828 bytes, state 51,635,072 bytes.
At position 28,620 the sine comparison reaches 26,068,675 ULP, with values
`-0x1.20a2a4p-14` and `-0x1.05151ep-17`. The absolute difference is about `6.1e-5`;
the very large ULP count reflects proximity to zero. This is a reference-compatibility
failure, not evidence of a large absolute error or a generation-quality failure.

**Important numerical distinction:** the script also evaluates the power using
100-digit Decimal arithmetic at the exact FP32 exponent `float(64/150)`.
Assembly produces `0x1.9726fp+5`, glibc `powf` produces `0x1.9726f2p+5`.
Their distances from the high-precision value are approximately `1.90689853e-6`
and `1.90779874e-6`, respectively: assembly is closer in this case. Matching a
reference library and being closer to the mathematical function are different
requirements. This finding does not establish that assembly's power is less accurate.

**Required correction:** make the declared support domain, numerical policy and
implementation consistent, and retain this accepted-shape regression. If strict
2-ULP run.c compatibility remains required, demonstrate it over the declared domain.
If that policy is inappropriate, propose a justified replacement for review, with
independent high-precision and forward-pass evidence. A phase-aware absolute bound
should account for frequency error growing with position; sine/cosine ULP near zero
alone is a poor global accuracy metric. Do not merely increase the tolerance until
this test passes or require imitating an inferior reference rounding without rationale.

### M02-02 — Medium, blocking: accuracy comparison can accept invalid results

**Locations:** `tests/harness/kernel_test.c:299`–310 (`err_acc` / `err_ok`),
line 624 (`compare_step`, accumulating into shared `FwdStats`), and lines 693–697
(end-of-run acceptance). Related finite-value gap: lines 385–389 (sincos sweep).
The required per-position/per-tensor criterion is at `PLAN.md:189`–194.

Two independent weaknesses are reproduced by `m02_numeric_probes.py`, which includes
the actual committed comparison functions in a dev-only test program:

1. `err_acc` computes `fabs(NaN)`, then uses ordered `>` comparisons. These are false
   and leave the error maximum unchanged. For assembly `NaN`, reference `1`, double
   oracle `1`, the probe prints `nan_candidate_err_ok=1 e_asm=0 e_ref=0`.
   The helper alone declares an invalid output acceptable. A correlated NaN in the
   operation-identical oracle need not be caught by bit comparisons either.
2. Error maxima are pooled across positions and KV layers before acceptance.
   A first position with assembly/reference `100` and double `0`, followed by a
   position with assembly `10`, reference/double `0`, prints
   `bad_later_position_aggregate_err_ok=1`. The second position violates the local
   rule but is concealed by the first position's reference error. The same issue
   applies when unrelated K/V rows supply the pooled error budget.

The sincos sweep can likewise ignore NaNs through `fmax` and ordered comparisons.
This is a verified **gate reliability defect**. It does not mean current workloads
produced NaNs or failed a local accuracy limit: the strengthened independent audit
explicitly checked both and passed, as reported above.

**Required correction:** reject unexpected NaN/Inf in finite-workload comparisons,
including the reference and double-oracle sides. Enforce the acceptance bound on
fresh errors for each position's logits/attention and each layer's K and V rows;
retain aggregate maxima only for reporting. Make the mathematical sweeps fail on
unexpected nonfinite outputs. Add negative controls proving the comparators reject
poisoned results and a bad local position despite an earlier large reference error.
Keep explicit special-value tests separate, where NaN/Inf are intentional results.

### M02-03 — Low, nonblocking: numerical result wording exceeds the measurement

**Locations:** `tests/harness/kernel_test.c:323` and line 330,
`ARCHITECTURE.md:244`, `reviews/milestone-02-review-request.md:40`.
Quick-mode output labels at `tests/harness/kernel_test.c:368` and line 390 are also
hardcoded to full-sweep counts.

The expf experiment establishes agreement with float-rounded glibc **double** `exp`.
It does not independently certify correctly rounded mathematical expf at every
sample, because reference error and double rounding have not been ruled out by a
high-precision/interval oracle. Describe the actual oracle and measured 0-ULP result,
or supply stronger evidence if retaining the correctly-rounded claim. The full
test passes its stated at-most-1-ULP empirical gate; no expf defect is alleged here.
Quick mode actually uses 250,000 double-exp samples and 60,000 sincos loop iterations,
while printing 1.2M and 1.5M. Print executed counts so abbreviated runs are identifiable.

## Architecture, ABI, safety, and compatibility assessment

The scalar baseline and separation of production assembly from development C are
appropriate. Forward operation ordering follows pinned run.c: RMSNorm, attention
projections and RoPE, causal attention, output projection/residual, FFN norm,
SwiGLU and residual, final norm/classifier. GQA/MQA head selection and shared versus
unshared classifier paths pass differential tests and targeted mutation controls.
Precomputing RoPE removes transcendental work from the token loop, with explicit
memory and context limits; its accuracy policy needs the correction above.

Inspected non-leaf save/restore and stack layouts, including attention's 144-byte,
RoPE's 96-byte and forward's 208-byte frames. These maintain 16-byte alignment;
required integer registers and used callee-saved FP low halves are preserved.
No AAPCS64 violation was found by inspection or the ABI probes. Bulk math sweeps
call leaf functions directly; their sample counts are not ABI-probed call counts.

Token/position validation precedes forward mutations. State allocation accounts for
both RoPE tables with checked arithmetic and rejects contexts beyond `2^20`, keeping
angles below the sincos limit. Validated model dimensions/state allocation bound
the unchecked hot-loop strides. Low-level kernels assume the documented valid model,
compatible live state and caller-owned spans; this review does not claim safety for
arbitrary forged pointers or inconsistent structures. Ownership/unmapping behavior
remains covered by loader regressions and the expanded fault suite. No new memory
safety, integer-overflow or resource-leak defect was verified within these contracts.

The production instruction scan, Cortex-A53 assembly flags, and QEMU Cortex-A53
execution pass. The scanner's added zero-word executable case now participates in
its self-test. ELF inspection confirms executable code is separated from constant
data and writable state. These observations satisfy the tested static-link and ISA
checks; they do not constitute physical Raspberry Pi testing.

## Evidence artifacts and remaining limitations

- [Primary script](m02_validate.py) and [complete primary evidence](m02-candidate-evidence.txt).
- [Comparator/power probes](m02_numeric_probes.py) and [results](m02-numeric-probe-evidence.txt).
- [Valid-checkpoint reproduction](m02_rope_repro.py), [short/high-precision result](m02-rope-short-evidence.txt), and [long-context result](m02-rope-evidence.txt).
- [Finite-value audit](m02_finite_audit.py) and [results](m02-finite-evidence.txt).
- [Report artifact checks](m02_check_report.py) and [validation result](m02-report-validation.txt).

The original long-context log predates adding the Decimal diagnostic and changing
the script's default to the small reproduction; its configuration is reproduced by
`--long`. No saved evidence is a claim of a newly modified production implementation.

Physical Pi 3 testing, hardware RSS, latency and thermal behavior remain unavailable.
Sampled numerical sweeps, finite supplied workloads and 42 selected mutations are
not exhaustive proofs. The extra accepted-shape RoPE fixture isolates table behavior;
no generation-quality conclusion is drawn from its sparse weights. Model-weight
NaN/Inf rejection is not introduced as a new requirement. Tokenizer and sampling
remain test-only C pending Milestone 3. Existing M0/M1 verdict files are not changed
by this M2 review.

**Final verdict: REVISE.** Claude should resolve M02-01 and M02-02, qualify the
measurement wording, and submit the exact correction commit for independent review.
The passing baseline and stronger workload audits are retained as evidence; they do
not remove the accepted-shape counterexample or the committed checker's blind spots.
