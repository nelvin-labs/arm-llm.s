# Milestone 6 - benchmarking: independent review, round 1

**Verdict: REVISE.**

- Reviewed commit: `aa202c2a3669b609fa89ee0358a96a4b2a83d536`.
- Date: 2026-12-03, UTC+10.
- Request: [milestone-06-review-request.md](milestone-06-review-request.md).
- Scope: all Milestone 6 changes from `9403e58` through the candidate, including the
  tooling commits `1c5c642`, `8988cf0`, and `b78e17a`, not just the candidate's final
  data/documentation diff. `src/` is byte-identical to the baseline.

The supplied benchmark records are internally consistent. I found **five medium tooling defects**
that prevent accepting the promised fail-closed validation/status guarantees,
plus three low, nonblocking findings. No critical or high defect was verified.
These findings do not establish that the committed native measurements are
wrong and require no production-kernel change. Correct the tools, add directed regression/mutation controls, and
revalidate the unchanged measurements where appropriate.

## Environment, provenance and limits

Read AGENTS.md, CLAUDE.md, the approved M6 plan and request, PROGRESS.md,
ARCHITECTURE.md, README.md, Makefile, milestone history and the prior M5 report,
relevant tests, new scripts/wrappers, and the pinned `run.c` generation loop.
The requested commit is HEAD of `arm-llm.s`.

The authoritative clean regression run uses an offline, detached checkout at
`/tmp/arm-llm-m06-review-gjtwb14y/checkout`, created by
[m06-validate.py](m06-validate.py). The reference is separately cloned locally and
checked out at `350e04fe35433e6d2941dce5a1f53308f87058eb`. The model is checksum
verified before being linked into that checkout. No network/reference update or
production-source edit is involved.

- Ubuntu 24.04 WSL2, x86-64; kernel
  `6.6.87.2-microsoft-standard-WSL2`.
- AArch64 GCC 13.3.0, GNU binutils 2.42, QEMU 8.2.2 with `-cpu cortex-a53`.
- Python 3.12.3 for authoritative runs and adversarial controls in WSL.
- Model SHA-256:
  `cd590644d963867a2b6e5a1107f51fad663c41d79c149fbecbbb1f95fa81f49a`.
- Tokenizer SHA-256:
  `50a52ef822ee9e83de5ce9d0be0a025a773d019437f58b5ff9dcafb063ece361`.

There is **no reviewer-performed physical Pi rerun**. Hardware results below are
independent audits of the supplied native records, not reviewer-owned hardware
measurements. The fake-board probes use temporary files and fake SSH, sudo,
clocks, SHA commands and governor paths; they do not contact the Pi or modify a system governor.
No QEMU timing is used as an A53 performance measurement.

Only this report and supporting fixtures/evidence under `reviews/m06-*` are
reviewer additions. No production code, existing tests, benchmark records, Git
identity, commits, remote visibility, or Git history were changed in this repository.

## Findings

### M06-01 - Medium: non-finite and impossible measurements are accepted

**Locations:** `tools/m6_summary.py:112-113`, `125-131`; the same finite-value
omission also exists for PMU values at `187-188`.

`float()` is used as the validity check. Positive infinity passes the additional
`tok_s > 0` test; NaN wall times/temperatures and negative RSS/fault/count values
also pass. A session can consequently receive a successful summary containing
`inf` rates, `nan` durations or temperatures, and impossible negative resources.
This contradicts the explicit malformed-record refusal contract in PLAN.md and
this tool's module docstring.

**Reproduce:** run `python3 reviews/m06-independent-audit.py`. Its valid synthetic
session control is accepted. `infinite_rate`, `nan_wall_time`, `nan_temperature`
and `negative_RSS` are also accepted without a reported problem; the non-finite
cases reach the rendered report. See [adversarial evidence](m06-adversarial-evidence.txt).

**Correction:** check `math.isfinite` for every parsed measurement, including
flagged-row metadata; require positive rates/wall duration and appropriate
nonnegative/integral resource counts. Validate realistic relationships with
rounding tolerance rather than silently emitting nonsensical results. Add
one-defect controls for NaN, positive/negative infinity and negative counts.

### M06-02 - Medium: failed wall-clock reads and governor restoration report success

**Locations:** `tools/pi_m6_bench.sh:68-69`, `100`, `110`, `117`, `134-135`.

The two `date` substitutions are unchecked, so failed reads become empty values;
`awk` then produces a zero wall duration. The cell is finalized with `flag=ok` and
status zero. Separately, the EXIT trap ignores a failed restoration: the complete
CSV and the success message already exist, and the script exits zero while the
fake governor remains `performance` rather than `ondemand`.

**Reproduce:** `bash reviews/m06-board-probes.sh` creates isolated fake boards.
Its outputs include:

```text
PROBE restore-failure: exit=0 governor=performance complete_csv=yes
PROBE date-failure: exit=0 complete_csv=yes
PROBE date-failure-summary: exit=0
```

The date-failure CSV contains `wall_s=0.0000`, `user_s=2.40`, and `flag=ok`.
The existing summarizer accepts it. The restore probe also prints the inaccurate
success message `governor restored to ondemand` before the failed restoration.

**Correction:** explicitly check both timestamp reads and wall calculation.
Perform and verify normal-path restoration before publishing a complete CSV or
claiming restoration. Keep an error-path cleanup trap that preserves the original
failure and turns otherwise-successful cleanup failures into nonzero status.
Add separate failing-clock and failing-restoration controls and mutants.

### M06-03 - Medium: an unsuccessful SSH process check permits session launch

**Location:** `tools/pi_m6_run.sh:92`, followed by launch at `96-98`.

The `if remote pgrep ...` condition treats every nonzero status as "no session".
That includes SSH transport failure (`255`) and errors running the remote probe,
not just pgrep's legitimate "no matches" status (`1`). A subsequent SSH call can
succeed and launch work without establishing that the board is idle. If another
session is running, overlapping writers/governor changes can compromise the
measurement records.

**Reproduce:** the final control in `bash reviews/m06-board-probes.sh` successfully
stages a session, makes only the process-check SSH request fail with `255`, and
allows other requests to succeed. The launcher still prints `started s1 on pi`
and returns zero. The complete output is in `m06-adversarial-evidence.txt`.

**Correction:** distinguish statuses explicitly: `0` means an existing session,
`1` means no matches, and other statuses must stop before launch. Add controls for
transport failure and a failed/missing remote pgrep. Preserve the existing
successful-detachment regression control.

### M06-04 - Medium: incomplete/duplicate PMU event records are silently summarized

**Locations:** `tools/m6_summary.py:176-196`, `299-303`.

`read_perf` accepts any nonempty set of numeric events with a displayed running
percentage of 100. It does not require the six events in the scheduled G1/G2
group, and repeated event names overwrite earlier counts in a dictionary. The
report takes its event set from the first run. Missing events can therefore be
silently omitted, and duplicate counts can change IPC or totals without refusal.
A count that was unavailable is also not stated as unavailable with a reason.

**Reproduce:** `python3 reviews/m06-independent-audit.py` reports both
`missing_perf_event_all_runs` and `duplicate_perf_cycles` as accepted. The latter
adds another `cycles:u` count; the latter value replaces the original. The
candidate self-test's healthy fixture uses only two G1 events, reflecting the same
coverage gap. The reviewer probe first completes it to six events, then removes
one event or adds a duplicate, so each experiment starts from a complete group.

**Correction:** require exactly the normalized event set for the scheduled group,
reject duplicate/unexpected events, and validate finite nonnegative counts and
running-time metadata. Alternatively represent an intentionally unavailable
metric explicitly and explain it rather than silently omitting it. Update healthy
fixtures to the complete event groups and plant missing/duplicate-event defects.

### M06-05 - Medium: recorded throttle/frequency failures can remain unexcluded

**Locations:** `tools/m6_summary.py:112-122`, `139-143`.

The summarizer trusts `flag == 'ok'` without checking the corresponding board
probes. The throttle strings are never parsed, and the clock readings are merely
converted to floats. A flagging regression or inconsistent record can therefore
include a throttled or materially downclocked run in the medians and report it as
unflagged. The producer has its own checks, but the advertised independent
validation boundary does not verify their result.

**Reproduce:** `python3 reviews/m06-independent-audit.py` changes the control's
throttle values to `0x1`, or its after-clock to `1200000000`, while leaving
`flag=ok`. Both `throttled_but_marked_ok` and `clock_changed_but_marked_ok` are
accepted, with no problem returned. This is synthetic; the actual 432 rows do
not contain such inconsistencies.

**Correction:** parse the hexadecimal throttle fields, apply the documented clock
comparison/tolerance, and reject inconsistent flags or derive exclusion state
from the probes. Validate flag reasons and add mutants that remove the producer's
clock/throttle flagging, so downstream checks detect those defects too.

### M06-06 - Low, nonblocking: malformed trace indices escape as IndexError

**Locations:** `tools/m6_trace.py:93-104`; caller `tools/m6_summary.py:146-151`.

The first sample's forward count becomes P, and `fwd[k - 1]` is accessed before
checking that P/k are in bounds. Changing that count to `999` in an otherwise
valid trace raises `IndexError`, rather than the structured `TraceError` that
`load()` catches and reports for the individual run.

**Reproduce:** `python3 reviews/m06-independent-audit.py` prints
`TRACE sample-index-999: IndexError list index out of range`.

**Correction:** validate bounded N/S, `1 <= P <= N`, and every sample's forward
index before indexing or allocating a range from recorded counts; raise
`TraceError` with a useful reason. This is a refusal/diagnostic robustness issue,
not evidence that a malformed trace was accepted as a valid measurement.

### M06-07 - Low, nonblocking: documentation overstates paths/RSS coverage

**Locations:** `PLAN.md:766`; `PROGRESS.md:146-151`.

The W3 prompt is named `bench/m6/prompts/long.txt` in the plan, but the committed
and executed file is `bench/m6/prompts/w3.txt` (129 prompt tokens including BOS).
Also, "Peak RSS, max over every run" should identify the **360 RSS-recorded
unmodified/traced timing runs**. The 72 counter runs have `max_rss_kb=NA`; no
per-run RSS evidence was collected for them.

**Reproduce:** compare the plan with `bench/m6/schedule-full.txt` and list the
prompt files; count `mode=run` versus `mode=perf:*` rows and inspect their RSS
fields in `bench/m6/full1/*.csv`.

**Correction:** fix the prompt path and say "maximum over RSS-recorded timing and
trace runs". The reported observed maximum, 62.43 MiB, is correctly calculated;
the correction is to the scope of the claim, not to that number.

### M06-08 - Low, nonblocking: the QEMU checker hides a failed hash command

**Location:** `tools/m6_qemu_check.sh:60` (written to the artifact at `61`).

The unchecked `sha256sum | cut` pipeline returns the status of `cut`, so a failed
hash process produces an empty `sha`. The checker writes four-field output rows,
prints `bench-check passed`, and exits zero. This violates the helper's own
success guarantee and the plan's checked-status rule. The request's subsequent
comparison against the committed QEMU artifact would catch the malformed output,
so this is lower priority than the five blocking findings above.

**Reproduce:** `python3 reviews/m06-qemu-probes.py` uses fake QEMU executions with
consistent stdout/traces. The healthy SHA control returns zero with all twelve
rows well formed. Replacing only `sha256sum` with a command that exits 7 yields:

```text
PROBE qemu-check sha-failure: exit=0 malformed-output-rows=12 claimed-pass=True
```

**Correction:** check the hash command itself, strip its filename without hiding
the status in a pipeline, and require a 64-digit hexadecimal result before writing
the row. Include a failing-hash-command control in the checker tests.

## Executed checks and evidence

The reproducible drivers are:

```bash
python3 reviews/m06-validate.py
python3 reviews/m06-run-aux.py
python3 reviews/m06-record-probes.py
```

They record commands and checked statuses in
[m06-candidate-evidence.txt](m06-candidate-evidence.txt),
[m06-aux-evidence.txt](m06-aux-evidence.txt), and
[m06-adversarial-evidence.txt](m06-adversarial-evidence.txt).
The isolated candidate driver runs `make clean`, `make test`, `make bench-bins`,
both committed-artifact comparisons, ELF/undefined-symbol checks, a separate
production rebuild, and byte-for-byte summary regeneration. Reviewer probes are
observations of intentionally defective synthetic inputs; their driver exiting
zero means the experiment ran, not that those malformed inputs passed validation.

Manual inspection of `tests/bench/trace_forward.s` found 32/48/64-byte stack
frames with x29/x30 saved and restored, preserved x19-x22 in the exit wrapper,
and no writes to the other x19-x28 or d8-d15 callee-saved registers. Required
arguments and return values are preserved across the wrapped functions. The added code uses the Cortex-A53 instruction set;
the assembler and automated trace ABI checks provide separate coverage below.
The production path still uses GNU as and direct static GNU ld linking.

The clean driver completed **all commands successfully** on 2026-12-03,
06:39:23-07:30:33 UTC (16:39:23-17:30:33 UTC+10). Both checkout
status checks were clean. These are independently executed results, not the
implementer's reported counts.

| Check | Observed result |
| --- | --- |
| `make clean`, then `make test` | Both exited 0; entire clean regression completed |
| Smoke / gate / ISA | Passed; gate 20/20; ISA controls 38 forbidden forms and 9 defective executables caught |
| Unit / fault injection | 766 / 48 passed; zero failures |
| Production / frozen scalar kernels | 2,148 / 2,154 passed; zero failures; both include W2/W3 256-position replays |
| Tokenizer/sampler / generation / ownership/signals / CLI | 78 / 104 / 289 / 105 passed; zero failures |
| RSS | QEMU touched-page peak 72,276 KiB (70.6 MiB); gate below 128 MiB passed; this is not native RSS |
| M5 parameter/dev-tool regressions | Passed, including all 5 planted launcher defects |
| Trace ABI | 468 quick kernel checks and 78 tokenizer/sampler checks passed with wrappers active |
| M6 parsers and fake-board tools | 14 defective traces and 15 defective sessions rejected; ordinary controls passed; all 9 planted defects caught |
| `bench-check` | All 8 executables x 3 workloads passed; traced/unmodified stdout equal; all prompt counts agree; all builds equal on all workloads |
| `make bench-bins` and BUILDINFO comparison | Exit 0; all eight recorded binary hashes/flags/sizes reproduce byte for byte |
| QEMU output artifact comparison | Exit 0; regenerated `qemu-outputs.txt` is byte-identical to the committed artifact |
| Production ELF and undefined symbols | AArch64 EXEC; no INTERP, dynamic section, or undefined symbols; GNU_STACK is RW, not executable |
| Separate production rebuild | `make BUILD=build/repro build` and binary `cmp` both exit 0 |
| Summary regeneration | Generated bytes exactly equal committed `bench/m6/summary.txt` |

Production size is **211,712 bytes**, with SHA-256
`4dfcd6d55a7a69ae47d453459dfc083fddce6c7299f3ea3e7b1d50f19dec11bb`,
matching the approved baseline and the board's recorded executable.

The existing gates pass, but their controls do not cover the independently
reproduced defects above. Thus a successful `make test` alone does not establish
the promised refusal/status behavior.

| Request criterion | Assessment |
| --- | --- |
| 1: reproducible builds / production unchanged / ISA | Independently verified |
| 2: fixture, native/QEMU hashes and numerical replays | Supported by clean execution plus raw-record audit; no divergence found |
| 3: board state, exclusions and run counts | Actual records meet the count/state rules; exclusion validation needs M06-05 correction |
| 4: table coverage and stated omissions | Tables recompute; M06-07 corrects the documented path/RSS measurement scope |
| 5: trace equality and overhead | Verified for the recorded data; overhead stays within 1% |
| 6: native assembly RSS budget | Supplied timing/trace measurements support 62.43 MiB; no reviewer physical rerun |
| 7: clean regression and planted defects | Existing gates pass; additional controls expose M06-01 through M06-05, preventing approval |

## Independent audit of the supplied native records

The ordinary session has 18 cells and **432 records**: 240 unmodified timing,
120 traced timing, and 72 counter runs. I checked each CSV rate against its
`.err`, all 360 resource records against their `.time` fields, every counter
record's event set/uniqueness/running percentage, and flags against clock/throttle
probes. **No discrepancy was found in the actual session.**

An independent trace reader checked the 120 traces and recomputed phase endpoints
and N/P/S relationships; all 24 published phase-table rows agree with the
independent calculations, as do all 24 per-position timing rows. The workloads
have `(N,P)=(64,5),(255,10),(255,129)`.
The traced-rate overhead range independently recomputes to **-0.247738% through
+0.065621%**, within the plan's 1% comparison threshold.

Warm medians independently recomputed from the CSVs:

| Workload | c-acc | c-fast | asm-scalar | asm-neon | neon/c-acc | neon/c-fast |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| W1 | 16.505109 | 32.821050 | 16.416780 | 35.509277 | 2.151411x | 1.081906x |
| W2 | 15.565156 | 30.956734 | 15.563613 | 31.758685 | 2.040370x | 1.025906x |
| W3 | 15.584256 | 31.022901 | 15.592413 | 31.834624 | 2.042743x | 1.026165x |

All actual flag fields are `ok`; all throttle readings are `0x0`. Clock readings
range from 1,399,998,000 to 1,400,002,000 Hz, with maximum within-run difference
4,000 Hz. Recorded temperatures range from 43.5 to 54.8 C. There are 209
pre-run temperatures above 48 C; the remaining runs are below 48 C. Measured
assembly peak RSS is 63,928 KiB = **62.4296875 MiB**, below the 128 MiB budget.
The W1 stdout hash matches the pinned fixture:
`32680de023a55d9eda57ec35c0a134eac7907285edf9b83827a946e2afaadfb5`.

The bandwidth arithmetic is consistent: the checkpoint dimensions imply
60,751,872 bytes of streamed matrix weights per token, and approximately
2.526e8 L2 refills * 64 bytes / 255 forwards is approximately 63.4 MB/forward.
Multiplying by the W2 NEON rate gives approximately 2.01 GB/s. Identifying the
exclusive bottleneck remains an interpretation of these records, not an
independent DRAM-bandwidth experiment performed by this reviewer. The per-position
records also support the reported late-context increase (approximately 7.9 ms for
NEON versus 4.3 ms for c-fast from positions 31 to 254 on W2); attribution specifically
to attention is an implementation-based interpretation rather than per-kernel
timing measured in this milestone.

The thermal cap and retrospective board snapshot are already disclosed in the
request. The observations support the reported stable clock/no-throttle state;
the reviewer cannot independently establish the board's earlier environment,
physical power supply, absence of all background activity, or raw stdout bytes
that were discarded after hashing. Preserve those distinctions in publication.
The request explicitly permits record-based review without a reachable board,
so that limitation alone is not the reason for REVISE.

## Required follow-up

Resolve M06-01 through M06-05 with directed controls, re-run the clean regression
suite and existing nine mutants, and regenerate/revalidate the session report.
The present data has no independently discovered discrepancy, so this review does
not demand re-running all 432 physical measurements merely to repair the
validators. Record how each finding was handled in the requested responses file
and submit the corrected exact candidate for round 2. No keep/drop decision or
Milestone 7 implementation is authorized by this review.
