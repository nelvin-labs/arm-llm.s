# Milestone 6 - benchmarking: independent review, round 2

**Verdict: APPROVED.**

- Reviewed commit: `1a33c6957921f86a59d29f749be7e7ad7424ef34`.
- Date: 2026-12-03, UTC+10.
- Request: [milestone-06-review-request.md](milestone-06-review-request.md).
- Implementation answers: [milestone-06-responses.md](milestone-06-responses.md).
- Previous review: [round 1](milestone-06-round-1.md), REVISE at
  `aa202c2a3669b609fa89ee0358a96a4b2a83d536`.

All eight round-1 findings have been corrected and pass directed independent
checks. No new implementation defect has been verified in this review.
The clean exact-commit regression, build reproducibility checks, and both summary
regenerations pass independently. All seven acceptance criteria are supported
within the request's expressly permitted record-based hardware-review scope.

## Scope and environment

Reviewed the exact candidate diff against `aa202c2`, each response, and the
applicable AGENTS.md/CLAUDE.md constraints, M6 plan, progress, architecture,
README, Makefile, test definitions, prior report, and pinned reference behavior.
The implementation changes are dev-only Python/Bash tools and documentation.
Production `src/`, Makefile, assembly trace wrappers, numerical replays, full and
pilot native records, and generated benchmark summaries are unchanged. I
separately checked that `src/` still has no diff from `9403e58`.

The clean build uses a detached offline checkout at
`/tmp/arm-llm-m06r2-review-atm3w45h/checkout`. The llama2.c reference is separately
cloned locally and checked out at
`350e04fe35433e6d2941dce5a1f53308f87058eb`; the model checksum is verified before
being linked into the checkout. There is no reference/model update.

- Ubuntu 24.04 WSL2, x86-64, kernel `6.6.87.2-microsoft-standard-WSL2`.
- AArch64 GCC 13.3.0, binutils 2.42, QEMU 8.2.2, `-cpu cortex-a53`.
- Python 3.12.3 for validation and independent probes.
- Model SHA-256:
  `cd590644d963867a2b6e5a1107f51fad663c41d79c149fbecbbb1f95fa81f49a`.
- Tokenizer SHA-256:
  `50a52ef822ee9e83de5ce9d0be0a025a773d019437f58b5ff9dcafb063ece361`.

Reviewer changes are this report, the archived round-1 report, and supporting
`reviews/m06r2-*` fixtures/logs. Production code, existing tests, board records,
Git identity/configuration, commits, and remote state were not modified.

## Disposition of all round-1 findings

Severities below are the historical round-1 grades. All eight are **closed**.

| ID | Prior severity | Verified correction and evidence |
| --- | --- | --- |
| M06-01 | Medium | `tools/m6_summary.py:61`, `69`, `153-198`: finite measurements, plain nonnegative integer counts, positive wall/rate/RSS and a rounding allowance for CPU time. The revised healthy control passes; infinity, NaN and negative resources are refused for their intended reasons. Additional zero-RSS, fractional-count, negative-CPU and flagged-NaN-wall probes are refused. |
| M06-02 | Medium | `tools/pi_m6_bench.sh:72`, `79-98`, `129-145`, `163-168`: both clock reads and wall calculation checked; governor set/restore read back on every CPU; restore precedes CSV publication; EXIT cleanup keeps failure status. Healthy cells restore both CPUs. Failing/silent/CPU-1-only restore, malformed time, failed second read and backward wall time produce nonzero status and no completed CSV. Clock failures restore the governor. |
| M06-03 | Medium | `tools/pi_m6_run.sh:95-100`: only pgrep status 1 permits launch. Independent SSH 255, missing-pgrep 127 and existing-session 0 probes all return nonzero and send no `nohup` command. Successful detached execution still passes the ordinary controls. |
| M06-04 | Medium | `tools/m6_summary.py:240-277`: exact normalized event groups, unique names, integer counts, positive runtime, finite percentage and 100% running. Healthy complete G1 and G2 fixtures pass. Missing/duplicate events, duplicate aliases, invalid running times and infinite percentage are refused for their intended reasons. |
| M06-05 | Medium | `tools/m6_summary.py:76-88`, `177-181`, and `tools/pi_m6_bench.sh:154-156`: flags are derived independently from probes, including nominal frequency and numeric throttle bits. Inconsistent flags are refused. Exactly 1 MHz is the exclusion boundary; a just-inside reading is allowed. Correctly flagged single runs remain usable when at least 80% of the cell is valid. Padded-zero and uppercase hexadecimal words behave correctly. |
| M06-06 | Low | `tools/m6_trace.py:80-83`, `95-104`: counts agree with record lengths before allocating ranges; sample indices are bounded before indexing. The original index-999 probe and additional negative/zero/huge indices raise `TraceError`, never `IndexError`. The self-test rejects 17 defective traces. |
| M06-07 | Low | `PLAN.md:766` names `w3.txt`; `PROGRESS.md:14`, `146-156` scopes the RSS claim to the 360 timing/trace runs, 90 per build, and explicitly identifies the 72 counter rows as RSS-unmeasured. The underlying values are unchanged. |
| M06-08 | Low | `tools/m6_qemu_check.sh:61-63`: hash-command status and a 64-hex result are checked before appending the row. The independent healthy control emits 12 well-formed rows and exits 0. A failing hash command exits 1, emits no malformed rows and makes no passing claim. |

No open critical, high, medium or low finding remains from round 1. No new
finding is added in round 2.

## Additional changes and behavior

The new `clock-not-nominal` flag is appropriate for this fixed 1.4 GHz target:
a constant 1.2 GHz reading now cannot evade the before/after delta check. The
board writer and independent reader agree at the 1 MHz threshold. The actual
session is unaffected: its readings stay within 2 kHz of nominal and every
before/after difference is at most 4 kHz.

Stopping on a failed read or non-positive wall duration is preferable to
publishing an invalid measurement. This does not establish that a positive
CLOCK_REALTIME interval cannot have been adjusted; the existing timer limitations
remain. The fake board's monotonic clock makes the fake control repeatable under
WSL clock adjustments; it does not change the actual board's measurement method.

`tools/pi_m6_session.sh:45-49` now publishes SESSION_DONE by writing a temporary
file and renaming it. This closes the empty-marker polling window. An additional
injected rename failure returns nonzero and publishes no completion marker.

## Independent checks and reproducible evidence

Run these from the repository root in WSL Ubuntu:

```bash
python3 reviews/m06r2-validate.py
python3 reviews/m06r2-run-tools.py
```

The first driver builds/tests an isolated exact-commit checkout and writes
[m06r2-candidate-evidence.txt](m06r2-candidate-evidence.txt). The second runs checked
subprocesses for parser controls, independent probes, six full fake-board runs
and all mutants, writing [m06r2-tool-evidence.txt](m06r2-tool-evidence.txt).

The request correctly explains why the old probes are no longer passing tests:
they assert that the old defects reproduce, and their PMU setup adds events the
new fixture already contains. I preserved those round-1 probes and supplied
round-2 counterparts with explicit expected refusal reasons and a complete
healthy control. Thus a refusal caused by an unrelated duplicate event cannot
masquerade as proof of the numeric fixes.

One new reviewer G2 fixture initially changed the schedule mode but retained G1
CSV mode fields. The candidate correctly refused that mismatch. I corrected the
reviewer fixture and reran the affected boundary checks, then continued the
repeatability/mutation checks. The log preserves this initial fixture error and
the correction; it was not an implementation defect.

The completed tool run records:

- 17 defective traces and 37 defective sessions refused by the self-tests.
- The adapted original probes pass, including their accepted healthy control.
- Seven independent board cases cover healthy completion and restore/clock
  failures; three unsafe launcher states send no launch command; a failing
  SESSION_DONE rename publishes no marker.
- 18 boundary cases plus three sample-index cases pass, including complete G2,
  exact frequency boundaries and correctly excluded single runs.
- All seven ordinary fake-board controls pass in **six consecutive runs**, with
  each subprocess exit status checked directly.
- **All 16 planted defects are caught**, including each newly added status/flag
  mutation. The log records `ALL_TOOL_CHECKS_PASSED` at completion.

The isolated clean run completed successfully on 2026-12-03; its log records
`END_UTC=2026-12-03T11:26:47Z` (21:26:47 UTC+10). Every command in
that driver returned zero, both checkout-status checks were clean, and the log
contains `ALL_CHECKS_PASSED`.

| Clean candidate check | Independently observed result |
| --- | --- |
| `make clean`, then `make test` | Both exit 0; entire regression completes |
| Smoke / gate / ISA | Passed; gate 20/20; ISA self-test catches 38 forbidden forms and 9 defective executables; production ISA check passes |
| Unit / fault injection | 766 / 48 passed, zero failures |
| Production / frozen scalar kernels | 2,148 / 2,154 passed, zero failures, including both W2/W3 256-position replays |
| Tokenizer/sampler / generation / ownership/signals / CLI | 78 / 104 / 289 / 105 passed, zero failures |
| QEMU RSS | Touched-page peak 72,144 KiB (70.5 MiB), including emulator overhead; below the 128 MiB gate |
| M5 parameter and tooling regressions | Passed, including all 5 planted launcher defects |
| Trace-wrapper ABI | 468 quick kernel checks and 78 tokenizer/sampler checks passed with the wrappers active |
| M6 parsers / board controls / mutants | 17 defective traces and 37 defective sessions rejected; ordinary controls pass; all 16 mutants caught again in the clean checkout |
| `bench-check` | All 8 executables x 3 workloads pass; traced/unmodified stdout equal, prompt counts agree, all builds equal on all workloads |
| `make bench-bins` and BUILDINFO `cmp` | Exit 0; all eight recorded hashes, sizes and flags reproduce byte for byte |
| QEMU output artifact `cmp` | Exit 0; regenerated output hashes/N/P equal the committed artifact |
| ELF / undefined symbols | AArch64 EXEC, no INTERP or dynamic section, no undefined symbols; GNU_STACK is RW and non-executable |
| Separate production rebuild | `make BUILD=build/repro build` and binary `cmp` both exit 0 |
| Full-session summary | Regenerates byte for byte from `bench/m6/full1/` |
| Pilot summary | Regenerates byte for byte from `bench/m6/pilot/pilot1/` |

Production remains **211,712 bytes**, SHA-256
`4dfcd6d55a7a69ae47d453459dfc083fddce6c7299f3ea3e7b1d50f19dec11bb`.
The build log confirms direct GNU as `-mcpu=cortex-a53` and GNU ld `-static`
linking of assembly objects. No production runtime library was introduced.
The assembly trace wrapper and its calling-convention implementation are
unchanged from the reviewed round-1 version; the fresh ABI checks pass.

## Audit of the unchanged native records

The independent audit was rerun: **432 rows**, 120 traces, all 24 published phase
rows and all 24 per-position rows agree with the supplied evidence. Every rate
matches its `.err`; all 360 resource records match `.time`; all 72 counter
records have their complete event set, unique names and 100% running. Flags agree
with their frequency/throttle probes. No discrepancy was found.

Warm native medians (tok/s):

| Workload | c-acc | c-fast | asm-scalar | asm-neon |
| --- | ---: | ---: | ---: | ---: |
| W1 | 16.505109 | 32.821050 | 16.416780 | 35.509277 |
| W2 | 15.565156 | 30.956734 | 15.563613 | 31.758685 |
| W3 | 15.584256 | 31.022901 | 15.592413 | 31.834624 |

The unchanged trace overhead range is -0.247738% to +0.065621%, within 1%.
Assembly peak native RSS among RSS-recorded runs remains 63,928 KiB =
**62.4296875 MiB**, below the 128 MiB budget.

## Hardware and interpretation limits

There is **no reviewer-performed physical Pi rerun** and no newly collected native
measurement. The request permits independent audit of the supplied records;
approval is assessed on that basis. Fake-board probes use temporary files and
fake commands and never contact the Pi or change a real CPU governor. QEMU is
used for functional correctness and its separate RSS gate, never for native
performance conclusions.

The disclosed cool-down deviation and retrospective environment snapshot remain:
209 runs started above 48 C after the cooling cap, but all recorded throttle
words are zero and every recorded clock stays nominal. Power-supply details and
the board's earlier environment cannot be independently established here. The
bandwidth arithmetic and per-position trends remain supported by the records;
the bottleneck attribution is an interpretation, not a reviewer-performed
isolated bandwidth/per-kernel experiment.

## Acceptance criteria

| Request criterion | Assessment |
| --- | --- |
| 1: reproducibility, unchanged production, ISA | Satisfied by clean builds, all-eight BUILDINFO equality, separate production rebuild and ISA/ELF checks |
| 2: fixture, board/QEMU determinism and numerical replays | Satisfied by fresh QEMU execution, both kernel suites and independent audit of native hashes; no divergence found |
| 3: board state, exclusions and run counts | Supplied records satisfy the count/state rules; stricter flag re-derivation accepts them unchanged, and directed/mutation controls detect inconsistent flags |
| 4: coverage and omissions | Tables recompute; prompt path and RSS scope are corrected; unmeasured items remain stated |
| 5: traced equality and overhead | Fresh stdout equality passes; recorded overhead remains within 1% |
| 6: native assembly RSS | Supplied RSS-recorded timing/trace runs support 62.43 MiB, below 128 MiB; physical rerun limitation remains explicit |
| 7: clean regression and planted defects | Complete independent clean run passes; all 16 mutants detected; six additional ordinary-control runs pass |

No additional implementation correction is required by this review. Preserve the
hardware/provenance limitations above when describing these measurements.
