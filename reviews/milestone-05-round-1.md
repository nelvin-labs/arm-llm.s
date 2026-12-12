# Milestone 5 — Cortex-A53 AdvSIMD optimization

**Verdict: REVISE. Round 1.**

- Reviewed commit: `c1076c98f0ab4cb2fbd79aca5bc3532bc528d01c` (`c1076c9`).
- Review date: 2026-11-30, UTC+10.
- Request: [milestone-05-review-request.md](milestone-05-review-request.md).

The optimized kernel passes the full production and scalar numerical suites and an
independent 45-configuration boundary/ABI audit. The committed A/B records support
the reported substantial speedup for the workloads actually executed. Approval is
held for four medium findings: two checks discard failure statuses, incremental
builds silently ignore changed kernel parameters, and the nominal 255-step native
workload stops after 222 forward calls rather than reaching the planned last position.
Three low findings concern benchmark input validation and documentation.

No critical/high issue or production matmul defect was verified. The complete
normal suite, independent probes and all 99 registered mutations have finished.

## Scope, provenance and environment

Read AGENTS, CLAUDE, PLAN, PROGRESS, ARCHITECTURE, README, Makefile, Git history,
the request, existing tests and the relevant pinned llama2.c reference. Reviewed
the implementation from the approved M4 code through `c1076c9`, including the
scaffolding commits, source diff, numerical oracles, guards, build selectors,
instruction scanner, board scripts and raw benchmark files. Only `kernels.s`
changed under production `src/asm`; attention remains the approved scalar code.
Unchanged subsystems retain prior inspection and receive full regression testing.

The source tree initially was clean at the requested SHA. Builds/tests ran in a
local offline clone at `/tmp/arm-llm-m05-review-chkqgm1n/checkout` under Ubuntu
WSL2, with GNU binutils 2.42, AArch64 GCC 13.3.0 and QEMU 8.2.2,
`-cpu cortex-a53`. Reference commit:
`350e04fe35433e6d2941dce5a1f53308f87058eb`. Model SHA-256 was verified before
copying: `cd590644d963867a2b6e5a1107f51fad663c41d79c149fbecbbb1f95fa81f49a`.
Reference C is compiled from its pinned Git blob. No network or physical Pi access
was used by this reviewer; native results below are audited repository-supplied
records, rather than personally repeated hardware measurements.

All reviewer files are under `reviews/`; fixtures, variants and intentional fault
substitutions are in WSL `/tmp`. Production code, committed tests, project
instructions, benchmark records, previous verdicts and Git configuration/history
were preserved. No commit, push or publication occurred. AGENTS already contains
the reviewer responsibilities. The educational guide is deferred pending approval.

## Commands and independently observed results

[m05_validate.py](m05_validate.py) creates the exact-commit checkout and executes:

```bash
make clean
make test
make debug
aarch64-linux-gnu-readelf -h -lW -d build/arm-llm
aarch64-linux-gnu-nm -u build/arm-llm
make BUILD=build/repro build
```

All exited zero. The separately checked clean/test calls implement the requested
`make clean && make test` sequence without deleting the user's build directory.
[Primary log](m05-candidate-evidence.txt) contains the commands and actual output.

| Check | Independent result |
| --- | --- |
| Smoke / M0 gate / pinned fixture | Pass / 20 passed / stdout unchanged |
| ISA self-test / production scan | 38 forbidden forms and 9 defective executables rejected; production passes |
| Unit / fault injection | 766 / 48 passed, zero failed |
| Production numerical suite | 1096 passed, zero failed; 510 ABI-checked calls |
| Frozen scalar numerical suite | 1100 passed, zero failed; 510 ABI-checked calls |
| Scalar provenance / scalar CLI fixture | Pass / exact fixture match on the healthy run |
| Tokenizer-sampler / generation-clock / ownership-signals | 78 / 104 / 289 passed, zero failed |
| CLI | 105 passed, zero failed |
| Touched RSS / generating 32 tokens | 72,148 / 69,312 KiB including QEMU; below 131,072 KiB gate |
| Debug / separate-directory rebuild | Pass / byte-identical production binary |
| Additional matmul configurations | 45/45 pass; 72,360 guarded, ABI-checked calls |
| Recorded native A/B summaries | 19/19 independently recomputed, with complete pairs and consistent decisions |
| Local free-running `-n 255` outputs | Both builds exit zero; identical 813 bytes and recorded hardware digest |
| Registered mutations | 99/99 detected; no setup/build failures or unexpected timeouts |

Production ELF: **211,712 bytes**, SHA-256
`4dfcd6d55a7a69ae47d453459dfc083fddce6c7299f3ea3e7b1d50f19dec11bb`.
It matches the prefix identifying the measured M5 binary. The logged link uses
GNU ld directly, exactly 18 assembly objects, `-static -z separate-code
-z noexecstack`, and no libraries. `readelf` reports no interpreter/dynamic
section, `nm -u` no undefined symbols; code/constants/data and stack permissions
remain separated. Test-only C/UBSan/instrumented binaries are separate artifacts.

### Numerical and architectural assessment

The summation-order change is explicit and was planned before implementation.
The production C model uses the declared accumulator/lane/combine/tail order;
the frozen scalar path retains the original run.c-order checks. The production
forward pass is checked bit-for-bit against its full C model at 16+8+64+256
positions, and independently against scalar/double errors per position and tensor.
Finite-value checks remain active. Teacher forcing follows the scalar choice,
and the argmax exception compares the scalar winner with the token actually chosen
by production; its A/B-near-tie/C-wrong-choice negative control is meaningful.
No fixture was rewritten. Both full suites report zero unexplained argmax differences.

[m05_matmul_probe.c](m05_matmul_probe.c) supplies a separate partition-first oracle:
it finishes each accumulator/lane's strided subsequence rather than simulating the
assembly's unrolled vector loop. [m05_variant_audit.py](m05_variant_audit.py) builds
all 42 legal A/U/R combinations with PF=0 and three prefetch combinations. Each
executes 1,608 calls with eight independently mixed guard placements, read-only
inputs, zero dimensions, long/odd sizes, row remainders, finite random data,
subnormals, cancellation/overflow/nonfinite inputs, and AAPCS64 canaries.
[Variant log](m05-variant-evidence.txt): 45/45 pass. Finite results require exact
bits; the additional probe treats two NaNs as the same class. The committed tests
also enforce exact bits on their specific nonfinite controls; the added probe does
not establish equality of every possible NaN payload.

Source inspection confirms vector k maps to accumulator k mod A; U is a multiple
of A, so grouped iterations preserve that assignment. Residual vectors are counted
before each load. Row-block remainder and scalar tail paths preserve row strides.
The leaf function saves/restores d8–d15 in a 64-byte aligned frame, does not use
callee-saved x19–x28, and keeps x29/x30 intact. The d=0 return touches no buffers.
The default production path adds no allocation or unchecked tensor-size source.
The full executable-byte scan and A53 assembler restriction both pass.

### Native evidence audited, not remeasured

[m05_benchmark_audit.py](m05_benchmark_audit.py) validates every A/B CSV's 20 rows,
10 unique complete pairs, positive finite rates/times, clock readings within the
recorded 1.4 GHz tolerance, zero throttle flags, output hashes and decisions, then
recomputes the medians independently. [Benchmark log](m05-benchmark-evidence.txt)
matches all 19 committed summaries, including deliberate drops below the 3% rule.

| Recorded final workload | Scalar median | AdvSIMD median | Ratio / pairs |
| --- | --- | --- | --- |
| `-n 64` | 16.420647 tok/s | 35.541218 tok/s | 2.1644×; 10/10 favor AdvSIMD |
| `-n 255` cap, actually 222 forward calls | 15.719238 tok/s | 32.341798 tok/s | 2.0575×; 10/10 favor AdvSIMD |

Final records span 44.0–49.9 °C and 47.2–53.2 °C respectively, with no flagged
runs. The second workload's source outputs are independently reproduced under
QEMU by both uninstrumented builds: SHA-256
`aed31b5dccc53ec57b969b614bb701d6c270b30bb2d9eb75061af2360b4e2658`.
This supports the observed comparisons, subject to M05-04. It does not establish
the unexecuted tail's performance. The full M6 benchmark remains future work.

## Findings and required corrections

### M05-01 — MEDIUM — Scalar fixture check ignores emulator failure

**Verified.** `Makefile:191–194` checks the exit status of cmp in a pipeline without
pipefail, so a scalar executable that writes the right fixture and then fails can
make `make scalar` succeed. This weakens the new reference safeguard and repeats
the failure-status problem previously fixed in the CLI reference tests.

Reproduction: [m05_scalar_gate_probe.py](m05_scalar_gate_probe.py) uses the actual
scalar target. Its private QEMU wrapper passes the scalar kernel harness through
real QEMU in documented quick mode, then emits the exact fixture for the scalar
CLI and exits 37. Both the healthy control and this failed-emulator case return
`MAKE_EXIT=0` and print the success message. [Scalar-gate log](m05-scalar-gate-evidence.txt).
The ordinary complete scalar suite was separately run without this substitution.

**Correction:** require the emulator to exit zero as well as requiring an exact
stdout match. Use a checked temporary output file or correctly checked Bash
pipeline statuses. Add controls for correct stdout/nonzero exit, incorrect stdout/
zero exit, and correct stdout/zero exit; only the last should pass.

### M05-02 — MEDIUM — Variant checker ignores failed ISA scans

**Verified.** `tools/mm_variants.sh:30–32` captures a pipeline ending in tail and
ultimately returns only the kernel-suite status. An ISA rejection is printed but
does not fail the variant check. Its header promises both checks must pass before
timing a variant.

[m05_gate_probe.py](m05_gate_probe.py) runs the unchanged script in a private
fixture with controlled prerequisite tools. Its healthy case returns zero;
kernel failure returns one; **ISA_RC=1 with KERNEL_RC=0 still gives GATE_EXIT=0**.
[Gate log](m05-gate-evidence.txt). This is a status-propagation test; fake tools do
not substitute for the independent real production and 45-variant checks.

**Correction:** capture and require successful completion of both the kernel test
and ISA checker. Adding pipefail alone is insufficient if the returned status is
then discarded. Add a negative control that makes the scanner fail while all
other prerequisites succeed, and require the overall check to fail.

### M05-03 — MEDIUM — Existing builds silently ignore changed MM parameters

**Verified.** `Makefile:14–20,58–59` uses MM_* command-line values in assembler/test
flags but only makes kernels.o depend on the Makefile timestamp. Changing the
effective values without editing Makefile leaves an existing binary untouched;
even invalid values can return success without reaching assembler validation.

The private parameter fixture in [m05_gate_probe.py](m05_gate_probe.py) executes:

```bash
make -s MM_ACC=1 MM_UNROLL=1 build
make -s MM_ACC=2 MM_UNROLL=2 build
make -s BUILD=build/fresh MM_ACC=2 MM_UNROLL=2 build
make -s MM_ACC=3 MM_UNROLL=3 build
```

The first two binaries are identical (`39b47575...`); the fresh A2 binary is the
correct `4dfcd6d5...`; the invalid A3 request exits zero. Thus the requested
configuration need not describe the produced binary. Separate directories used by
the committed benchmark scripts avoid this particular failure; no existing A/B
record is rejected merely because this general build defect exists.

**Correction:** track effective parameters in an appropriate per-build dependency
or enforce configuration-specific directories and reject conflicting reuse.
Ensure affected test oracles rebuild consistently. Test valid-to-valid, valid-to-
invalid and variant-to-default transitions in the same directory, plus fresh builds.

### M05-04 — MEDIUM — The 255-step timing workload stops at 222 positions

**Verified measurement/plan gap.** `tools/pi_ab.sh:33` fixes the prompt to
"Once upon a time" and supplies a maximum step count. `src/asm/generate.s:5,98`
correctly stops at BOS. However `PLAN.md:665–669` explicitly requires the attention
keep decision on a 255-token workload exercising **every position 0..254**.

[m05_forward_count.c](m05_forward_count.c) links private counters around the real
forward/exit calls, preserving the production generation logic.
[m05_count_workload.py](m05_count_workload.py) runs the same `-t 0 -n 255` command
on both production and scalar builds. Both execute **222 forward calls**, positions
0..221, and retain the exact 813-byte output hash recorded in the hardware logs.
[Workload log](m05-workload-evidence.txt). Instrumented QEMU timing is not used as
performance evidence. The finding concerns workload coverage, not a bug in stopping
generation when the model produces its stop token.

**Correction:** identify a deterministic workload verified to reach all planned
positions and repeat the affected long-context native comparison, including the
attention decision that depends on that coverage. Record actual executed steps
alongside the requested limit, and correctly label the existing capped workload.
Preserve the raw records and report the workload change. The current 2.0575×
comparison remains valid for its actual 222-step run; it cannot establish the
performance of the missing last 33 positions or justify that planned criterion.

### M05-05 — LOW — Summary can declare KEEP from one pair

**Verified; nonblocking by itself for the existing complete data.**
`tools/ab_summary.py:25–29,39` accepts any positive number of complete pairs and
uses 80% of that number, rather than enforcing the written ten-pair minimum.
Taking only the first pair of `final-n64.csv` prints `1/1 pairs` and `KEEP`.
The unchanged ten-pair positive control also passes. See [gate log](m05-gate-evidence.txt).
All 19 real A/B files were independently checked and contain ten complete pairs.

**Correction:** validate the sample minimum and unique pairing before KEEP;
also reject duplicate/missing-label records and invalid numeric data rather than
allowing silent overwrite or medians from unpaired runs. Add one-pair, incomplete,
duplicate and valid ten-pair controls. An insufficient dataset should be explicitly
inconclusive or invalid, not KEEP.

### M05-06 — LOW — Development stream benchmark indexes beyond t[64]

**Verified dev-tool memory defect.** `tests/bench/stream_read.c:52,65–76` caps data
collection at 64 iterations but sorts using the unchecked original reps value.
With `stream_read 1 65`, t[64] is accessed outside the array.

[m05_stream_probe.py](m05_stream_probe.py) compiles the exact file as an isolated
static AArch64 dev executable with `-fsanitize=undefined,bounds
-fno-sanitize-recover=all`. The 1 MiB/1-repeat positive case exits zero; the
65-repeat case exits one with `stream_read.c:73:26: runtime error: index 64 out
of bounds for type 'double [64]'`. [Bounds log](m05-stream-evidence.txt).
No sanitizer or compiled C is linked into production, and the recorded default
seven-repeat runs are not shown to be affected.

**Correction:** validate or consistently clamp the repeat count before all uses;
reject zero/negative counts. Also validate positive MiB and checked allocation/
element arithmetic. Add bounded dev-tool cases at 1,64,65 repeats and invalid sizes.

### M05-07 — LOW — Recorded memory units and cooldown differ from the documentation

**Verified documentation mismatches.** `bench/m5/step2-native-rss.txt:1–2` records
61,264 and 63,440 KiB. These are **59.828125 and 61.953125 MiB**, respectively.
`ARCHITECTURE.md:215`, `PROGRESS.md:13,36,71–72` and the request instead call them
61.3/63.4 MiB, and the overall peak summary uses the smaller workload. The raw
figures still pass the 128 MiB budget comfortably; this is not a memory-budget
failure. Arithmetic is reproduced in the [benchmark audit](m05-benchmark-evidence.txt).

`PLAN.md:617` additionally specifies cooldown below 45 °C, while
`tools/pi_ab.sh:14,27` actually uses 48 °C. The final CSVs include pre-run
temperatures above 45 °C. The clock/throttle data remain acceptable for the
observed comparisons, but the procedure is not exactly the written one.

**Correction:** convert KiB with 1024, state the maximum over the measured
workloads, and document the actual cooldown/deviation. Preserve raw records;
do not relabel emulator figures as native evidence or silently rewrite the protocol.

## Reproduction and handover

In WSL, from the source repository:

```bash
python3 reviews/m05_validate.py --hold
# Separate WSL shell, once the required temporary objects/binaries exist:
tree="$(sed -n 's/^M05_WORKSPACE=//p' reviews/m05-candidate-evidence.txt)/checkout"
python3 reviews/m05_gate_probe.py "$tree"
python3 reviews/m05_variant_audit.py "$tree"
python3 reviews/m05_scalar_gate_probe.py "$tree"
python3 reviews/m05_benchmark_audit.py "$tree"
python3 reviews/m05_stream_probe.py "$tree"
python3 reviews/m05_count_workload.py "$tree"
```

Run dependent probes after the normal build and sequentially when reproducing the
whole session. The evidence files retain actual exit codes and controlled-failure
outcomes. A review driver exiting zero can mean its expected defect was reproduced;
it does not turn a false-passing project gate into correct behavior.

The mutation driver [m05_mutation_audit.py](m05_mutation_audit.py) imports the exact
99 candidate tuples, uses four independent temporary builds and stops at the first
meaningful detecting existing harness/positive-checked CLI control. Build/setup
errors and unexpected timeouts do not count. This is a staged independent audit,
not a claim to execute the canonical every-suite-on-every-mutant schedule.
All **99/99** were detected. The only outer timeout is mutant 13's intended FIFO
hang. Retargeted matmul mutant 25 and new mutants 92–99 all fail kernel-harness
assertions with exit 1; their [exact diagnostics](m05-new-mutant-assertions.txt)
are preserved. The final [artifact check](m05-artifact-check.txt) verifies all
evidence completion markers, unique detections, scalar Git-blob provenance,
unchanged source/binary, reviewer-script syntax and report links.

## Remaining limitations and final verdict

The additional tests do not prove every numerical input, descriptor behavior or
hardware condition. The error floor remains an engineering acceptance budget,
not a mathematical forward-error proof; the table of maxima does not establish
that every individual tensor row is more accurate. Native raw measurements were
audited, not independently rerun. M6 cold/warm cache, load/first-token time,
reference-C comparisons and formal performance characterization remain pending.

**Final verdict: REVISE.** Correct M05-01 through M05-04 before approval. Address
the low findings in the same revision or document their disposition. Claude should
write `reviews/milestone-05-responses.md` and request re-review of the exact corrected
SHA with new regression controls and the affected native evidence. Existing correct
kernel results and substantial measured gains do not resolve the identified gates,
build-configuration mismatch or missing long-workload coverage.
