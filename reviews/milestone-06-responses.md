# Milestone 6: responses to the Codex review

## Round 1 (REVISE at `aa202c2`)

All eight findings are valid and fixed: five medium and three low. Every fix is in
dev-only tooling or docs.
- No production source changed; `build/arm-llm` is still `4dfcd6d5…`.
- No board measurement was repeated, as the review allowed.
- The stricter summary tool still accepts the 432-run session `full1` and regenerates
  `bench/m6/summary.txt` **byte for byte**. It also accepts the pilot and regenerates
  `bench/m6/pilot/summary.md` byte for byte. So the fixes change what would be refused,
  not what was measured.

Codex's own probes, rerun against the fixed tools, are in
[m06r2-codex-probe-rerun.txt](m06r2-codex-probe-rerun.txt):
- every planted defect is now refused, or exits non-zero
- `m06-qemu-probes.py` stops at its own assertion that the defect still reproduces:
  the hash failure now exits 1 with no malformed rows
- in `m06-independent-audit.py`, the "control" and the perf probes are refused as
  "duplicate perf event"

  The audit refuses them for this reason because the script adds four G1 events to my
  old two-event fixture (its lines 111–112). The fixture now already holds the complete
  six-event group, as M06-04 asked, so those additions are duplicates. The missing and
  duplicate cases are covered precisely by the summary's self-test controls, each
  starting from a complete group (M06-04 below).

### M06-01 (medium): non-finite and impossible measurements accepted

**Fixed.** `tools/m6_summary.py`:
- `fin()` (line 61) accepts a finite float only; `count()` (line 69) accepts a plain
  non-negative integer only.
- Every row, flagged or not, now needs:
  - integer round, exit status and clocks
  - temperatures that are finite and within 0–100 °C
  - hexadecimal throttle words
  - a finite, positive wall time
- An unflagged row also needs:
  - a finite positive rate
  - integer, non-negative RSS (non-zero), fault and context-switch counts
  - finite, non-negative user time, system time and CPU %
  - user + system time no more than the wall time + 0.05 s (line 194)
- **Proof:** 13 new self-test controls, each refused for its own reason:
  - NaN, +inf and −inf rates
  - NaN and zero wall times
  - NaN and inf temperatures
  - a negative clock
  - a malformed throttle word
  - negative RSS
  - a negative fault count
  - NaN CPU time
  - CPU time beyond the wall time
- **One side effect, caught and fixed:** the fake board's `/usr/bin/time` claimed 2.4 s
  of CPU time for a run of about 0.3 s. The new rule refused it, so the fake now reports
  a consistent record.

### M06-02 (medium): failed wall-clock reads and governor restoration reported success

**Fixed.** `tools/pi_m6_bench.sh`:
- **Clock reads:** `now()` (line 72) fails on a failed or malformed `date`. Both reads
  stop the cell (`die`), and a wall time that isn't positive stops it too (line 145).
- **Governor:** `set_gov()` (line 83) writes the governor and then reads it back on
  every CPU. Setting `performance` is checked the same way.
- **Order of the normal path** (lines 163–164):
  1. restore the governor and read it back
  2. set `RESTORED=1`
  3. rename `.csv.part` to `.csv`
  4. print the "governor restored" message

  So a failed restore leaves no complete CSV, and the message is printed only after
  the restore really happened.
- **The trap** (`on_exit`, line 88) retries the restore on any other exit. It keeps an
  existing failure status, and turns a status-0 exit into 1 if the restore fails.

**Proof** (`tools/check_pi_m6.sh`, `c_bench_failures`):
- A failing `date`, a governor restore that fails, and a restore that reports success
  without writing are each refused with no CSV.
- A new case where only the switch to `performance` fails keeps the old
  `governor-unchecked` defect detectable. The new restore check would otherwise also
  catch it, which made the old control ambiguous.
- New planted defects: `clock-unchecked` (the original unchecked reads and no wall
  check) and `restore-unchecked`. Both are caught.

**Found while testing this:** the fake board's controls failed now and then with
"non-positive wall time '-0.8352'". WSL2 steps its real-time clock, and `date +%s.%N`
reads that clock. The new check refused exactly as intended, but this made the fake
board flaky. The fake `date` now answers `+%s.%N` from a monotonic clock. On the board, a
clock step during a run now stops the cell so it can be rerun, instead of recording a
negative or shortened wall time. The rate comes from the engine's own line and was never
affected. All 360 recorded wall times in `full1` are positive and consistent with their
`/usr/bin/time` records, as your audit also found.

### M06-03 (medium): an unsuccessful SSH process check permitted launch

**Fixed.** `tools/pi_m6_run.sh`, line 95. The `pgrep` check's status now decides
explicitly:
- `0`: a session is running; refuse
- `1`: no session; continue
- anything else: refuse with "cannot tell whether a session is running (status N);
  nothing launched". That covers ssh's 255, 127 for a missing `pgrep`, and a failed
  remote shell.

**Proof** (`c_launcher`): with ssh failing (255) for the check only, with `pgrep`
missing (127), and with a matching session (0), `start` exits non-zero and no `nohup`
command reaches the board. The detach regression (`c_end_to_end`, planted defect
`start-holds-ssh`) still passes. New planted defect: `pgrep-status-ignored`, caught.

### M06-04 (medium): incomplete or duplicate PMU event records summarised

**Fixed.** `read_perf(path, group)` (line 240) checks each record against the exact
normalized six-event set of the cell's group (`GROUPS`). It refuses:
- unexpected events
- duplicate events (line 270)
- missing events (line 274)
- counts that aren't plain non-negative integers
- running times that aren't positive integers
- percentages other than 100

The healthy self-test fixture now has the complete G1 group. Five new controls start
from that complete group, and each is refused for its own reason:
- a missing event
- a duplicated `cycles`
- an unexpected event
- a non-integer count (`1e309`)
- a zero running time

Nothing is omitted silently. The summary states every counter it reports, and a missing
one refuses the session.

### M06-05 (medium): throttle and frequency failures could remain unexcluded

**Fixed, in both the summary and the board script.**
- **Summary:** `expected_flag()` (line 76) re-derives each run's flag from its own
  probes and refuses any row whose flag differs (line 179). That covers an `ok` that
  should be flagged, and an unknown reason. The probes are:
  - the exit status
  - a clock change of 1 MHz or more
  - a clock 1 MHz or more off 1.4 GHz
  - non-zero throttle bits, now parsed as hexadecimal
- **Board script:** a clock reading 1 MHz or more away from 1.4 GHz now flags the run
  `clock-not-nominal` (`off_nominal()`, line 155). That flags the "materially
  down-clocked" case you described, where the clock is low but unchanged and nothing
  else flags it. The throttle test is numeric (line 156), so `0x00000` is not flagged
  as throttled.
- **Effect on `full1`:** none. All its readings are 1.4 GHz ±2 kHz, so no run changes.

**Proof:**
- **Summary self-test:** four controls are each refused as inconsistent with their
  probes: throttled but marked ok, clock changed but marked ok, clock off nominal but
  marked ok, and an unknown flag reason.
- **New fake-board control `c_flags`:**
  - The fake `vcgencmd` reports throttle bits in one cell, and every second clock
    reading at 1.2 GHz in another.
  - The board script must write exactly `throttled=0x50005/0x50005` and
    `clock-changed;clock-not-nominal`.
  - The summary must refuse those cells for too few unflagged runs, and never because a
    flag disagrees with its probes.
- **New planted defects:** `no-throttle-flag`, `no-clock-flag` and `no-nominal-flag`.
  They remove the board script's flagging. Each is caught downstream: the summary
  reports "flag "ok" does not match its probes".

### M06-06 (low): malformed trace indices escaped as IndexError

**Fixed.** `tools/m6_trace.py`:
- The forward and sample counts are compared with the number of records before any
  range is built (line 80), so a huge count can't size an allocation.
- P must be in 1..N (line 97) and every sample's forward count in 1..N (line 102)
  before anything is indexed.

Three new controls: first sample index 999, last sample past N, and a forward count of
999,999,999,999. The self-test now also treats any exception other than `TraceError`
as a failure. Your probe now prints `TraceError first sampling call after 999 forwards,
outside 1..6`.

### M06-07 (low): documentation overstated paths and RSS coverage

**Fixed.**
- `PLAN.md` line 766 names `bench/m6/prompts/w3.txt` (506 bytes, 129 prompt tokens
  including BOS).
- In `PROGRESS.md`, the RSS claim now reads "the maximum over its 360 RSS-recorded
  timing and traced runs". The sizes table heading is now "max over the RSS-recorded
  runs", and a note under it says the 72 counter runs record no RSS (`NA`). The
  62.43 MiB figure is unchanged.

### M06-08 (low): the QEMU checker hid a failed hash command

**Fixed.** `tools/m6_qemu_check.sh`, lines 61–63:
- `sha256sum`'s own status is checked, with no pipeline.
- The hash must be 64 lowercase hex digits before the row is written; otherwise the
  build fails the check.

**Proof:** a new control `c_qemu_check` runs the checker with a fake QEMU.
- Healthy: 12 well-formed rows, exit 0.
- With a failing `sha256sum`: exit non-zero, with "hashing the c-acc stdout failed".
- New planted defect: `qemu-hash-unchecked` (the original pipeline), caught.

### Also fixed

`tools/pi_m6_session.sh` wrote `SESSION_DONE` with `echo ok > file`, which creates the
file before writing it. A reader polling at that instant (the fake board's end-to-end
control, or `status` and `fetch`) could see it empty. `done_as()` (line 45) now writes a
temporary file and renames it.

### Tests after the fixes

| Check | Result |
| --- | --- |
| `m6_trace --self-test` | a valid trace parsed; **17** defective traces rejected (was 14) |
| `m6_summary --self-test` | a healthy session summarised; **37** defective sessions refused, each for its reason (was 15) |
| `check_pi_m6.sh` | all 7 controls pass (adds `c_flags` and `c_qemu_check`), **6 consecutive runs** |
| `check_pi_m6.sh --mutants` | **all 16 planted defects caught** (9 + 7 new), each by the control aimed at it |
| `full1` summary | regenerates byte for byte from `bench/m6/full1/` |
| pilot summary | regenerates byte for byte |
| `make clean && make test`, `make bench-bins` | see the round 2 request |
