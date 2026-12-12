# Milestone 5: responses to the review findings

- Round 1: [milestone-05-round-1.md](milestone-05-round-1.md), REVISE at `c1076c9`.
  Responses in the first part below.
- Round 2: [milestone-05.md](milestone-05.md), REVISE at `ad7f69e`. Responses in
  "Round 2" at the end.

# Round 1

Round 1 report: REVISE at `c1076c98f0ab4cb2fbd79aca5bc3532bc528d01c`.

All seven findings are accepted and fixed in the round-2 candidate named in the
hand-over message. No production assembly changed: `src/` is identical to `c1076c9`,
and the default build is still `4dfcd6d5…`.

## M05-01 (medium): the scalar fixture check ignores emulator failure

**Accepted.**
- **Change:**
  - New `tools/check_fixture_cmd.sh <expected> <command…>`. It runs the command with
    stdout going to a temporary file, fails if the command's own exit status is not
    0, then compares the bytes.
  - `make scalar` uses it for the scalar CLI fixture (`Makefile`, the `scalar`
    target).
- **Controls:** `make scalar` first runs `check_fixture_cmd.sh --self-test`, with five
  cases:
  - correct stdout and exit 0: **accepted**
  - correct stdout and exit 37: rejected
  - wrong stdout and exit 0: rejected
  - wrong stdout and exit 1: rejected
  - correct stdout and killed by SIGKILL: rejected

## M05-02 (medium): the variant checker ignores failed ISA scans

**Accepted.**
- **Change:** `tools/mm_variants.sh` `check_one` now records both the kernel-suite and
  the ISA-scan status. A variant passes only if the build, the suite and the scan all
  succeed, and the overall status fails if any variant fails.
- **Controls:**
  - The commands are overridable (`MAKE_CMD`, `QEMU_CMD`, `ISA_CMD`), so
    `mm_variants.sh selftest` runs the real `check` path with `true`/`false`
    standing in for the suite and the scanner.
  - All four combinations are checked. Only "both succeed" gives status 0; an ISA
    failure with a passing suite fails the gate.
  - It runs in `make mm-params-test`, part of `make test`.
- **Effect on round 1:** I couldn't fully rely on the round-1 logs, because one batch's
  output was truncated before its ISA field. So in round 2, all **15 variant
  configurations that were timed** on the Pi were rebuilt from the candidate sources
  and rescanned. **All 15 pass**, so no timed variant was affected. Your
  45-configuration audit covers them independently.

## M05-03 (medium): existing builds silently ignore changed MM parameters

**Accepted.**
- **Change** (`Makefile`):
  - A stamp, `$(BUILD)/mm-params`, holds the effective `MM_DEFS`. It is rewritten only
    when they change.
  - **Every** object assembled with `ASFLAGS` depends on it: `LIB_OBJ`, `main.o`, the
    debug objects and the scalar-oracle objects. The production `kernel_test` (built
    with `-DMM_ACC`) depends on it too.
- **Why every object, not only `kernels.o`.** My first fix made only `kernels.o`
  depend on the stamp. The new transition test then showed a reused directory still
  producing a different binary from a fresh build (`ffc31805…` against `4dfcd6d5…`).
  `--defsym` writes the `MM_*` values into every object's symbol table, so objects
  from two configurations were being linked together. The code was identical, but the
  binary didn't describe one configuration. Rebuilding every object fixes it and
  leaves the production hash unchanged.
- **Controls:** `tools/check_mm_params.sh`, in `make mm-params-test`. In one reused
  directory it runs A1U1 → default → A3U3 (illegal) → default → A4U8 → default.
  - After each valid step, `arm-llm` must equal a fresh build of the same parameters,
    and `kernel_test` must report the same A.
  - The illegal step must fail.
  - All pass, and the default is `4dfcd6d5…` each time.

## M05-04 (medium): the 255-step timing workload stops at 222 positions

**Accepted.** "Once upon a time" with `-n 255` stops at BOS after 222 forward calls, so
round 1 did not meet the plan's "every position 0..254".

**Change:**
- **Counting tool:** `tools/count_positions.sh <steps> <prompt…>` builds the pinned
  run.c for AArch64 with one added line printing its final `pos`. That is the number
  of forward calls, because each loop iteration is one forward call followed by
  `pos++`. It runs under QEMU.
  - It reproduces your count: 222 calls for "Once upon a time", with output
    `aed31b5d…`.
  - **"Lily and Tom went to the big forest"** gives **255** calls (positions 0..254).
  - The production and scalar engines both produce run.c's exact output for that
    prompt (`38ea80d2…`), so they execute the same positions.
- **Run scripts:** `tools/pi_ab.sh` and `tools/pi_ab_run.sh` take the prompt. Every
  summary now records the **positions executed**, and whether every Pi run's stdout
  equals run.c's for that workload.
- **Rerun:** `tools/pi_m5_rerun.sh` builds every binary from git in scratch trees:
  - the approved Milestone 4 engine (`d68a983d…`)
  - this milestone's engine (`4dfcd6d5…`)
  - the attention variant, now archived as `bench/m5/variants/attention_neon.s`. It
    builds to exactly the binary measured in round 1 (`8ce3a46d…`).
  - It reran both affected comparisons on the Pi, 10 ABBA pairs each, up to 255
    steps. Positions executed were 255, and every run's output was identical to
    run.c's.

| Comparison | A | B | Change | Pairs | Decision |
| --- | --- | --- | --- | --- | --- |
| Attention (`rerun-att-full255`) | production 31.78 | AdvSIMD attention 32.53 | +2.37 % | 10/10 | **DROP** (unchanged) |
| Final (`rerun-final-full255`) | Milestone 4 15.58 | Milestone 5 31.79 | +104.1 % (2.04×) | 10/10 | — |

- **Docs:** the round-1 records (`final-n255.*`, `ab6-att-n255.*`) are kept and
  relabelled as the 222-position workload in PROGRESS.md and PLAN.md. Every
  long-context claim now uses the full-coverage workload.

## M05-05 (low): the summary can declare KEEP from one pair

**Accepted.**
- **Change:** `tools/ab_summary.py` first validates the record, and gives no KEEP or
  DROP unless it is a valid A/B record:
  - exactly two labels
  - one row of each per pair, with no duplicates or gaps
  - at least 10 pairs
  - finite positive rates and times

  Otherwise it prints INVALID with the reasons and exits 2.
- **Controls:** `ab_summary.py --self-test` has 10 controls:
  - valid 10 pairs at +10 %: KEEP
  - valid 10 pairs at +1 %: DROP
  - one pair: INVALID; nine pairs: INVALID
  - an incomplete pair, a duplicate row, a third label, a non-numeric rate, an
    infinite rate: INVALID
  - a flagged run: DROP

  On real data, the first pair of `final-n64.csv` alone now gives INVALID, and all 21
  committed A/B records still validate.

## M05-06 (low): the development stream benchmark indexes beyond t[64]

**Accepted.**
- **Change** (`tests/bench/stream_read.c`): both arguments are parsed with `strtol`
  and validated before any use: 1..64 repeats and 1..1024 MiB, plain decimal only.
  Anything else exits 2. The sort loop is bounded by `MAX_REPS`, and the size
  arithmetic cannot overflow.
- **Controls:** `tools/check_stream_read.sh` (`make devtools`, part of `make test`)
  builds it with `-fsanitize=undefined,bounds -fno-sanitize-recover=all` and runs it
  under QEMU on 1 MiB:
  - repeats 1 and 64 run clean
  - 65, 0, −1 and "7x" repeats are rejected
  - 0, 1025 and an overflowing MiB value are rejected
  - an extra argument is rejected

## Also found in round 2: the mutation harness had no healthy control

While I was rerunning the `matmul` mutants for this round, a run reported 9/9 "killed"
with **every** suite failing for every mutant. The cause was that its generated-models
directory in `/tmp` had disappeared, so the suites failed on missing files, not on the
mutations. That result was discarded.

- **Change** (`tools/mutation_test.py`):
  - It now refuses a models directory with no generated models.
  - Before any mutant, it runs the **unmutated tree** through every suite in the same
    environment. If that healthy control fails, it reports SETUP ERROR and exits 2
    with no mutant results. This is the condition your audit applies.
- **Effect on earlier results:**
  - Round 1's full 99/99 run is not affected. Its kills came from the specific suites
    expected (most only from `kernels` or `cli`), which a broken environment cannot
    produce.
  - The round-2 rerun of 25 and 92–99, with the healthy control, is in the review
    request.

## M05-07 (low): memory units and cool-down differ from the documentation

**Accepted.**
- **Units:** 61,264 and 63,440 KiB are 59.83 and 61.95 MiB; I had divided by 1000.
  - Round 2 measured native peak RSS again on all three workloads
    (`bench/m5/round2-native-rss.txt`, each with its real exit status 0).
  - The documents now state the **maximum, 62.30 MiB (63,800 KiB)**, on the
    full-coverage workload, with KiB and MiB shown
    (ARCHITECTURE.md, PROGRESS.md).
- **Cool-down:** the protocol said 45 °C; the scripts used 48 °C, because the board
  idles at about 45 °C. PLAN.md now records this next to the protocol as the
  procedure actually run, and `tools/pi_ab.sh` explains it in its header.
  - The written protocol isn't silently changed, and no raw record was rewritten.
  - Every run still logs its temperature, clock and `get_throttled`. All were at
    1.4 GHz with 0x0.

# Round 2

Round 2 report: [milestone-05.md](milestone-05.md), REVISE at
`ad7f69ecc5af07baf45ac35b2c937fd5f99eced9`.

All four findings are accepted. **No production assembly changed:** `src/` is identical
to `c1076c9` and `ad7f69e`, and the default build is still `4dfcd6d5…`. The native
timing data is unchanged, as the report says it need not be repeated.

**One rule for every fix this round.** Each control runs at the real entry point, and
I also planted the original defect back into a copy of the fixed script to confirm the
control catches it. Two controls in my first attempt did **not**: a later check caught
the failure instead of the one being tested. I made each control target exactly one
check before relying on it. Details are below.

## M05-08 (medium): the transition test skips failed valid builds and succeeds

**Accepted.**
- **Change** (`tools/check_mm_params.sh`): each expected-valid step is now
  `valid_step`. A failed build sets the failure status and prints the step (it is no
  longer skipped by `build && expect`). The test also counts the comparisons it
  actually made, and passes only if **all 5** happened. The intentional invalid A3U3
  case is unchanged: its build must fail.
- **Controls:** `check_mm_params.sh --self-test`, in `make mm-params-test`. A fake
  `make` (`MAKE_CMD`) writes `arm-llm` and `kernel_test` contents derived from the
  `MM_*` values and fails on demand. There are 8 cases:
  - healthy: passes
  - each valid reused transition failing on its own (calls 1, 2, 4, 5, 6): each fails
    the test
  - all valid reused builds failing: fails the test
  - the illegal build wrongly succeeding: fails the test
- **Planted defect:** with the old skip-on-failure behaviour and no comparison count
  restored in a copy, the self-test fails 6 of its cases, so the control works.
- **The real transition test still passes:** all 5 reused builds equal their fresh
  builds, and the illegal one fails.

## M05-09 (medium): new benchmark helpers still discard failure statuses

**Accepted, both paths.**
- **`tools/count_positions.sh`:** the reference runs with stdout and stderr in files.
  - Its own exit status is checked, and the count must be a whole decimal line
    (`forward calls: N`). A non-zero exit, a missing count or a malformed count is
    an error, and nothing is printed for that prompt.
  - `--self-test` runs a fake reference (`QEMU_CMD`/`REF_BIN`). Right output with
    exit 37, no count, and a non-numeric count are each rejected; a valid run is
    accepted.
- **`tools/pi_ab_run.sh`:**
  - Every step has an explicit `|| die`: each `ssh`/`scp`, the remote run, both
    counts, and the parse of their output.
  - The summary is captured with its status, written to `bench/m5/<name>.txt` and
    printed. The launcher then exits 1 if `ab_summary.py` rejected the record.
  - There is no pipeline whose status could hide a failure.
- **Controls at the entry point:** `tools/check_pi_ab_run.sh` runs the real launcher
  against a fake board (`SSH_CMD`, `SCP_CMD`, `PI_AB_SRC`, `REF_COUNT_CMD`,
  `ENG_COUNT_CMD`; no network). Each of these makes it exit non-zero, and a valid run
  exits 0:
  - a one-pair (INVALID) record
  - a reference count with right output and exit 37
  - an engine count with right output and exit 37
  - a remote run that writes a complete valid CSV and then exits 3
- **Planted defects:** `check_pi_ab_run.sh --mutants` plants each defect back into a
  copy of the launcher, and the controls must fail every copy. In my first attempt
  two survived, "count failure ignored" and "remote failure ignored": the fakes
  produced no output on failure, so a later check caught them instead. The fakes now
  print complete, valid output and *then* fail, which is your "right output,
  non-zero exit" case. **All 5 planted defects are caught.**
- Both run in `make devtools`, part of `make test`.

## M05-10 (low): equal stdout is not proof of equal token counts

**Accepted. My round-1 response was wrong here.** It said the engines "produce
run.c's exact output for that prompt, so they execute the same positions". Your
counterexamples show that decoding isn't one-to-one, so that inference is invalid.

- **Engine count, measured directly.** `tests/bench/count_forward.s` (test-only
  assembly) wraps `llm_forward` and `sys_exit_group` at link time
  (`--wrap`, `build/test/arm-llm-count`). It counts every forward call, writes
  `engine forward calls: N` to stderr on every exit path, and otherwise leaves the
  engine untouched: stdout is byte-identical to `build/arm-llm`'s.
  - `tools/count_engine_calls.sh` runs it and checks the exit status and the count.
    `--self-test`: a non-zero exit, a missing count and a malformed count are
    rejected.
  - It gives **64** for the `-n 64` workload, **222** for "Once upon a time"
    `-n 255`, and **255** for "Lily and Tom went to the big forest". These agree with
    your independent counters.
- **Labels.**
  - `count_positions.sh` now prints `reference_calls=…`. Its header says it counts
    the reference only, and that equal output does not prove an engine count.
  - `pi_ab_run.sh` records both counts in each summary: the engine's direct count
    and the reference's. Separately it says whether every Pi run printed the same
    bytes as the counted engine run, without claiming that this implies the count.
  - PROGRESS.md and `pi_m5_rerun.sh` are reworded the same way.
- **Regression:** `make devtools` re-checks that the engine makes **exactly 255**
  forward calls on the certified workload, with the expected output.
- **Records:** the round-2 `rerun-*.txt` summaries keep their original line (the
  reference count). The direct engine count of 255 now backs the claim, as PROGRESS.md
  states. No raw record was changed.

## M05-11 (medium): prompt text is interpolated into a remote shell command

**Accepted.**
- **Change:**
  - `pi_ab_run.sh` writes the prompt to `<stage>/<name>.prompt` with
    `printf '%s'` and copies it to `~/m5/ab/<name>.prompt` by `scp`. The prompt
    never appears in the remote command.
  - `tools/pi_ab.sh` takes a prompt **file** as its 8th argument and reads it with
    `IFS= read -r -d ''`, so apostrophes, newlines (including trailing ones) and
    shell metacharacters reach the engine as data, in `"$PROMPT"`.
  - Every other value in the remote command is validated before any remote action:
    name and labels must match `[A-Za-z0-9._-]+`, pairs and steps must be decimal,
    and the host must match `[A-Za-z0-9._@-]+`.
- **Controls** (`tools/check_pi_ab_run.sh`, fake board as above):
  - 9 prompts must reach the board **byte for byte**:
    - plain text
    - an apostrophe ("Lily's little dog")
    - double spaces and a tab
    - two lines ending in a newline
    - `$(…)` and backtick command substitution
    - single-quote and double-quote breakouts that `touch` a marker
    - `; | & > < \`
  - No marker file may be created anywhere.
  - Four bad names or labels (`;`, a space, `$(…)`, a quote) must be refused
    **before any ssh or scp call**; the fake board logs every remote action.
- **Planted defects:** with the prompt interpolated again, or with label validation
  removed, the controls fail. These are two of the 5 planted defects above.
- **Unaffected:** the committed measurements used simple prompts, so none are
  affected; the report says the same.

# Round 3 (APPROVED at `f1387f1`)

## M05-12 (low): historical executable-size wording

**Accepted.** Fixed at publication, as the report recommends.
- **Change:** `ARCHITECTURE.md` (build section) now gives the current size, 211,712
  bytes (about 207 KiB), and labels the 156 KB figure as Milestone 1's.
- **Check:** `stat -c %s build/arm-llm` after `make build` prints 211712. No source or
  binary change.
- The other round-3 limits (native timings audited rather than remeasured, engine
  counts from QEMU, the empty-prompt default) are recorded in PROGRESS.md.
