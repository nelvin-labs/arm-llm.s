# Milestone 2 — Scalar kernels and transformer forward pass

**Verdict: APPROVED. Round 2.**

- Reviewed Git commit: `cbbc95bda3906d2b06cc3a3ff0cbc56bb8e1e709`.
- Review date: 2026-11-29, UTC+10.
- Request: [milestone-02-review-request.md](milestone-02-review-request.md).
- Implementation responses: [milestone-02-responses.md](milestone-02-responses.md).
- Previous review: [milestone-02-round-1.md](milestone-02-round-1.md), preserved
  byte-for-byte from the report committed in this candidate.

The two blocking round-1 findings are resolved. Independent full-suite execution,
additional boundary checks and the complete 43-mutant run pass. The revised RoPE
policy and local forward-error budget are accepted for this scalar baseline with
the limits stated below. One low-severity documentation overstatement remains;
it does not affect the implemented acceptance checks or block this approval.

## Scope and environment

Reviewed `AGENTS.md`, `CLAUDE.md`, the updated request and responses, PLAN,
ARCHITECTURE, PROGRESS, README, Makefile, Git history, tests, and the diff from
`3d4ef84475abbd17cf62bf407b13d2d33849cf99`. The only production-source change in
this correction is `src/asm/rope.s`; the remaining changes cover tests, numerical
policy, documentation and saved first-round review artifacts. The unchanged
forward/kernels, state sizing, calling conventions and production link composition
retain the first-round inspection and were exercised again for regressions.

The starting working tree was clean at the exact requested SHA. All builds were
performed in an offline local clone at
`/tmp/arm-llm-m02r2-review-5ij2vbfz/checkout`, under Ubuntu WSL2. The reference was
locally cloned and detached at `350e04fe35433e6d2941dce5a1f53308f87058eb`.
The existing stories15M model was SHA-256 verified before copying:
`cd590644d963867a2b6e5a1107f51fad663c41d79c149fbecbbb1f95fa81f49a`.
No fetch or network access was used.

Toolchain: GNU binutils 2.42, AArch64 GCC 13.3.0, QEMU AArch64 8.2.2,
`-cpu cortex-a53`; same Ubuntu WSL2 installation used for round 1. Production is
assembled by direct GNU `as -mcpu=cortex-a53` and linked by direct GNU
`ld -static -z separate-code -z noexecstack`. C/libm, including binary128 math,
are development-only.

Reviewer changes consist of this report, its archived predecessor, and new scripts
and evidence under `reviews/`. Educational material was added to
`../ARM64-LLM-Study/`, as required by AGENTS. Production sources, committed tests,
implementation responses and project instructions were not modified. No commit,
push, Git configuration or history change was performed.

## Commands executed and observed results

Run in WSL Ubuntu from the repository root:

```bash
python3 reviews/m02r2_validate.py
python3 reviews/m02r2_probes.py
python3 reviews/m02r2_check_report.py
```

The first script creates its own exact-commit checkout and writes
[m02r2-candidate-evidence.txt](m02r2-candidate-evidence.txt). It sequentially runs
`make clean` and `make test`, stopping on any failure, equivalent to
`make clean && make test`. It then runs:

```bash
make debug
aarch64-linux-gnu-readelf -h -lW -d build/arm-llm
aarch64-linux-gnu-nm -u build/arm-llm
make BUILD=build/repro build
python3 tools/mutation_test.py . build/test/models /tmp/arm-llm-m02r2-review-5ij2vbfz/mutants
```

All completed with exit zero. The final isolated candidate Git status was clean.
The saved log contains the exact commands, tool versions and actual suite output;
it ends with `M02R2 CANDIDATE CHECKS COMPLETED`.

| Check | Independently observed result |
| --- | --- |
| Smoke / M0 gate regressions | Pass / 20 passed, 0 failed |
| Reference fixture | Pinned inputs verified; greedy stdout identical |
| ISA scanner self-test | 27 forbidden forms and 9 single-defect executables rejected; allowed set clean |
| Production ISA scan | Pass, executable bytes decode to allowed Cortex-A53 instructions |
| Unit | 766 passed, 0 failed; 200,553 ABI-checked calls |
| Fault injection | 39 passed, 0 failed |
| Full numerical suite | 431 passed, 0 failed; 208 ABI-checked calls |
| CLI | 48 passed, 0 failed |
| Touched peak RSS | 71,932 KiB, including QEMU overhead, below 262,144 KiB gate |
| Debug build | Pass |
| Separate production rebuild | Byte identical |
| Full mutation suite | 43/43 killed; no setup/build failures |
| Added comparator/RoPE probes | 30 passed, 0 failed; 4 additional ABI-checked table calls |
| Temporary diagnostic harness | 424 passed, 0 failed; all 64 stories15M forward positions retained |

The FIFO mutant was caught by the unit timeout and CLI. Its deliberate blocking
behavior accounted for the final mutation-run wait. All 19 numerical mutants,
including the new `RoPE angle rounded to float`, were killed by kernels.

Production executable: 171,208 bytes; SHA-256
`ccabc8cf845b2a637342aba906a33a2083fddf3637662e0c01d49d4a1a4ee3b2`.
ELF inspection showed AArch64 EXEC, four separate R/RX/R/RW load segments, an RW
non-executable GNU stack, no interpreter and no dynamic section. `nm -u` printed
nothing. Its link inputs are the same 13 handwritten assembly objects. A fresh
output directory reproduced identical bytes with this toolchain.

### Numerical results

- expf: 16,711,936 inputs, 0 ULP and zero disagreements against
  `(float)glibc exp((double)x)`; wording now correctly identifies the oracle.
- Double exp: 1,200,000 inputs, maximum 1 ULP against glibc; limit is 2 ULP.
- Sin/cos: 1,500,000 inputs, maximum absolute error `1.11e-16` against glibc;
  no nonfinite results on finite inputs; limit is `2^-50`.
- All 1,480 local forward checks passed, with no nonfinite values or argmax
  mismatches. Logits and KV were bit-identical to the operation-identical C
  implementation at all 16 GQA, 8 MQA and 64 stories15M positions.
- Stories15M maximum absolute errors versus the double oracle: logits
  `3.65e-5` assembly / `3.45e-5` run.c; KV `8.59e-6` / `1.11e-5`;
  attention `1.23e-6` / `1.11e-6`.
- All 64 greedy steps reproduced the committed text fixture byte for byte:
  SHA-256 `32680de023a55d9eda57ec35c0a134eac7907285edf9b83827a946e2afaadfb5`.

| Full RoPE shape | Entries checked | Maximum absolute error vs binary128 | Largest run.c discrepancy / compatibility bound |
| --- | --- | --- | --- |
| stories15M, head 48, context 256 | 12,288 | 2.98e-8 | 0.26 |
| Real loaded head-150 checkpoint, context 112 | 16,800 | 2.98e-8 | 0.28 |
| Head 150, context 28,621 | 4,293,150 | 2.98e-8 | 0.54 |
| Head 128, context 4096 | 524,288 | 2.98e-8 | 0.22 |
| Head 2, context 2^20 | 2,097,152 | 2.98e-8 | approximately zero |

Values are rounded as printed by the harness; these are measured maxima, not
formal universal error guarantees.

## Disposition of round-1 findings

### M02-01 — Medium, previously blocking: resolved by implementation and policy correction

`src/asm/rope.s:40`–63 now calculates `theta = exp(-(2j/head_size)*ln(10000))`
and `angle = pos*theta` in double, evaluates sin/cos in double, then rounds the
stored entries to FP32. The former float exponent/power/reciprocal/product chain
has been removed. The revised accuracy check at `tests/harness/kernel_test.c:480`
uses independent `powl/sinl/cosl`; the additional probe confirms AArch64
`LDBL_MANT_DIG=113` and `LDBL_MAX_EXP=16384`.

Accepted accuracy criterion: `abs(error) <= 2^-25 + abs(angle)*2^-45` against
binary128, separately from the phase-scaled run.c compatibility criterion
`12*2^-24*abs(angle) + 2^-22`. Float output rounding and phase error are now
explicitly distinguished. The sine/cosine derivative bound makes an absolute
phase-based budget appropriate; a near-zero ULP comparison did not serve that goal.
This is an approved policy change, not a claim of preserving the old 2-ULP contract.

The original accepted head-150 checkpoint is now generated and loaded normally.
Additional independent sampling covered heads 6, 14, 254 and 46 at contexts
1,048,576; 65,537; 16,385; and 1025 respectively, checking 25,934 table values.
All production and oracle values examined were finite, both bounds passed, and
the maximum sampled accuracy error was below `2.98e-8`. Head 6 at maximum context
also exercises nontrivial frequencies, beyond the committed head-2 endpoint test.
Four direct table calls passed ABI probes.

### M02-02 — Medium, previously blocking: resolved; revised local floor accepted

At `tests/harness/kernel_test.c:303`, NaN/Inf on any forward-comparison side now
increment a failure count. `local_ok` at line 329 creates fresh errors for each
comparison. `compare_step` at line 772 enforces logits per position, K and V
per layer/position, and attention per head/position; final acceptance checks local
violation counts instead of pooled maxima. The sincos sweep also fails on
unexpected nonfinite production results. Negative controls at line 346 cover the
prior NaN and pooled-error reproductions.

The extra probe independently tested NaN, positive infinity and negative infinity
on each of the three sides, matching NaNs, exact zero, a nonzero result against
an exact-zero oracle, and a large preceding aggregate. All behaved as required.
At unit scale with an exact reference, error `1.52588e-5` is accepted and the next
FP32 step, `1.5378e-5`, is rejected, confirming the actual floor boundary.

**Response to the requested policy question:** accept `2^-16` (about 15.26 ppm)
as an explicit local infinity-norm error budget for this scalar baseline. It is
broader than the former `1e-6` floor. The temporary diagnostic harness preserved
all candidate checks and confirmed four attention rows fail the previous floor;
it did not suppress those observations or change acceptance to obtain a pass.
The other independent numerical, operation-order and generation gates remain
essential to this decision. A 1e-3 error against an exact reference is rejected.

The `sqrt(n)*u` discussion is a heuristic requiring rounding/conditioning
assumptions; it does not derive a rigorous transformer-wide error bound. Likewise,
`n*u` alone is not a universal relative forward-error bound for a dot product
with cancellation. Treat the chosen coefficient as an engineering policy, not
a proof that every model, context or row is within a fixed ratio of run.c.
Reassess it when changing model workloads, precision or reduction order.

### M02-03 — Low: resolved

`tests/harness/kernel_test.c:384` now states its actual expf oracle and reports
disagreements without asserting correct rounding. The double-exp and sincos
sweeps print executed counts. The independently executed quick diagnostic run
printed 65,536 expf inputs, 250,000 double-exp inputs and 60,000 sincos inputs;
the full run printed its full counts. Architecture wording is correspondingly
qualified. No correctly-rounded mathematical expf proof is claimed by this review.

## New finding

### M02-04 — Low, nonblocking: ratio of maxima described as an everywhere ratio

**Locations:** `ARCHITECTURE.md:357`–359 and
`reviews/milestone-02-responses.md:97` (the sentence beginning “The two
implementations…”); related summary at `PROGRESS.md:35` should remain explicitly
about maxima. Statistic implementation: `tests/harness/kernel_test.c:338`–340.

The reported largest local relative errors are computed independently for each
implementation. Dividing those maxima cannot establish that assembly and run.c
errors are within 1.4x at every row. The diagnostic run records an actual workload
comparison with assembly error `1.10509535944e-6` and reference error
`1.00533616737e-7`: ratio **10.9922969**, while the accepted local budget is
`1.2063902706e-5`. Other workload ratios recorded are 3.45, 4.58 and 5.90.
These rows pass the declared budget; this is a wording defect, not a new numerical
acceptance failure.

**Reproduction:** run `python3 reviews/m02r2_probes.py`; see workload
`STRICT_OLD_FLOOR_FAIL` records in its log. The first two such records are deliberate
negative comparator controls, not model failures. The subsequent four are actual
forward rows, before their associated model summaries.

**Recommended correction:** say that the separately reported maxima have a ratio
of at most about 1.4 across the measured model/tensor categories. Remove the
“everywhere” inference and avoid equating this statistic with a per-row ratio proof.
Document the 15.26-ppm floor as the deliberate numerical allowance it is.

## ABI, ISA, memory safety and regressions

The updated RoPE frame remains 96 bytes, preserving x19–x24 and d8–d9 and keeping
16-byte stack alignment. Double values live in d8/d9 across calls whose leaf math
implementations use caller-saved registers. The other non-leaf frame/save layouts
are unchanged from round 1. ABI probes, including the four extra direct table calls,
found no violation.

Conversions of validated dimensions to double are exact for their integer range;
`2*j` and table indices remain within the validated sizing contract. State allocation
still checks both table sizes and the context cap before construction. No production
ownership, syscall or resource-management change was made. Unit, fault, CLI, ISA,
RSS and earlier numerical mutation regressions passed; no new memory safety,
integer-overflow or cleanup defect was verified within valid model/state contracts.

Production uses no unsupported instruction found by the scanner and runs under
QEMU's Cortex-A53 model. The new double `fnmul` is compatible with this target.
Static assembly-only link requirements, separated executable/data mappings and
non-executable stack were independently confirmed as described above.

## Evidence and limitations

- [Candidate validation script](m02r2_validate.py) and [full evidence](m02r2-candidate-evidence.txt).
- [Independent boundary/diagnostic script](m02r2_probes.py) and [probe evidence](m02r2-probe-evidence.txt).
- [Artifact checks](m02r2_check_report.py) and [validation result](m02r2-report-validation.txt).
- [Study guide](../../ARM64-LLM-Study/02-Scalar-Numerical-Engine.md), kept outside the repository.

The old `m02_validate.py`, `m02_numeric_probes.py` and `m02_rope_repro.py` deliberately
refer to the first-round SHA and workspace logs. Running them literally does not
review the new candidate, contrary to the request's suggested shortcut. They were
preserved as historical evidence; the new `m02r2_` scripts target this candidate
explicitly. In particular, success now means meeting the revised RoPE policy, not
removing every difference from run.c's original float formula.

Physical Raspberry Pi validation, native RSS, performance, cache/bandwidth behavior
and thermals remain pending. QEMU results establish functional evidence only.
Repeatable bytes are demonstrated with the installed toolchain, not across toolchain
versions. Sampled math checks and the binary128 library oracle are not exhaustive
correct-rounding proofs; finite workloads and 43 selected mutants are not complete
memory-safety proofs. Operation-identical C shares some numerical components and
must be read alongside independent math/run.c/double checks. Tokenizer/sampling and
production generation are still Milestone 3 work. M0/M1 canonical verdicts are unchanged.

**Final verdict: APPROVED** for Milestone 2 at
`cbbc95bda3906d2b06cc3a3ff0cbc56bb8e1e709` under the revised documented acceptance
policy. No blocking correction remains. Address M02-04 in documentation cleanup;
this approval neither authorizes Codex to publish nor claims physical board validation.
