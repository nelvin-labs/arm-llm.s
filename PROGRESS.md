# PROGRESS

## Status summary

| Item | Status |
| --- | --- |
| Milestone 0 (environment, toolchain, reference, smoke test) | **Done, published. Codex: APPROVED** in round 2 (`reviews/milestone-00.md`) |
| Milestone 1 (model loading & memory safety) | **Done, published.** Codex round 2 (on `e2260a5`): REVISE, 3 findings fixed. Round 3 (on `2a914e8`): REVISE, 1 finding (zero-run ISA gap) already fixed in `83bd1e2`. All 3 rounds are used; the final verdict was **waived by the user** (see below) |
| Milestone 2 (scalar kernels + forward pass) | **Done. Codex: APPROVED** in round 2 at `cbbc95b` (`reviews/milestone-02.md`). Its low documentation note M02-04 is fixed; published |
| Milestone 3 (tokenizer, sampling, generation, CLI) | **Done. Codex: APPROVED** in round 2 at `d20f00f` (`reviews/milestone-03.md`). Round 1 (on `1a306b5`) was REVISE; its 2 medium + 1 low findings are fixed. The round-2 low note M03-04 has its wording fixed, and the ownership counters it suggests are planned for Milestone 4. Published |
| Milestone 4 (syscall and error-handling hardening) | **Done. Codex: APPROVED** in round 2 at `3a5e8c8` (`reviews/milestone-04.md`). Round 1 (on `19af304`) was REVISE; its 1 medium + 1 low findings are fixed. Codex's own mutation audit found 91/91 mutants detected. Published |
| Milestone 5 (Cortex-A53 NEON optimisation) | **Done. Codex: APPROVED** in round 3 at `f1387f1` (`reviews/milestone-05.md`). Rounds 1 (`c1076c9`) and 2 (`ad7f69e`) were REVISE; all 11 findings are fixed. The round-3 low note M05-12 (stale binary size in ARCHITECTURE.md) is fixed. Codex's own mutation audit found 99/99 mutants detected. AdvSIMD `matmul`: 2.16× (64 tokens), 2.04× (all 255 positions) on the Pi 3 A+. Published |
| Milestone 6 (benchmarking) | **Done. Codex: APPROVED** in round 2 at `1a33c69` (`reviews/milestone-06.md`). Round 1 (`aa202c2`) was REVISE: 5 medium + 3 low tooling findings, all fixed; round 2 added no finding. The measurements were audited in both rounds with no discrepancy. Full session `full1` (432 runs, 0 flagged). On the Pi 3 A+, `asm-neon` runs at **35.51 tok/s** (64 positions) and **31.76 tok/s** (255): 2.04–2.15× run.c `-O2` and 1.026–1.082× run.c `-Ofast`. Published |
| Native hardware validation, **Raspberry Pi 3 Model A+** (BCM2837B0, 4× Cortex-A53 at 1.4 GHz, 512 MB) | **Functional: PASSED.** Greedy output is byte-identical to the fixture for Milestone 4 and Milestone 5 binaries. **Native peak RSS: 62.30 MiB** maximum over the measured workloads (≤ 128 MiB). Milestone 5 A/B timings are recorded under the board protocol. **Milestone 6 benchmark: DONE** (session `full1`, 2026-12-02); native peak RSS 62.43 MiB, the maximum over its 360 RSS-recorded timing and traced runs |
| Publication preparation (2026-12-13) | README rewritten for public readers; MIT license added. Personal details, machine paths and host names redacted from the docs and the review logs. The private history of Milestones 0–6 is condensed into one commit, so SHAs cited in the reviews and in this file refer to that private history. The repository stays **private** until the owner approves it for publication |

## Milestone 6 results: benchmark on the Pi 3 A+ (2026-12-02 to 2026-12-03)

Every number in this section comes from the Raspberry Pi 3 Model A+. Nothing measured
under QEMU is a performance number. The generated report is `bench/m6/summary.txt`
(`tools/m6_summary.py`), and the raw records are under `bench/m6/full1/`: one CSV per
cell, with `/usr/bin/time`, trace, `perf stat` and stderr files for every run.

**Session `full1`:**
- 2026-12-02, 10:10 to 15:26 UTC, 432 runs:

  | Pass | Runs |
  | --- | --- |
  | Timing | 240 (4 builds × 3 workloads × warm and cold × 10) |
  | Traced | 120 (× 5) |
  | Counters | 72 (2 groups × 3 workloads × 4 builds × 3) |

- **0 runs flagged, every cell complete.**
  - The ARM clock read 1.4 GHz (±2 kHz) before and after every run.
  - `get_throttled` read 0x0 before and after every run.
  - Every warm run used ≥ 97 % CPU.
- The board snapshot is `bench/m6/env-full1.txt`. It was taken after the session; the
  board has not rebooted since 2026-11-30, so it is the same boot, kernel and firmware
  as step 0.
- Cooling: bare board, no heatsink, no fan.
  - Temperatures stayed between 43.5 and 54.8 °C. The soft limit is 60 °C.
  - The idle temperature drifted up to about 48 °C during the day, so 209 of the 432
    runs hit the cool-down's 180 s cap. They started between 48 and 48.9 °C.
  - That is why the session took 5 h 16 min against the pilot's 2 h estimate.

**Output and accuracy (acceptance 2):**
- On the board every build's stdout equals its QEMU stdout, on every workload, and
  each traced build's stdout equals its unmodified build's.
- All four builds print identical text on all three workloads, `c-fast` included, so
  `c-fast` has **no divergence** to record, and every ratio below compares the same
  positions.
- On W1 (`"Once upon a time"`, `-n 64`), `c-acc`, `asm-scalar` and `asm-neon` (and
  `c-fast`) reproduce the pinned fixture `greedy_stdout.txt` (`32680de0…`).
- The W2/W3 replays passed in both kernel suites (step 1 below).

### Warm page cache (10 runs per build and workload)

Median achieved tok/s from the engine's own rate line, with the run-to-run spread
(max − min) / median.

| Build | W1 (N 64) | W2 (N 255) | W3 (N 255, P 129) |
| --- | --- | --- | --- |
| `c-acc` (run.c `-O2`) | 16.51 (0.1 %) | 15.57 (0.5 %) | 15.58 (0.4 %) |
| `c-fast` (run.c `-Ofast`) | 32.82 (0.3 %) | 30.96 (1.0 %) | 31.02 (0.4 %) |
| `asm-scalar` | 16.42 (0.2 %) | 15.56 (0.3 %) | 15.59 (0.2 %) |
| **`asm-neon` (production)** | **35.51** (0.5 %) | **31.76** (0.6 %) | **31.84** (0.2 %) |
| `asm-neon` / `c-fast` | 1.082× | 1.026× | 1.026× |
| `asm-neon` / `c-acc` | 2.151× | 2.040× | 2.043× |
| `asm-neon` / `asm-scalar` | 2.163× | 2.041× | 2.042× |
| `asm-scalar` / `c-acc` | 0.995× | 1.000× | 1.001× |

Per-run resources on W2, warm (medians):

| Build | Wall s | User s | CPU % | Peak RSS | Major faults | Minor faults |
| --- | --- | --- | --- | --- | --- | --- |
| `c-acc` | 16.46 | 16.40 | 99 | 63.98 MiB | 0 | 2,470 |
| `c-fast` | 8.32 | 8.26 | 99 | 63.99 MiB | 0 | 2,469 |
| `asm-scalar` | 16.48 | 16.42 | 99 | 62.43 MiB | 0 | 2,002 |
| `asm-neon` | 8.12 | 8.06 | 99 | 62.43 MiB | 0 | 2,003 |

W1 and W3 are in `bench/m6/summary.txt`.

### Cold page cache (dropped before each run, 10 runs per build and workload)

| Build | W1 tok/s | W1 wall s | W2 tok/s | W2 wall s | W3 tok/s | W3 wall s |
| --- | --- | --- | --- | --- | --- | --- |
| `c-acc` | 16.51 | 6.68 | 15.57 | 19.17 | 15.59 | 19.28 |
| `c-fast` | 32.83 | 4.77 | 30.97 | 11.06 | 31.02 | 11.17 |
| `asm-scalar` | 16.41 | 6.69 | 15.57 | 19.17 | 15.59 | 19.25 |
| `asm-neon` | 35.52 | 4.62 | 31.76 | 10.85 | 31.83 | 10.93 |

- The rates match the warm ones.
- Reading the model costs about 2.7 s of wall time, all of it on the first forward
  pass. That is about 21 MiB/s from the SD card.
- There are 10–14 major faults per run and CPU use is 42–86 %.
- Every spread is ≤ 0.6 % except `asm-scalar` on W1 (7.3 %), from one run at 15.24 tok/s.

### Breakdown from the traced builds (5 runs per build, workload and cache state)

The trace overhead against the unmodified medians is −0.25 % to +0.07 %, so within
1 % everywhere (acceptance 5). The pilot's four "> 1 %" overheads came from 2-run
medians.

| Warm | Load ms | TTFT ms | Prompt tok/s | Generation tok/s |
| --- | --- | --- | --- | --- |
| W1 `c-fast` | 51.0 | 210.1 | 31.47 | 32.76 |
| W1 `asm-neon` | 67.0 | 213.6 | 34.21 | 35.40 |
| W2 `c-fast` | 51.9 | 360.0 | 32.46 | 30.89 |
| W2 `asm-neon` | 67.9 | 350.0 | 35.53 | 31.59 |
| W3 `c-fast` | 170.3 | 4,165.8 | 32.29 | 29.81 |
| W3 `asm-neon` | 167.4 | 3,929.2 | 34.29 | 29.64 |

- TTFT runs from process entry until the first generated token has been chosen.
- Load runs from process entry to the first forward call; on W3 that includes
  tokenizing the 506-byte prompt.
- `c-acc` and `asm-scalar` take 1.7–2.0× the TTFT of the builds shown. Their rows and
  every cold row are in `bench/m6/summary.txt`.
- Cold TTFT is about 2.9 s (W1), 3.0 s (W2) and 6.6 s (W3) for `asm-neon`.

Forward-pass time by position (warm, W2, ms):

| Build | 0 | 31 | 63 | 127 | 191 | 254 | Growth from 31 to 254 |
| --- | --- | --- | --- | --- | --- | --- | --- |
| `c-acc` | 69.0 | 60.3 | 61.8 | 64.1 | 66.6 | 69.1 | +8.8 |
| `c-fast` | 39.7 | 30.4 | 31.0 | 32.1 | 33.4 | 34.7 | **+4.3** |
| `asm-scalar` | 69.5 | 60.8 | 61.6 | 63.8 | 66.1 | 68.8 | +8.0 |
| `asm-neon` | 37.8 | 27.8 | 28.9 | 31.0 | 33.5 | 35.7 | **+7.9** |

Position 0 includes first-touch page faults.

### Counters (`perf stat`, user space only, warm, 3 runs per group)

W2, medians:

| Build | Cycles | Instructions | IPC | L1D accesses | L2D refills | Branch mispredicts |
| --- | --- | --- | --- | --- | --- | --- |
| `c-acc` | 2.27e10 | 2.46e10 | 1.09 | 8.12e9 | 2.53e8 | 1.84e7 |
| `c-fast` | 1.14e10 | 6.41e9 | 0.56 | 5.04e9 | 2.53e8 | 1.83e7 |
| `asm-scalar` | 2.27e10 | 2.05e10 | 0.90 | 8.15e9 | 2.53e8 | 2.16e7 |
| `asm-neon` | 1.12e10 | 4.61e9 | 0.41 | 4.75e9 | 2.53e8 | 2.16e7 |

Bus accesses (≈ 1.01e9) and L1D TLB refills (≈ 3.96e6) are also the same for all four
builds. W1 and W3 are in `bench/m6/summary.txt`.

### Sizes

| Build | Size | Peak RSS, max over the RSS-recorded runs |
| --- | --- | --- |
| `c-acc` | 773,896 B (static glibc) | 63.98 MiB |
| `c-fast` | 775,088 B (static glibc) | 64.00 MiB |
| `asm-scalar` | 211,520 B | 62.43 MiB |
| `asm-neon` | 211,712 B | **62.43 MiB** (≤ 128 MiB, acceptance 6) |

The RSS-recorded runs are the 360 timing and traced runs under `/usr/bin/time`, 90 per
build. The 72 counter runs under `perf stat` record no RSS (`NA`).

### What the numbers say

- **Generation is limited by memory bandwidth.**
  - All four builds make the same 2.53e8 L2 refills on W2. At 64 B a line, that is
    63.4 MB per forward pass.
  - The weights each token streams come to 60.75 MB: the six layers plus the shared
    32000 × 288 classifier. The KV cache accounts for most of the rest.
  - So `asm-neon` pulls about 2.0 GB/s from DRAM at 31.8 tok/s.
  - Cutting instructions 5.3× against `c-acc` doubles the speed and then stops: IPC
    falls to 0.41.
- **Against GCC's vectoriser:**
  - `asm-neon` is 8 % ahead of `c-fast` at 64 positions and 2.6 % ahead at 255.
  - It is faster at short contexts: 27.8 against 30.4 ms at position 31.
  - The gap closes because our attention cost grows like scalar code (+7.9 ms from
    position 31 to 254, as `asm-scalar`'s +8.0). GCC vectorises run.c's attention
    (+4.3 ms).
  - From about position 190, `c-fast` is the faster build per position. On W3's
    generation, which starts at position 129, `c-fast` is slightly ahead (29.81
    against 29.64 tok/s).
  - Milestone 5 measured AdvSIMD attention at +1.9 % on 255-token runs and dropped
    it under its 3 % rule. This trace data is the evidence for revisiting it, but no
    keep/drop decision is made here.
- **The scalar assembly equals `-O2` C** (0.995–1.001×) while executing 17 % fewer
  instructions.

### Not measured, and why

- **Counters on cold runs:** the counter pass is warm only, by design. Cold runs differ
  only in SD-card time, which the traces show directly.
- **Kernel-side counters and time:** `perf_event_paranoid` is 2, so the counters are
  user space only. System time comes from `/usr/bin/time` (≤ 0.05 s warm).
- **Energy and power:** there is no meter.
- **Multicore:** out of scope; single-threaded first.
- **Per-kernel time:** not profiled in Milestone 6; Milestone 5's `perf record` profile
  stands.

### Limitations

- **Thermal:**
  - Bare board, no heatsink.
  - About half the runs started after the full 180 s cool-down at 48–48.9 °C, not
    below 48 °C.
  - No run was throttled and the clock held 1.4 GHz, so the runs are comparable, but
    the board was warmer than the protocol intended.
- **Timers:** run.c (`c-acc`, `c-fast`) reports its rate from `CLOCK_REALTIME`. NTP
  was synchronised, and no step shows in the spreads. The traced builds use
  `CLOCK_MONOTONIC`.
- **Background activity:** in the pilot, the daily `man-db` job and the logins at
  session start slowed five runs. No system timer was due during `full1` (the next was
  `apt-daily` at 21:19), and the host polled only every 15 minutes.
- **Cold runs** measure this SD card; another card will give different cold
  wall times.

### Pilot (step 2)

`bench/m6/pilot/`, 144 runs at 2 per cell; not results.
- It proved the whole path: stage, start, fetch, summary.
- It surfaced three things:
  1. Five runs were slowed by background activity, as described under Limitations.
  2. Trace-overhead noise from 2-run medians.
  3. The `start` command held its ssh channel for the whole session. That was fixed
     in `b78e17a` before `full1`, and the fixed form returned in 1.6 s on the real
     board.

### Review history

Reports: `reviews/milestone-06-round-1.md` and `reviews/milestone-06.md` (round 2).
Answers: `reviews/milestone-06-responses.md`.

**Round 1: REVISE at `aa202c2`.**
- Codex re-ran the whole clean suite and re-audited all 432 records:
  - every rate against its `.err` file
  - every resource figure against its `/usr/bin/time` record
  - every counter group
  - every flag against its probes
  - every trace

  It found no discrepancy, and it recomputed the medians, ratios and overheads.
- **Its findings,** all in the dev tooling:
  - five medium, which blocked approval:
    - M06-01: non-finite or impossible values accepted
    - M06-02: unchecked clock reads and governor restore
    - M06-03: `start` launching after a failed process check
    - M06-04: incomplete or duplicate counter groups accepted
    - M06-05: flags not checked against their probes
  - three low:
    - M06-06: a trace index error
    - M06-07: a doc path and the RSS scope
    - M06-08: an unchecked hash in the QEMU checker

All eight are fixed, with directed controls; `reviews/milestone-06-responses.md` gives
each fix and its test.
- **New checks:**
  - The summary's self-test now refuses 37 defective sessions (was 15), and the trace
    parser rejects 17 defective traces (was 14).
  - The fake board has two more controls.
  - 16 planted defects are caught (was 9).
- **Two behaviour changes on the board:**
  - A run whose clock reads 1 MHz or more off 1.4 GHz is flagged
    `clock-not-nominal`.
  - A failed clock read, a non-positive wall time (such as a clock step) or a failed
    governor restore stops the cell, so it is rerun.

  Neither affects `full1`: every reading was 1.4 GHz ±2 kHz, and every wall time is
  positive.
- **No measurement was repeated.** The stricter summary tool accepts `full1` and
  regenerates `bench/m6/summary.txt` byte for byte.

**Round 2: APPROVED at `1a33c69`** (2026-12-03).
- All eight round-1 findings are verified closed. Codex added directed probes of its
  own (zero RSS, fractional counts, a governor restored on CPU 1 only, a missing
  remote `pgrep`, the exact 1 MHz clock boundary). No new finding.
- Codex reran a clean `make test` on the exact commit, reproduced all eight benchmark
  binaries and the production binary byte for byte, regenerated the `full1` and pilot
  summaries byte for byte, and caught all 16 planted defects. Its seven fake-board
  controls passed in six consecutive runs.
- It re-audited all 432 records and 120 traces: no discrepancy.
- **Limits to keep stating:** the reviewer did not rerun on the Pi; the native records
  were audited, not remeasured. 209 runs started above 48 °C after the cooling cap,
  though every throttle word is zero and every clock nominal. The power supply and the
  board's earlier environment cannot be established from the records. The
  memory-bandwidth bottleneck and the attribution of the late-context slowdown to
  attention are interpretations of the records, not isolated experiments.

## Milestone 6, steps 0 and 1 (2026-12-01 to 2026-12-02)

No production source changed; `build/arm-llm` is still `4dfcd6d5…`.

**Step 0, board snapshot** (`bench/m6/step0-env.txt`, from `tools/pi_m6_env.sh`):
- Pi 3 Model A Plus Rev 1.0; Debian 12; kernel 6.12.115; firmware of 14 Sep 2026.
- `gpu_mem=16` (ARM 496 MiB); clock synchronised by NTP; `get_throttled` 0x0.
- Cooling, as stated by the user: **bare board, no heatsink, no fan.** The power
  supply was not stated; under-voltage is caught by `get_throttled` on every run.
- The model and tokenizer hashes on the board match the pinned values.
- `perf_event_paranoid` is 2, so `perf stat` runs unprivileged and counts user space
  only. Both planned six-event groups counted at 100 % with no multiplexing:
  - cycles, instructions, L1D refill and access, L2D access and refill
  - cycles, bus access, memory access, L1D TLB refill, branch mispredicts,
    L1I refill

**Step 1, tooling and builds** (WSL and QEMU only; nothing here is timed):
- `make bench-bins` builds the four executables and their traced copies into
  `build/bench/m6/`, with `BUILDINFO.txt` (`bench/m6/BUILDINFO-step1.txt` is a copy).

  | Build | What | Size |
  | --- | --- | --- |
  | `c-acc` | run.c, `-O2`; byte-identical to the suites' `REF_A64` | 773,896 B |
  | `c-fast` | run.c, `-Ofast` | 775,088 B |
  | `asm-scalar` | the frozen Milestone 4 kernels | 211,520 B |
  | `asm-neon` | production, `4dfcd6d5…` | 211,712 B |

  The C sizes include static glibc.
- Traces:
  - The assembly builds go through the test-only `tests/bench/trace_forward.s`,
    linked with `ld --wrap` around `llm_signals_init`, `llm_forward`, `llm_sample` and
    `sys_exit_group`.
  - run.c gets `tests/bench/run_trace.patch`, applied with `--fuzz=0` to a copy of
    the pinned blob, never to the submodule.
  - Both write the same trace format.
- `make bench-check` passed under QEMU: all 8 executables on all 3 workloads exit 0,
  each traced build's stdout equals its unmodified build's, and every trace is valid.
  - **All four builds print identical output on every workload**, `c-fast` included,
    so every whole-run ratio compares the same positions.

    | Workload | N | P |
    | --- | --- | --- |
    | W1 | 64 | 5 |
    | W2 | 255 | 10 |
    | W3 | 255 | 129, so 126 generated |

  - P is the same in every build and equals run.c's own tokenizer count.
  - The record is `bench/m6/qemu-outputs.txt`.
- **Workload replay** (Codex plan review): the kernel suites now replay W2 and W3 from
  their prompt files, teacher-forced along the scalar engine's history for all 256
  positions. The full suite runs on both builds.

  | Suite | Tests | Failed | Bit-exact with its exact model | Argmax differences |
  | --- | --- | --- | --- | --- |
  | production | 2,148 | 0 | 256/256 on both replays | 0 vs the scalar engine |
  | scalar | 2,154 | 0 | 256/256 on both replays | 0 vs run.c |

  - The NEON engine's logit error against the double reference is below the scalar
    engine's on both replays: 2.0e-05 against 3.5e-05 (W2), and 1.8e-05 against
    3.5e-05 (W3).
- `make trace-abi`: the kernel suite (quick mode, 468 passed, 204 ABI-checked calls) and
  the tokenizer and sampler suite (78 passed, 1,381 ABI-checked calls) pass with every
  `llm_forward` and `llm_sample` call going through the trace wrapper.
- `make m6-devtools`:
  - The trace parser's self-test rejects 14 defective traces.
  - The summary tool's self-test refuses 15 defective sessions, each for the reason
    under test.
  - The board tooling runs against a fake board (`tools/check_pi_m6.sh`). It covers
    the whole stage → start → fetch → summary path, 9 hostile prompts arriving byte
    for byte, 10 refusals before any system action, a refused engine failure, an
    ambiguous rate, session resume and the launcher's checks.
  - All 9 planted defects are caught, each by the control aimed at it. The ninth,
    `start-holds-ssh`, was added in `b78e17a` after the pilot.
- Two defects in the new board tooling were found by these controls before any board
  use:
  - `start`'s `pgrep -f pi_m6_session.sh` would have matched the remote shell's own
    command line, so it would always report "already running". It now uses
    `[p]i_m6_session.sh`.
  - A stderr with two `achieved tok/s` lines would have broken the CSV row. Now
    anything but exactly one line is recorded as `NA`, which the summary refuses.

## Milestone 5 results (2026-11-30, approved at `f1387f1` on 2026-12-01)

**Before and after on the Raspberry Pi 3 Model A+.**
- 10 interleaved ABBA pairs per workload, greedy.
- Governor `performance` per session, 1.4 GHz on every run, `get_throttled` 0x0
  throughout, 43–54 °C, no flagged runs, no fan.
- Binaries: the approved Milestone 4 build (`d68a983d…`, rebuilt from `a7a12af`)
  against this milestone's (`4dfcd6d5…`).
- "Positions" is the number of forward calls the **engine itself** executes on that
  workload. It is counted directly by `tools/count_engine_calls.sh`, which links the
  production objects with every `llm_forward` call counted, under QEMU (review
  M05-10). The results are 64, 255 and 222. Codex's independent counters agree, and
  for the long workload the pinned run.c also makes 255 calls.
- Every Pi run of a workload printed the same bytes as that counted engine run. Equal
  bytes alone would not prove equal counts, because decoding is not one-to-one; the
  direct count is the evidence, and `make devtools` re-checks the 255.

| Workload | Positions | Milestone 4 (scalar) | Milestone 5 | Speed-up | Pairs | Raw data |
| --- | --- | --- | --- | --- | --- | --- |
| `-n 64`, "Once upon a time" | 64 | 16.42 tok/s | **35.54 tok/s** | **2.16×** (+116.4 %) | 10/10 | `final-n64.*` |
| `-n 255`, "Lily and Tom went to the big forest" (round 2) | **255** (0..254) | 15.58 tok/s | **31.79 tok/s** | **2.04×** (+104.1 %) | 10/10 | `rerun-final-full255.*` |
| `-n 255`, "Once upon a time" (round 1; **stops at BOS**) | 222 (0..221) | 15.72 tok/s | 32.34 tok/s | 2.06× (+105.8 %) | 10/10 | `final-n255.*` |

The round-1 "255-token" workload actually executed only 222 positions (review M05-04).
Its records are kept and relabelled here. The full-coverage workload replaces it for
every long-context claim and decision.

**What changed:**
- **Kept:** only `llm_matmul` (AdvSIMD, A=2, U=2, R=1, no prefetch).
- **Measured and dropped:** AdvSIMD attention: +1.89 % on the capped workload, and
  **+2.37 % on the full 255-position workload** (round 2, `rerun-att-full255.*`;
  10/10 pairs; below 3 %, so still dropped). Also more accumulators, unrolling, row
  blocks and prefetch.
- **Not attempted:** the small kernels and a vector `expf` (below their screens).
- **Native peak RSS:** at most **62.30 MiB** (63,800 KiB) over the three workloads,
  within the 128 MiB budget (`bench/m5/round2-native-rss.txt`). Round 1 divided KiB by
  1000 (review M05-07).

**Tests,** clean `make test` (`make clean && make test`), all passing:
- smoke, gate 20/20, fixture
- ISA: the self-test with **38 forbidden forms** (11 new by-element and FP16
  look-alikes), the allowed set including every AdvSIMD form `matmul` uses, and the
  production scan
- unit 766, fault 48
- **kernels (production) 1096/1096**
- **scalar build: 1100/1100**, and the scalar CLI reproduces the pinned fixture
- tokens 78, gen 104, own 289, cli 105, RSS under the gate

**Mutation:** the full run is **99/99 killed** (90 minutes). The only timeout is the
expected FIFO-hang mutant 13, which the CLI suite also kills by assertion.

**Production code:** 3,839 lines of assembly in 18 modules. The binary is 211,712
bytes, SHA-256 `4dfcd6d5…`.

These are A/B measurements for the keep decisions, not the Milestone 6 benchmark.
That benchmark (the C reference, cold and warm caches, load time, time to first
token) is still to come.

### Review history

Reports: `reviews/milestone-05-round-1.md`, `reviews/milestone-05-round-2.md` and
`reviews/milestone-05.md` (round 3). Answers: `reviews/milestone-05-responses.md`.

- **Round 1: REVISE at `c1076c9`.** 7 findings (M05-01 to M05-07: 4 medium, 3 low).
  The scalar fixture check, the variant gate, stale objects after a parameter change,
  the "255-token" workload that stopped at 222 positions, the A/B summary's
  validation, `stream_read` input bounds, and a KiB/MiB slip. All fixed; the long
  workload was replaced and remeasured on the Pi.
- **Round 2: REVISE at `ad7f69e`.** 4 findings (M05-08 to M05-11: 3 medium, 1 low),
  all in helper scripts, none in the kernel. A skipped failed build in
  `check_mm_params.sh`, lost exit statuses in the Pi launcher, a position count that
  came from the reference rather than the engine, and the prompt interpolated into a
  remote shell command. All fixed, each with a control and a planted-defect check.
- **Round 3: APPROVED at `f1387f1`** (2026-12-01).
  - All 11 earlier findings are verified resolved.
  - Codex reran a clean `make test`, a byte-identical rebuild in a second build
    directory, and a staged audit of all 99 mutants: 99/99 detected.
  - Its own probes: the helper and gate failure paths, the engine counter (64 / 222 /
    255 calls, stdout equal to production, exit statuses kept), the board script with
    9 hostile prompts, and a recomputation of all 21 A/B datasets.
  - One low, nonblocking note, **M05-12**: ARCHITECTURE.md still gave the binary size
    as about 156 KB. It now gives the current 211,712 bytes.
  - Remaining limits: the native timings were audited, not remeasured by the
    reviewer; the engine counts come from QEMU; an explicitly empty prompt makes the
    launcher fall back to its default prompt.

## Milestone 5, steps 3 and 4: attention and the small kernels (2026-11-30)

**Re-profile after step 2** (`bench/m5/step2-profile.txt`, production build, Pi 3 A+, 1.4 GHz):

| Symbol | 16 tokens | 255 tokens |
| --- | --- | --- |
| `llm_matmul` | 80.5 % | 83.6 % |
| `llm_attention` | 0.8 % | **10.2 %** |
| `llm_exp` | 2.2 % | 3.2 % |
| `llm_softmax`, `llm_swiglu`, `llm_rmsnorm`, `llm_add`, `llm_rope` | < 0.5 % each | < 0.4 % each |

Generation runs at 0.41 instructions per cycle, so it is dominated by memory stalls.

**Native peak RSS** (`/usr/bin/time -v`, `bench/m5/step2-native-rss.txt`):
- **59.83 MiB** (61,264 KiB) at 64 tokens and **61.95 MiB** (63,440 KiB) at "255",
  against the 128 MiB budget. Corrected in round 2 (review M05-07): round 1 divided
  KiB by 1000 and reported 61.3 / 63.4.
- The "255"-token output is byte-identical to the scalar build's (`aed31b5d…`). That
  run stops at BOS after 222 positions (review M05-04).

**Step 3: AdvSIMD attention, measured and dropped.**
- *The variant:*
  - the score dot product in the matmul order with two accumulators
  - the weighted value sum vectorised across elements in 16-float blocks held in
    registers over all t, with per-element order unchanged, so it is bit-identical
    to the scalar sum
- *Under QEMU:* bit-exact against its exact model, and 80 new guard-page cases clean.
- *The rule,* fixed in PLAN.md before measuring: decide on 255-token runs, and no
  regression at 64.

| Workload | step 2 | AdvSIMD attention | Change | Pairs |
| --- | --- | --- | --- | --- |
| 255 tokens | 32.36 | 32.97 | +1.89 % | 10/10 |
| 64 tokens | 35.53 | 35.72 | +0.53 % | 10/10 |

- *Decision:* below 3 %, so **dropped**. `attention.s` is the approved scalar code
  again; the production binary is byte-identical to step 2's (`4dfcd6d5…`).
- *Tests kept,* because they cover the scalar kernel too: head sizes 2–66 and 80
  guard-page attention cases (`q`, the K/V cache, `att`, `xb`).
- *One outlier:* one unflagged step-2 run at 255 tokens measured 30.16 tok/s
  against 32.3 for the other nine.

**Step 4: the small kernels and a vector `expf` are not attempted.** None reaches its
screen: 6 % for a small kernel, 10 % for `expf` (3.2 %).

## Milestone 5, step 2: `llm_matmul` with AdvSIMD (2026-11-30)

**Design.** `llm_matmul` is now one parameterised AdvSIMD kernel in `kernels.s`:
- **Parameters:** A accumulators, U vectors per loop, R rows per block, PF prefetch
  bytes. They are set with `as --defsym` from the Makefile; illegal combinations fail
  at assembly.
- **Numerics:** only A changes them. `kernel_test.c` (`neon_matmul`) models the order
  exactly:
  - vector k goes into accumulator k mod A, with `fmla`
  - the accumulators combine as (a0+a1)+(a2+a3), the lanes as (l0+l1)+(l2+l3)
  - the tail is added with `fmadd`
- **Exact model of the build:** the production `kernel_test` runs a full C forward pass
  with that matmul. So the production assembly is still checked **bit for bit** at
  every position, as well as against the scalar engine and the double reference.

**Variants.** Each was checked under QEMU before timing (quick kernel suite, guard
pages, ISA scan): 23 configurations, all passing (`tools/mm_variants.sh`).

**A/B on the Pi 3 A+.** 10 interleaved ABBA pairs of 64-token greedy runs each, at
1.4 GHz, `get_throttled` 0x0 throughout, 42–52 °C. Raw CSVs and summaries are in
`bench/m5/ab*`. Each candidate was compared with the best so far; keep needs ≥ 3 %
on the median and ≥ 8/10 pairs.

| Candidate | vs | Median tok/s | Change | Pairs | Decision |
| --- | --- | --- | --- | --- | --- |
| A1 U1 R1 | scalar (16.41) | 29.66 | +80.7 % | 10/10 | keep |
| A2 U2 R1 | A1 | 35.54 | +19.9 % | 10/10 | **keep** |
| A4 U4 R1 | A2 U2 | 36.47 | +2.6 % | 10/10 | drop (< 3 %) |
| A2 U4 R1 | A2 U2 | 36.23 | +1.9 % | 10/10 | drop |
| A2 U8 R1 | A2 U2 | 36.17 | +1.75 % | 10/10 | drop |
| A4 U8 R1 | A2 U2 | 36.53 | +2.75 % | 10/10 | drop |
| A2 U2 R2 | A2 U2 | 22.51 | −36.6 % | 0/10 | drop |
| A2 U4 R2 | A2 U2 | 20.97 | −40.9 % | 0/10 | drop |
| A4 U4 R2 | A2 U2 | 21.10 | −40.6 % | 0/10 | drop |
| A2 U4 R4 | A2 U2 | 16.87 | −52.5 % | 0/10 | drop |
| A4 U4 R4 | A2 U2 | 17.01 | −52.1 % | 0/10 | drop |
| A2 U2 PF512 | A2 U2 | 17.04 | −52.0 % | 0/10 | drop |
| A2 U2 PF1024 | A2 U2 | 7.91 | −77.7 % | 0/10 | drop |
| A2 U4 PF512 | A2 U2 | 26.58 | −25.1 % | 0/10 | drop |
| A2 U4 PF1024 | A2 U2 | 27.28 | −23.1 % | 0/10 | drop |

**Result:**
- Production is **A=2, U=2, R=1, no prefetch: 35.5 tok/s against 16.4 scalar (2.16×)**,
  at 64 tokens on the board.
- Every variant's output was byte-identical to the pinned fixture (`32680de0…`).
  The 0.5 % run-to-run spread is far below the 3 % threshold.

**Tests.**
- **Production `kernel_test`:** 975/975, including bit-exactness against the A=2 exact
  model at every forward position (16 + 8 + 64 + 256), the 1,306 guard-page cases, and
  the 64-step fixture byte for byte.
- **Scalar-reference build:** 979/979, and the scalar CLI still reproduces the
  pinned fixture. One new assertion pins a real difference between the two orders.
  With `+inf` and `-inf` products in one row, the NEON order gives NaN, because they
  meet in the final combine. The scalar order gives `+inf`, because `fmaf` adds the
  exact `-1e60` to an accumulator that is already `+inf`. Each build is checked
  against its own expected behaviour.
- **Other suites:** tokens 78, gen 104, own 289, cli 105 (the generated text is
  unchanged), and RSS under the gate.
- **Mutation:** the Milestone 2 "matmul unfused multiply-add" mutant (25) now
  targets the `fmla`. Eight new mutants (92–99) cover the tail length, a dropped
  accumulator, the wrong accumulator assignment, a main-loop off-by-one, d8/d9 not
  restored, the row stride in elements, one vector read too many, and the last
  vector without a count check. **9/9 were killed by assertions, with no timeouts.**
  One deviation: `kernel_test.c` was edited while that mutation run was in progress
  (only the scalar-build branch of the overflow assertion), so some mutants ran with
  the edited file. The production branch is identical in both versions.

**Observations, not explained:**
- **Row blocks and software prefetch** are both much slower. Each adds concurrent
  or out-of-order access streams to what is otherwise one sequential stream per
  matrix row. The hypothesis is interference with the A53's hardware prefetcher,
  consistent with the 256-byte prefetch anomaly in the step-0 roofline. It is a
  hypothesis; it was not measured with PMU events.
- **Close to bandwidth:** at 35.5 tok/s the weights stream at about 2.2 GB/s,
  close to the 2.4 GB/s one plain NEON read loop reached in step 0. This is why more
  accumulators or unrolling gain only 2–3 %.
- **One outlier:** one A1 run in the first comparison measured 20.6 tok/s, without a
  flag, against 29.6–29.7 for the other nine. It is reported as measured and does not
  change any decision.

## Milestone 5, step 1: test scaffolding (2026-11-30)

Step 1 changes test code only; the production executable is unchanged.

- **Scalar-reference build.**
  - `tests/oracle/kernels_scalar.s` and `tests/oracle/attention_scalar.s` are
    byte-identical copies of the approved Milestone 4 kernels (`a7a12af`).
    `make scalar-provenance` checks this against git.
  - They build `kernel_test_scalar` (the whole kernel suite) and `arm-llm-scalar` (the
    CLI) under their original symbol names. They are never linked into production.
  - `make scalar` runs both: kernel suite 975/975, and the scalar CLI reproduces the
    pinned fixture byte for byte. It is part of `make test`.
- **Criteria against the scalar engine** (decision 2).
  - Every forward-pass position also applies the `err_ok` rule with the scalar engine
    in run.c's place: the logits, each layer's K and V rows, and each head's
    attention row.
  - The teacher-forced argmax rule is `argmax_equiv`. Its negative controls include
    the case where A and B are a near-tie but C was chosen, which must fail.
  - Both builds pass trivially for now, because production is still scalar.
- **Long context.** A 256-position teacher-forced run on a second prompt
  ("The little dog wanted to play in the park with his friend"), in full mode only.
- **Guard pages.** `llm_matmul` runs with `x`, `w` and `xout` all against `PROT_NONE`
  pages, both end-flush and start-flush:
  - `n` = 0..70 with `d` ∈ {0,1,2,3,4,5,7,8,9}, plus long rows (`n` = 250..290)
  - 1,306 cases, all clean
  - a control proves a 1-float overread does fault
- **The scalar engine's own error against the double reference** (the margins the
  NEON kernels must meet):

| Run | logits (max abs) | max \|logit\| | KV | attention |
| --- | --- | --- | --- | --- |
| stories15M, 64 positions | 3.65e-5 | 25.4 | 8.59e-6 | 1.23e-6 |
| stories15M, 256 positions | 5.37e-5 | — | 1.11e-5 | 2.11e-6 |
| GQA synthetic, 16 positions | 1.75e-5 | 9.27 | 1.21e-5 | 9.45e-6 |
| MQA synthetic, 8 positions | 2.57e-6 | 5.6 | 5.46e-7 | 3.25e-7 |

- **Cost:** `make kernels` now takes about 5.5 minutes under QEMU, up from 1.5, almost
  all of it the 256-position run. `make scalar` takes the same again. The mutation
  test uses quick mode, which skips the long run.

## Milestone 5, step 0: baseline on the board (2026-11-30)

These are real-hardware measurements on the Pi 3 Model A+:
- Session: governor `performance` (restored to `ondemand` afterwards), `gpu_mem=16`,
  Debian 12, kernel 6.12.109, no fan.
- Every engine run was at 1.4 GHz with `get_throttled` 0x0, 43–51 °C.
- Raw logs are in `bench/m5/`. The tooling: `tools/pi_m5_deploy.sh`,
  `tools/pi_bench.sh`, `tools/pi_profile.sh` and `tests/bench/stream_read.c`.

**Baseline, the unchanged Milestone 4 binary, 10 runs each:**

| Workload | tok/s (min–max) | Spread | Output |
| --- | --- | --- | --- |
| 64 tokens | 16.41–16.43 | 0.1 % | matches the reference fixture on every run |
| 255 tokens | 15.71–15.73 | 0.1 % | identical across runs |

The noise floor is about 0.1 %, far below the 3 % keep threshold. One 64-token run
was flagged only because `vcgencmd` read 1,400,002,000 Hz. `pi_bench.sh` now treats
differences under 1 MHz as the same clock.

**Profile** (`perf record`, debug build):

| Symbol | 16 tokens | 255 tokens |
| --- | --- | --- |
| `llm_matmul` | 90.7 % | 91.8 % |
| `llm_attention` | 0.4 % | 5.2 % |
| `llm_exp` (softmax, swiglu) | 1.0 % | 1.6 % |
| everything else | < 1 % each | < 0.3 % each |

The core retires 0.90 instructions per cycle.

**Roofline (diagnostic):**
- One NEON read loop reaches **2.4 GB/s**, and **2.9 GB/s** with a prefetch 512 or
  1024 bytes ahead. A 4-mod-16 start address, like the mapped weights, costs nothing.
- A 256-byte prefetch distance is **pathological: 0.6 GB/s**, slower than none,
  in both passes. A 128-byte distance is also worse than none.

**What this means for the plan:**
- `matmul` is **latency-bound, not bandwidth-bound.** It does about 15.2 M
  multiply-adds per token in about 85 M cycles, so roughly 5.6 cycles each. That
  fits one `fmadd` dependency chain (4-cycle latency). The engine reads the weights
  at about 1.0 GB/s, against at least 2.4 GB/s available. Several NEON accumulators
  should help a lot. The step-0 stop question does not arise.
- The prefetch variants in step 2 test **512 and 1024 bytes** (and none). 256 bytes is
  recorded as a known bad distance, not retried blindly.
- Small kernels and a vector `expf` are below the 6 % and 10 % screens and are not
  attempted.
- Attention is 5.2 % now. Once `matmul` is faster its share rises, so it is
  re-profiled after step 2 before step 3 is decided.

## First native run on the Raspberry Pi 3 Model A+ (2026-11-30)

This is real hardware, not QEMU. It is a **functional check only**, not a benchmark.

- **Board:** Raspberry Pi 3 Model A Plus Rev 1.0, `aarch64` 64-bit OS, 4 cores,
  416 MB visible to Linux, 256 MB available. Reached over SSH from WSL.
- **Files:** the production binary (`d68a983d…c27`, Milestone 4 as approved), the model
  and the tokenizer were copied with `scp`. All three SHA-256 values on the Pi matched
  the host.
- **Command:** `./arm-llm stories15M.bin -z tokenizer.bin -t 0 -n 64 -i "Once upon a time"`
- **Result:** exit 0, 234 bytes of stdout, SHA-256
  `32680de023a55d9eda57ec35c0a134eac7907285edf9b83827a946e2afaadfb5`, which is
  **identical to the committed greedy fixture** (`tests/fixtures/reference/greedy_stdout.txt`).
  The static binary runs natively on the Cortex-A53 with no changes.
- **Board state:** the clock was 1.4 GHz before and after, `get_throttled` 0x0
  both times, and the temperature went from 37.6 °C to 40.8 °C.
- **Not recorded or not comparable:**
  - The run was a single one, with the page cache in an unknown state, so the
    engine's own `15.79 tok/s` and the 4.15 s wall time are indicative only. Nothing
    here is a benchmark.
  - Peak RSS was not measured: `/usr/bin/time` is not installed on the Pi. The
    128 MiB native-RSS gate is therefore still **pending**.
  - The governor and the GPU memory split were not recorded.

## Hardware target correction (2026-11-30)

The user corrected the physical target. It is a **Raspberry Pi 3 Model A+**, not a
Model B:
- Broadcom BCM2837B0
- quad-core Cortex-A53 at 1.4 GHz
- **512 MB RAM**

Earlier text in this file, in PLAN.md and in the review reports says "Pi 3B" or
"Pi 3 Model B". It is kept as written for the audit trail; read it as this board.

**Completed milestones are not invalidated:**
- The BCM2837B0 has the same Cortex-A53 cores and instruction set as the BCM2837:
  ARMv8.0-A, AdvSIMD, CRC32, no crypto. `-mcpu=cortex-a53`, the ISA denylist and
  `make isa` are therefore unchanged and still exactly right.
- Every result so far is from QEMU (`-cpu cortex-a53`), which models the core and not
  the board. None of it depended on the board model, its clock or its RAM size.
- No native measurement had been made, so no recorded number changes.

**What changed:**
1. **Memory budget.** 512 MB is shared with the kernel, the OS and the GPU split, so
   the engine's peak RSS must stay **≤ 128 MiB**. stories15M uses about 62 MiB: weights
   plus state at context 256.
   - `make rss` (`tools/measure_rss.sh`) now fails at ≥ 128 MiB instead of 256 MiB. The
     current QEMU peak, 70.5 MiB including about 8 MiB of QEMU, passes.
   - FP32 stories42M (about 160 MiB) and stories110M (about 420 MiB) are out of the
     budget, which gives Milestone 7 (INT8) more weight.
2. **Benchmark protocol** (PLAN.md, Milestone 6). Each run must record:
   - the board model and the clock
   - the BCM2837B0's 60 °C soft limit, where it drops from 1.4 GHz to 1.2 GHz
   - temperature, throttle and under-voltage state
   - cooling, power, the GPU split and `free -m`
   - cold vs warm page cache
   - that no network traffic ran during timing (the 3A+ has Wi-Fi only)
3. **Documentation.** CLAUDE.md and AGENTS.md now have a target-hardware section.
   README.md, PLAN.md, ARCHITECTURE.md and the comments in `tools/check_isa.sh` and
   `tools/measure_rss.sh` name the A+.

The roadmap is unchanged: Milestone 4 continues, then NEON (5), benchmarks (6) and
INT8 design (7).

## Milestone 4 results (2026-11-30, approved at `3a5e8c8`)

All results are from QEMU user-mode emulation (`-cpu cortex-a53`); they are functional
evidence only.

**What changed:**

| Gap | Fix |
| --- | --- |
| G1 SIGPIPE | ignored; a closed reader → `EPIPE` → message, exit 1 |
| G2 EAGAIN | `llm_write_all` waits in `ppoll(POLLOUT)` and resumes |
| G3 SIGBUS from a truncated mapped file | handler: fixed message, `exit_group(1)` |
| G4 errno shown on any error | errno shown only for syscall-derived statuses |
| G5 ownership (review M03-04) | committed live-table tests of mappings and fds |
| G6 failure sweep | every mmap and open of a full run is failed in turn |

New: the module `signal.s`, the status `LLM_E_SIGNAL` (26), and syscalls `ppoll` (73)
and `rt_sigaction` (134). ARCHITECTURE.md has the full syscall inventory. Production
code is now 3,587 lines of assembly in 18 modules, and the binary is 208,824 bytes.

**Results** (`make test`, clean build):

| Suite | Result |
| --- | --- |
| own_test (new) | **283/283**. Mappings and fds are released exactly for every model and tokenizer manifest file, a healthy stories15M run, and prompt/token/write/clock failures. The sweep failed 6 mmaps and 2 opens in turn and reached all 5 stages. Signals: SIGBUS and SIGPIPE behaviour, each with a negative control |
| fault | **48/48** (+9): scripted EAGAIN/ppoll cases, and a real 256 KiB non-blocking pipe drained late, with real EAGAIN observed |
| cli | **105/105** (+4): stdout `/dev/full` → errno 28; a reader already closed → errno 32 with exit 1, not SIGPIPE; stderr closed; both closed |
| unit / kernels / tokens / gen / gate | 766/766, 431/431, 78/78, 104/104, 20/20 |
| rss | 70.3 MiB peak including QEMU, under the **128 MiB** gate (tightened for the 512 MB Pi 3 A+) |
| isa, smoke, fixture | pass; greedy output still byte-identical |

Mutation test: **86/86 killed**, including 13 Milestone 4 mutants: the signal policy,
EAGAIN/ppoll handling, Codex's M03-04 arena-leak NOP, four sibling leaks, and a
wrong-length unmap. The only timeout is the expected FIFO-hang mutant.

**Changed test contract:** a Milestone 1 unit test expected `-EAGAIN` from a full
non-blocking pipe. That call now waits, so the test drains the pipe from a child and
checks that every byte arrives in order.

### Round 1 review: REVISE at `19af304` (2026-11-30)

Codex found 1 medium and 1 low; there were no critical or high findings. Responses
are in `reviews/milestone-04-responses.md`.

- **M04-01 (medium).** A SIGBUS blocked by the launcher stayed blocked after a
  successful `llm_signals_init`, so a truncated mapping never reached the handler
  (under QEMU it hung). The fix: `llm_signals_init` now also calls `rt_sigprocmask`
  (135) with `SIG_UNBLOCK` for the SIGBUS bit alone. A failure is `LLM_E_SIGNAL`
  with errno.
- **M04-02 (low).** The docs said the other signals were reset to their defaults.
  They are in fact inherited through exec. The docs now say so, and a test pins it.

Round-2 results, from a clean `make test`:
- own_test **289/289** (+6): the blocked-SIGBUS truncation case, with a 10 s
  watchdog; the inherited mask and dispositions; each of the 3 policy syscalls failed
  in turn.
- Every other suite is unchanged: unit 766, fault 48, kernels 431, tokens 78, gen
  104, cli 105, gate 20, isa, smoke and fixture pass.
- RSS: 70.5 MiB peak including QEMU.
- Production code: 3,600 lines in 18 modules; the binary is 209,760 bytes.
- Mutation: the 5 new mutants (87–91) for the unblock step were all killed by
  own_test assertions, with no timeouts. The earlier signal mutants 74–77, rerun,
  were all killed.

### Round 2 review: APPROVED at `3a5e8c8` (2026-11-30)

- Both round-1 findings are resolved. There are no new findings.
- Codex independently reran a clean `make test`, a byte-identical rebuild, and a
  staged audit of all 91 mutants: 91/91 detected. The only timeout was the
  expected FIFO mutant 13.
- It also ran 18 extra signal-policy cases, all passing:
  - mask arithmetic over five starting masks
  - a pending blocked SIGBUS delivered on unblock
  - four errnos at each of the three policy syscalls
- A CLI run with `rt_sigprocmask` substituted to fail exits 1 before loading the
  model, with `cannot install the signal policy (errno=1)`.
- The round-1 report is archived as `reviews/milestone-04-round-1.md`.
- Remaining limits:
  - Native Pi 3 A+ validation is still pending.
  - A reader that never drains can block output indefinitely; there is no timeout.
  - The fatal handler's diagnostic is best effort if stderr is broken.

## Milestone 3 results (2026-11-30, approved at `d20f00f`)

All results are from QEMU user-mode emulation (`-cpu cortex-a53`); they are functional
evidence only. Performance is not measured until Milestone 6.

**What exists now:**
- The production binary generates text by itself. It has run.c's `generate` mode and
  flags (`-n -i -t -p -s -z`), plus `-k` (top-k), `-c` (context length) and `--info`
  (the old summary mode).
- New modules: `mapfile.s`, `tokenizer.s`, `sampler.s` and `generate.s`. `main.s` was
  rewritten, and `str.s`, `io.s` and `sys.s` gained functions.
- Production code is 3,491 lines of assembly in 17 modules. The binary is 198,512
  bytes.
- `make isa` is clean.

**Results** (`make test`, from a clean build):

| Check | Result |
| --- | --- |
| **Main check:** `arm-llm stories15M.bin -z tokenizer.bin -t 0 -n 64 -i "Once upon a time"` | stdout is **byte-identical** to the committed reference output. The production binary alone, with no C in the loop |
| Sampled generation (10 configurations: 8 seeds, temperatures 0.5–1.0, top-p 0 (off)/0.5/0.8/0.9/0.95/1, empty and non-ASCII prompts, context clamping, stories15M plus synthetic GQA/MQA models with their own tokenizers) | stdout **byte-identical** to the pinned run.c built for AArch64 under the same QEMU |
| Tokenizer vocabulary and lookup | every token's bytes and score equal run.c's; 20,000 random lookups agree, including non-members |
| Encode | identical to run.c for 3,116 strings: ASCII, the fixture prompt, multi-byte UTF-8 up to 4 bytes, invalid bytes, empty text, every BOS/EOS combination |
| Decode and the printable filter | identical to run.c for every token after BOS and after another token, on 3 vocabularies (stories plus two synthetic ones with odd `<0x..>` pieces) |
| Encode on a 50-token vocabulary with 2/3/4-byte UTF-8 tokens | 48 strings identical to run.c; byte fallbacks outside the vocabulary rejected with `LLM_E_TOKEN` |
| Tokenizer file corpus | 17 files: 13 malformed, each rejected with the expected status and message; 4 valid edge cases accepted (no `" "` token, two synthetic vocabularies, a 2-token vocabulary) |
| Random numbers | the `u32`/`f32` streams are bit-identical to run.c's |
| `sample_mult`, `sample_topp`, full `llm_sample` | same choice as run.c in every case where run.c's result is defined (see the differences below) |
| `llm_parse_f32` | the same float as `atof` for every accepted form |
| tokens suite | **78/78** |
| gen_test (review M03-01) | **104/104**: clock reads routed through a link wrapper. Start, end and every read failing; garbage-then-fail; fixed times give an exact rate; the seed from fixed, failing and real clocks |
| cli suite | **101/101**. Covers: new flags, flag errors, tokenizer errors from the manifest, prompt too long, missing space token, out-of-vocabulary prompt bytes, a sampled story that ends at BOS, the default clock seed, `-n 1`, top-k reproducibility, and closed stdout → `errno=9`. Plus 5 oracle-gate controls (review M03-02): every reference run must exit 0 |
| unit / fault / kernels / gate | 766/766 / 39/39 / 431/431 / 20/20 |
| rss | generation peak (32 tokens, ctx 256) **67.9 MiB** including QEMU; gate < 256 MiB at the time (128 MiB since the hardware correction) |

Mutation test: **73/73 killed**. That includes 30 Milestone 3 mutants covering the
tokenizer, sampler, generation loop, CLI and clock handling. The first run killed
62/67; see item 2 below.

**Issues found and fixed during Milestone 3:**
1. **Out-of-vocabulary ids in encode (memory safety).** A vocabulary under 259 tokens
   does not cover the byte-fallback range. A prompt byte could then produce an id ≥
   vocab_size, and the merge loop read `ent[id]` past its array and copied bytes into
   the scratch buffer at an unchecked length. A 40-byte prompt on the synthetic 50-token
   model crashed with SIGSEGV; shorter ones printed garbage. stories15M (32,000 tokens)
   cannot reach this. Every id is now checked before merging (`LLM_E_TOKEN`). Covered
   by tok_test, two CLI cases and two mutants.
2. **Five gaps found by the first mutation run** (62/67 killed). None hid a wrong
   result in the engine, but each would have let a real bug through:
   - The sorted vocabulary order was not checked directly. A self-consistent wrong
     order still looks up correctly. The `strcmp` order is now asserted.
   - 4-byte UTF-8 grouping was not exercised: the stories vocabulary has no 4-byte
     tokens. Encode now also runs on a synthetic vocabulary that has them.
   - Neither `coin < cdf` nor top-p's `cumulative > topp` was tested at its exact
     boundary. Cases with exact float values were added.
   - No test run generated BOS. A sampled run whose story ends at step ≤ 112 (seed 27)
     was added.
3. **Sampler heapsort** had both sift comparisons inverted, and **parse_f32** counted
   leading zeros as significant digits. Both were caught by tok_test during
   development.
4. **Codex round 1, M03-01: clock failures were used as valid times.** Generation
   timing and the default seed ignored `clock_gettime`'s return value. Now:
   - a failed timer read suppresses the rate, with a stderr warning
   - a failed seed read is `LLM_E_CLOCK`
   - new `gen_test`
5. **Codex round 1, M03-02: the CLI differential check trusted a failed reference.** A
   run.c that printed the right text and then exited 42 still passed. Every reference
   run must now exit 0, and negative controls prove it.
6. **Codex round 1, M03-03:** the docs wrongly said run.c overruns its buffers on a
   prompt longer than the context. It truncates; rejecting is our policy choice.

**Deliberate differences from run.c** (all documented in ARCHITECTURE.md):
- stricter tokenizer validation
- an error instead of token −1 when the `" "` token is missing
- an error for a prompt longer than the context
- top-p ties ordered by token id
- the argmax when no top-p candidate reaches the cutoff
- decimal flags only, with negative values and top-p > 1 rejected
- monotonic timing

**Interface changes:**
- The model loader's error messages are now generic (`model: cannot open file`, …), so
  the tokenizer can use the same text.
- New status codes 18–25 (tokenizer header, length, NUL, duplicate, missing space
  token, prompt, write, clock).
- New functions: `llm_clock_seed` and `llm_generate`.

**Not yet:**
- chat mode
- the detailed benchmark mode
- NEON and performance work

## Milestone 2 results (2026-11-29, approved at `cbbc95b`)

All results are from QEMU user-mode emulation (`-cpu cortex-a53`); they are functional
evidence only. Performance is not measured until Milestone 6.

**What exists now:**
- `llm_forward` runs the complete llama2.c transformer forward pass in scalar AArch64
  assembly (no NEON yet), using its own exp, sin and cos (no libm).
- New modules: `mathf.s`, `kernels.s`, `attention.s`, `rope.s`, `forward.s`.
- Production code is 1,929 lines of assembly in total. The binary is 171,208 bytes.
- `make isa` is clean.

**Results** (`make kernels`, part of `make test`):

| Check | Result |
| --- | --- |
| `llm_expf` | **0 ulp against `(float)glibc exp((double)x)`** on 16.7M inputs (agreement with that oracle, not a correct-rounding proof) |
| `llm_exp` | ≤ 1 ulp on 1.2M inputs |
| `llm_sincos` | ≤ 1.1e-16 absolute on 1.5M inputs, no non-finite results |
| RoPE tables (revised after review M02-01) | Mathematical angle in double, one float rounding. Error vs binary128 = 2.98e-8 (the float rounding limit) on 5 shapes up to ctx 2^20; within the derived run.c bound (≤ 0.54 of it) |
| matmul, rmsnorm, softmax, SwiGLU, add, RoPE, attention (MHA, GQA ×2, ×4, MQA; pos 0, mid, ctx−1) | **bit-identical** to operation-identical C references; within worst-case bounds of the pinned run.c |
| Causal mask | NaN poisoned into cache rows after `pos` never reaches the output |
| Forward pass (stories15M 64 positions, synthetic GQA 16, MQA 8) | logits and every layer's KV-cache **bit-identical** to the operation-identical reference at every position |
| Forward error vs a double-precision oracle, checked **per row** (1,480 local checks, revised after M02-02) | all finite; e_asm ≤ 2·e_run.c + 2⁻¹⁶·max. stories15M: logits 3.65e-5 vs 3.45e-5, KV 8.6e-6 vs 1.11e-5. The separately computed *maxima* of local relative error differ by ≤ ~1.4× per tensor type (not a per-row ratio: single rows reach 11×, inside the budget) |
| Comparator negative controls | NaN/Inf from each side, the masked later position, and a 1e-3 relative error are all rejected |
| Argmax | matches run.c at every position: 0 mismatches |
| **Greedy decoding** (64 steps, "Once upon a time", run.c tokenizer + **asm forward** + argmax) | reproduces the committed x86-64 reference fixture **byte for byte** |
| Totals | 431/431 checks, 208 ABI-checked calls |

Mutation test: **43/43 killed**. The 19 Milestone 2 mutants, including `RoPE angle
rounded to float`, added after review M02-01, (unfused matmul,
epsilon, missing max subtraction, SiLU sign, RoPE sin/cos swap, k rotated past kv_dim,
GQA head map, causal off-by-one, missing attention scale, skipped residual, RoPE row,
pos check, exp/sincos reduction terms, sincos quadrant, RoPE exponent, missing tables,
classifier pointer) are all caught by the kernel suite.

The rest of `make test` is green from clean:

| Suite | Result |
| --- | --- |
| unit | 766/766 |
| fault | 39/39 |
| cli | 48/48 |
| gate | 20/20 |
| fixture | pass |
| isa | pass |
| rss | 70.5 MiB |

**Interface changes:**
- `LlmState` grew to 144 bytes, adding `rope_cos` and `rope_sin`. stories15M state at
  ctx 256 is now 3,732,992 bytes.
- New status codes `LLM_E_TOKEN` (16) and `LLM_E_POS` (17).
- Context length is capped at 2^20.

**Not yet:**
- the tokenizer and sampling in assembly (Milestone 3); greedy decoding currently runs
  only from the test harness
- a CLI generation mode
- NEON and performance work

## Review status and user waiver for Milestone 1 (2026-11-29)

The Codex runs were interrupted twice, first by its sandbox and then by OpenAI's
cybersecurity content filter. They still produced:

- **Milestone 0: APPROVED** (`reviews/milestone-00.md`, round 2).
- **Milestone 1, round 2 on `e2260a5`: REVISE.** Its three findings (arena alignment,
  ISA coverage, failure postconditions) had already been fixed in `2a914e8`.
- **Milestone 1, round-3 evidence on `2a914e8`:**
  - full gate green and 24/24 mutants killed
  - both round-2 reproducers now rejected
  - one new gap: zero words in executable bytes went undecoded because `objdump`
    elides them. Fixed in the published commit with `objdump -z`, an elision check
    and a new self-test case.

No round-3 verdict file was written. Given these facts, the user chose to **waive the
final Milestone 1 verdict**, publish, and start Milestone 2.

**Milestone 1 does not carry a Codex APPROVED verdict.** Every finding raised so far is
fixed, with regression tests (`reviews/milestone-01-responses.md`). A later Codex round
may still review the published commit; any findings would be fixed in a follow-up.

## Milestone 1 results (2026-11-29, published at `2a914e8`)

All results below are from QEMU user-mode emulation (`qemu-aarch64 -cpu cortex-a53`) on
the x86_64 WSL2 host. They are functional evidence only.

### Production binary

- `build/arm-llm` is 156,016 bytes, built from 8 handwritten assembly modules.
- It is linked with `ld -static -z separate-code -z noexecstack`.
- `readelf -lW` shows `LOAD` segments `R` (headers), `R E` (`.text` only), `R`
  (`.rodata`) and `RW` (`.bss`), a non-executable `GNU_STACK`, and no `INTERP` or
  dynamic section.
- `make isa` passes: only BCM2837 Cortex-A53 instructions, and `.text` is the only
  executable section.

### Test results (`make test`, from a clean build)

| Suite | Result | What it covers |
| --- | --- | --- |
| smoke | pass | Milestone 0 gate (hardened, see M0 responses) |
| gate | **20/20** | Gate false-pass regressions, fixture integrity, download integrity |
| fixture | pass | Pinned inputs verified; greedy stdout byte-identical to the committed fixture |
| isa | pass | Self-test: 26 forbidden forms; 8 single-defect executables each flagged for the right reason; allowed set clean. Then every executable byte of the production binary (loader view) and the sources |
| unit (`tests/harness/test_main.c`) | **737/737** | See below |
| fault injection (`tests/harness/fault_test.c`) | **39/39** | See below |
| cli (`tests/cli/run_cli_tests.sh`) | **48/48** | See below |
| rss | pass | Fails at ≥ 256 MiB |

Unit, 200,552 calls into the assembly, every one ABI-checked. Added in round 2:
- arena *address* alignment for 1 to 262,144, with 0, 3, 96, 2^40 and 2^63 rejected
- exact failure postconditions for open and alloc, tested by pre-filling each struct
  with junk

Coverage from round 1:
- the header parser compared against an independent 128-bit oracle over:
  - every field at 0, −1, INT32_MIN, INT32_MAX, 1 and 2
  - every size 0–27
  - one byte short of and exactly at every tensor end
  - 200,000 seeded boundary-biased random headers
- a header ending at a `PROT_NONE` guard page, for every claimed size 0–28
- tensor offsets for 6 configs vs run.c `memory_map_weights`
- stories15M and 2 synthetic models loaded by both the asm loader and run.c
  `build_transformer`: identical config, offsets and all mapped bytes; mapping `r--p`
- 22 malformed files, plus missing file, directory, /dev/null, FIFO, empty path, no
  permission
- no fd or mapping leaks across failed and repeated loads in one long-lived process
- run-state alignment, bounds, zero-fill, non-overlap and size formulas
- state-size overflow and NOMEM paths

Fault injection (the production objects linked against fake syscalls):
- EINTR retry on openat, fstat and write
- partial writes resumed at the correct offset
- zero-byte write → `-EIO` with no retry
- fstat, mmap and arena failures: each path closes the fd exactly once and unmaps the
  failed mapping
- every syscall-wrapper call made with a 16-byte-aligned sp; the detector itself is
  proven by a misaligning trampoline

CLI:
- exact stderr, exit status, empty stdout and no signals or timeouts
- valid models, `-c` bounds and parsing, every usage error, file-system errors
- every manifest file, and the real stories15M truncated/trailing variants with exact
  byte counts

Mutation test (`tools/mutation_test.py`, not part of `make test`): each mutant injects
one deliberate bug into the production assembly. See "Test-suite strength" below for
the result.

### Memory (`make rss`, QEMU upper bound)

| Run | Peak RSS |
| --- | --- |
| QEMU baseline (smoke binary) | 8,184 KiB |
| `arm-llm` load + validate + allocate (weights untouched) | 8,452 KiB |
| Every weight page and every state page touched | **72,172 KiB (70.5 MiB)** |

The touched working set is about 62 MiB above the baseline, which matches 58.0 MiB of
weights plus 3.5 MiB of state. The figure includes QEMU's own overhead, so it is an upper
bound on the guest, not a Pi measurement. Native measurement is pending.

### Issues found and fixed during Milestone 1

1. **A FIFO model path would hang the loader.** Plain `O_RDONLY` blocks until a writer
   appears, before `fstat` can reject the file. Found independently by Claude and by
   Codex (M1-01). Fixed with `O_NONBLOCK | O_NOCTTY`; covered by unit and CLI tests.
2. **Harness C layout drift.** The C `LlmState` had an extra field. `_Static_assert`
   caught it at compile time.
3. **One wrong test expectation**, not a loader bug: the arena keeps alignment padding
   after the last buffer, so `used < size`. The test now asserts the exact relationship.
4. **Coverage gap:** EINTR, partial-write and syscall-failure cleanup paths were
   untested. Closed by the fault-injection suite.
5. **`.rodata` was executable.** By default `ld` put it in the `R E` segment. Now linked
   with `-z separate-code`, and the ISA scan rejects any non-`.text` section in an
   executable segment.
6. **A bug in the ISA scanner itself**, caught by its own self-test. An unset awk
   counter used as a subscript is `""`, not `0`, so segment 0 was never checked.
7. **CRLF in the reference submodule.** A Windows checkout with `core.autocrlf=true`
   rewrote 21 llama2.c files to CRLF; only line endings differed. The oracle now
   compiles `run.c` extracted from the pinned commit's blob.
8. **QEMU quirk.** `qemu-aarch64 -cpu help` exits 1 after listing CPUs, so the gate
   checks the listing, not the exit status.
9. **Round 2: ISA scan bypass.** An SDOT in a non-`X` section named `.text_payload`,
   inside the executable segment, passed the scan. The scan now judges what the loader
   maps: raw segment bytes, `X`-section coverage, and no non-`X` overlap.
10. **Round 2: arena aligned the offset, not the address.** Alignments above the base's
    page alignment were silently not honoured. The address is now aligned, and bad
    alignments are rejected.
11. **Round 2: failure postconditions.** A failed open or alloc left stale fields,
    including tensor pointers into the unmapped file. Both now zero their output on
    failure; the model keeps only the two diagnostic sizes.

### Test-suite strength

`tools/mutation_test.py` at this candidate: **24/24 mutants killed, none survived**
(20 from round 1, plus 4 covering the round-2 fixes).
Details are in `reviews/milestone-01-responses.md`.

## Milestone 0 results (2026-11-29)

### Environment

- Host: Windows 11 Pro, x86_64. No AArch64 toolchain on the Windows side.
- Build/test environment: WSL2 Ubuntu 24.04.3 LTS (kernel 6.6.87.2-microsoft-standard-WSL2),
  16 cores, 15 GiB RAM.
- Toolchain (installed by the user via apt):
  - `aarch64-linux-gnu-as`: GNU Binutils for Ubuntu 2.42
  - `aarch64-linux-gnu-gcc`: 13.3.0-6ubuntu2~24.04.1 (dev/testing only, never production)
  - `qemu-aarch64`: 8.2.2 (Debian 1:8.2.2+ds-0ubuntu1.18)
  - native `gcc`: 13.3.0-6ubuntu2~24.04.1 (C reference build)
- Docker Desktop is installed but was not used (engine not running; not needed).

### Reference implementation

- `reference/llama2.c` submodule pinned at `350e04fe35433e6d2941dce5a1f53308f87058eb`
  (2024-05-29, "Merge pull request #514").
- `stories15M.bin`: Hugging Face `karpathy/tinyllamas` revision
  `58e1696980dcbdf80b2dfe876819104a174f5e78`, 60,816,028 bytes, SHA-256
  `cd590644d963867a2b6e5a1107f51fad663c41d79c149fbecbbb1f95fa81f49a`. **Matches the
  published checksum.** (`tools/fetch_stories15m.sh` re-verifies it on every download.)
- `tokenizer.bin`: taken from the pinned submodule, 433,869 bytes, SHA-256
  `50a52ef822ee9e83de5ce9d0be0a025a773d019437f58b5ff9dcafb063ece361`.
- Reference build: `cc -O3 -o build/run_ref reference/llama2.c/run.c -lm` (native x86_64,
  no fast-math).
- Greedy fixture (`tools/reference_fixture.sh` → `tests/fixtures/reference/`):
  `-t 0.0 -s 42 -n 64 -i "Once upon a time"`. Stdout and stderr are recorded separately.
  - stdout SHA-256 `32680de023a55d9eda57ec35c0a134eac7907285edf9b83827a946e2afaadfb5`;
    **byte-identical across two independent runs**.
  - The text is coherent: "Once upon a time, there was a little girl named Lily. She loved to
    play outside in the sunshine. …"
  - stderr holds only the timing line (`achieved tok/s: ~44–45` on this x86_64 host under
    WSL). It is informational and expected to differ between runs. It is not a
    Raspberry Pi number.

### AArch64 smoke test (`make smoke`)

- Source `src/asm/smoke/smoke.s` is handwritten. It uses only `write` (syscall 64) and `exit`
  (syscall 93) via `svc #0`, with no libc.
- Built with direct binutils: `aarch64-linux-gnu-as -mcpu=cortex-a53` and
  `aarch64-linux-gnu-ld -static`.
- `qemu-aarch64 -cpu help` lists `cortex-a53`, so the test runs with
  `qemu-aarch64 -cpu cortex-a53`.
- Actual result: `SMOKE TEST PASSED`, exit code 0, stdout
  `Milestone 0 smoke test: AArch64 syscalls OK`.
- ELF checks:
  - `readelf -h` reports `Machine: AArch64`, `Type: EXEC`.
  - `readelf -d` reports "There is no dynamic section in this file."
  - `readelf -l` shows 2 `LOAD` segments (R E `.text`, RW `.data`) and no `INTERP`.
  - `file` reports "ELF 64-bit LSB executable, ARM aarch64, statically linked".
- `aarch64-linux-gnu-objdump -d` shows 8 instructions: `mov`, `adr`, `svc`. All are
  base A64, with nothing outside the Cortex-A53 set.
- **The gate was checked against deliberately broken binaries.** Each one failed for the
  expected reason:
  - wrong message: "stdout mismatch"
  - `exit(3)`: "exit code: expected 0, got 3"
  - dynamically linked C binary with identical stdout and exit 0: "readelf -d reports
    NEEDED". Its `INTERP` header was also confirmed to match the `INTERP` check pattern.

### Issues found and fixed during Milestone 0

1. **The CPU-model check silently fell back to the default CPU.** Under `set -o pipefail`,
   `qemu-aarch64 -cpu help | grep -q` failed: `grep -q` exited on the first match, and qemu
   then died of SIGPIPE. Fix: capture the list into a variable, then match the whole line.
2. **CRLF risk on fresh Windows checkouts.** The system git config has
   `core.autocrlf=true`, which would break the bash scripts under WSL. Fix: a repo-level
   `.gitattributes` with `eol=lf`. Global config is unchanged.

### Remaining issues / limitations

- **QEMU vs. hardware:** everything above is functional validation under QEMU user-mode
  emulation. It says nothing about Cortex-A53 timing, cache behaviour, memory bandwidth or
  thermals. Native Raspberry Pi 3B validation is still **pending**.
- Instruction-set enforcement was checked with `SDOT`, which the Cortex-A53 lacks. Two
  layers catch it:
  - `aarch64-linux-gnu-as -mcpu=cortex-a53` refuses it ("selected processor does not
    support `sdot ...`").
  - When it is assembled with `+dotprod` anyway, `qemu-aarch64 -cpu cortex-a53` raises
    SIGILL (exit 132). `-cpu max` runs it silently.

  Neither layer is complete. `.arch_extension` or `.inst` directives can get past the
  assembler, and QEMU only catches code paths that actually execute. A disassembly
  denylist scan (SDOT/UDOT/SVE/SME/I8MM) should still be added to the gate in Milestone 1.
- Only the default C reference build exists. Separate accuracy-focused and
  performance-focused builds are planned for Milestone 6 (see PLAN.md).
- `make` currently has only `smoke` and `clean`. The `build`, `debug`, `test` and
  `benchmark` targets arrive with the milestones that need them.

> The original Milestone 0 recommendation listed "negative vocab" as a malformed-file
> case. That was wrong (Codex, reviews/milestone-00.md). In llama2.c a negative
> `vocab_size` marks a valid **unshared classifier**. Milestone 1 treats it as valid, and
> rejects only 0 and INT32_MIN.

## Next steps

1. **Milestone 7** (PLAN.md): INT8 design, documentation only until the FP32
   engine fully passes. Milestone 6 is approved and published, and adds two measured
   inputs:
   - generation is limited by memory bandwidth (about 2.0 GB/s from DRAM, IPC 0.41),
     which is what INT8 weights would cut by 4×
   - our forward pass grows 3.6 ms more than `c-fast`'s from position 31 to 254 (scalar
     against GCC-vectorised attention), so from about position 190 `c-fast` is faster
2. **Done (2026-11-30): first native Raspberry Pi 3 Model A+ check.** The static binary
   reproduced the fixture's greedy hash on the board, recorded separately from the
   QEMU results.
