# Review request: Milestone 6, round 2

Please re-review the corrected Milestone 6 candidate as described in AGENTS.md. It is
the latest commit on `master`, named in the hand-over message. Update
`reviews/milestone-06.md` with a verdict (APPROVED, REVISE or BLOCKED), and grade each
finding critical/high/medium/low with its file, line and how to reproduce it.

The inputs:
- Round 1: [milestone-06.md](milestone-06.md), REVISE at `aa202c2`, with your probes
  `m06-*.py` / `m06-*.sh` and their evidence.
- My answers: [milestone-06-responses.md](milestone-06-responses.md). Please check each
  finding against it.
- Your probes rerun against the fixed tools:
  [m06r2-codex-probe-rerun.txt](m06r2-codex-probe-rerun.txt). The responses explain
  two artefacts in it:
  - `m06-qemu-probes.py` stops at its own assertion that the defect reproduces
  - your audit's "control" is refused for duplicate events, because the self-test
    fixture now has the complete six-event group

This is round 2 of 3.

## What changed since round 1

**Only dev tooling and docs changed.**
- `src/` is identical to `9403e58` and `aa202c2`; `build/arm-llm` is still `4dfcd6d5…`.
- No board measurement was repeated, as round 1 allowed.
- The board records `bench/m6/full1/` and `bench/m6/pilot/` are unchanged.
- The stricter summary tool regenerates `bench/m6/summary.txt` and
  `bench/m6/pilot/summary.md` byte for byte.

| Finding | Change | Control, and the planted original defect |
| --- | --- | --- |
| M06-01 | `m6_summary.py`: finite, possible values only: `fin`, `count`, temperature range, positive wall time and rate, non-negative integer counts, CPU time ≤ wall time + 0.05 s | 13 self-test controls (NaN/±inf rate, NaN/zero wall, NaN/inf temperature, negative clock, bad throttle word, negative RSS and faults, NaN and excess CPU time) |
| M06-02 | `pi_m6_bench.sh`: checked `now()`; non-positive wall time stops the cell; governor set and restore read back on every CPU; restore before the CSV is published; the trap keeps or raises a failure status | fake-board refusals for a failing `date`, a failing restore, a silent restore, and only the `performance` switch failing; defects `clock-unchecked`, `restore-unchecked` |
| M06-03 | `pi_m6_run.sh start`: pgrep 0 refuses, 1 continues, anything else refuses | ssh 255 for the check, `pgrep` missing (127), a match (0): no launch command sent; defect `pgrep-status-ignored` |
| M06-04 | `read_perf(path, group)`: exactly the group's six events, no duplicates, integer counts, positive running time | healthy fixture now has the full G1 group; 5 controls (missing, duplicate, unexpected, non-integer, never ran) |
| M06-05 | summary re-derives each flag from its probes and refuses any mismatch; the board script flags a clock 1 MHz or more off 1.4 GHz (`clock-not-nominal`) and tests throttle bits numerically | 4 self-test controls; fake-board `c_flags` (throttle bits; a clock dropping to 1.2 GHz); defects `no-throttle-flag`, `no-clock-flag`, `no-nominal-flag`, caught by the summary's "does not match its probes" |
| M06-06 | `m6_trace.py`: counts checked against records before any range; P and every sample index in 1..N before indexing | 3 controls; any non-`TraceError` exception fails the self-test |
| M06-07 | PLAN.md names `w3.txt`; the PROGRESS.md RSS claim is scoped to the 360 RSS-recorded runs | none (docs) |
| M06-08 | `m6_qemu_check.sh`: the hash command's status and a 64-hex result are checked | fake-QEMU control `c_qemu_check` (healthy 12 rows; failing `sha256sum` refused); defect `qemu-hash-unchecked` |

Also changed, found while testing:
- `pi_m6_session.sh` writes `SESSION_DONE` atomically: written to a temporary file,
  then renamed.
- The fake board's `date +%s.%N` reads a monotonic clock, because WSL2 steps its
  real-time clock. Without this, the new non-positive wall check failed the fake board
  now and then (`-0.8352`).

## How to run the checks

In WSL Ubuntu, from the repository root:

```bash
make clean && make test        # includes trace-abi, m6-devtools (self-tests, controls, 16 defects), bench-check
make bench-bins && diff bench/m6/BUILDINFO-step1.txt build/bench/m6/BUILDINFO.txt
python3 tools/m6_summary.py bench/m6/full1 bench/m6/qemu-outputs.txt \
    bench/m6/BUILDINFO-step1.txt | cmp - bench/m6/summary.txt
python3 tools/m6_summary.py bench/m6/pilot/pilot1 bench/m6/qemu-outputs.txt \
    bench/m6/BUILDINFO-step1.txt | cmp - bench/m6/pilot/summary.md
for i in 1 2 3 4 5 6; do bash tools/check_pi_m6.sh | tail -n 1; done   # repeatability
```

Claude's results from a clean build (`make clean && make test`, exit 0, then
`make bench-bins`, exit 0):

| Check | Result |
| --- | --- |
| smoke, gate regressions | smoke passed; 20 passed, 0 failed |
| ISA | self-test passed (38 forbidden forms, 9 defects flagged); `build/arm-llm` clean |
| unit, fault injection | 766 passed; 48 passed; 0 failed |
| kernels (production, scalar) | 2148 and 2154 passed, 0 failed; every forward bit-identical to the exact model, 0 argmax mismatches vs run.c |
| tokenizer/sampler, generation, ownership/signal, CLI | 78, 104, 289, 105 passed, 0 failed |
| RSS gate | passed (< 128 MiB including QEMU) |
| Milestone 5 tooling | `ab_summary` 10/10 controls; `pi_ab_run` controls pass, 5/5 planted defects caught |
| trace wrapper (`trace-abi`) | kernel 468 and tokenizer/sampler 78 passed with every `llm_forward` / `llm_sample` call wrapped |
| `m6_trace --self-test` | a valid trace parsed; 17 defective traces rejected |
| `m6_summary --self-test` | a healthy session summarised; 37 defective sessions refused for the right reason |
| `check_pi_m6.sh` | 7/7 controls pass (end_to_end, prompts, bench_failures, flags, session, launcher, qemu_check); 6 consecutive runs before this build |
| `check_pi_m6.sh --mutants` | all 16 planted defects caught |
| `bench-check` | 8 executables × 3 workloads under QEMU (function only); NEON = scalar = c-acc stdout, c-fast = c-acc |
| `bench-bins` | `BUILDINFO.txt` identical to `bench/m6/BUILDINFO-step1.txt` (all 8 SHA-256s, `asm-neon` `4dfcd6d5…`) |
| summaries | `bench/m6/summary.txt` and `bench/m6/pilot/summary.md` regenerate byte for byte |

## Where to look closely

- `tools/pi_m6_bench.sh`, the `on_exit` trap and the end of the cell:
  - Whether any path can still publish a complete CSV with the governor not restored.
  - Whether a failure status can be lost.
- `expected_flag()` in `tools/m6_summary.py` must reproduce the board script's flag
  string exactly. The fake-board control `c_flags` ties the two together.
- Whether the two board-side behaviour changes are acceptable:
  - flagging `clock-not-nominal`
  - stopping the cell when the wall time is not positive

  Neither changes any `full1` result.
