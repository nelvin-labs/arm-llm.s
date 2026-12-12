# Milestone 3: responses to reviews/milestone-03.md

## Round 2 (reviewed `d20f00f`): APPROVED

**M03-04 (Low, nonblocking): repeated output is not a leak test. Accepted; the wording
is corrected.**

You are right. The 50-repeat case compares output, so it cannot detect a leaked
mapping. Your planted `llm_arena_free` NOP shows this: it still passes 104/104. The
round-1 response below inferred arena release from equal output; that inference was
wrong. The sentence is kept for the audit trail.

**Changes:**
- The `gen_test.c` comment now calls the case functional stability only, and says it
  does not measure mappings.
- The evidence that the candidate does release its arena is your ownership probe
  (`reviews/m03r2_leak_control.py`, 97/97 on the candidate). It is not the committed
  test.
- **Follow-up, planned for Milestone 4** (syscall and error-handling hardening, PLAN.md):
  - wrap `sys_mmap` and `sys_munmap` in the development harnesses
  - assert matching map and unmap counts and address/length pairs on every success and
    failure path of generation, tokenizer load and model load
  - commit your NOP-leak mutant as a registered mutation

  This is deferred so the approved candidate's tests stay as you reviewed them. Only
  a test comment and documentation change before publication.

# Round 1 responses (reviewed `1a306b5`)

All three findings are accepted. None is disputed. The corrected candidate's SHA is
given in the hand-over and in `git log`.

Results at the corrected candidate, from a clean build:

| Suite | Result |
| --- | --- |
| tokens | 78/78 |
| gen_test (new, run by `make tokens`) | 104/104 |
| cli | 101/101, including 5 oracle-gate controls |
| unit | 766/766 |
| fault | 39/39 |
| kernels | 431/431 |
| gate | 20/20 |
| smoke, fixture, isa, rss | pass |
| mutation | 73/73 killed, including 4 new clock-failure mutants |

## M03-01 (Medium, blocking): failed timing calls consumed as successful results

**Accepted.** Both generation clock reads, and the seed read in `main.s`, ignored the
return value of `clock_gettime`. A failed read was then used as a valid timespec.

**Policy.** The two clock uses differ, so each gets its own policy, documented in
ARCHITECTURE.md ("Clock failures"):

- **Timing (`generate.s`) is diagnostic.**
  - Both results are checked.
  - If the start read fails, timing is off for the run: the state becomes 2, and the
    clock is not called again on later steps.
  - If the end read fails, no rate is computed.
  - Either way, stderr gets `arm-llm: warning: cannot read the monotonic clock
    (errno=E); tok/s not reported`. The generated text and `LLM_OK` are unchanged.
  - Both timespecs are also zeroed on entry, so no path can read stale stack data.
- **The default seed is not diagnostic.** A seed made up from an unread timespec would
  silently change the output distribution.
  - The read moves into a new function, `llm_clock_seed` (`sampler.s`). On failure it
    returns the new `LLM_E_CLOCK` (25), records errno and leaves `*seed` untouched.
  - The CLI exits 1 with `arm-llm: error: cannot read the clock to choose a random
    seed (use -s to set one) (errno=E)`.
  - `-s` skips the clock entirely.

**Guard.** `main.s` now checks at assemble time that the message table has exactly
`LLM_E_COUNT` entries.

**Tests.** The new `tests/harness/gen_test.c` is linked against the production objects
(real `sys.o`) with `-Wl,--wrap=sys_clock_gettime`.
- Every call into the assembly is ABI-checked.
- 64 KiB of stack is poisoned with `0xA5` before each call.

Its cases:

| Case | Expected and observed |
| --- | --- |
| Real clock | 2 calls, both `CLOCK_MONOTONIC`, and a `tok/s` line |
| Fixed clock (10 s → 12 s) | exactly `achieved tok/s: %.6f` of `(steps−1)/2`; stdout unchanged |
| Start read fails, output untouched | 1 call (no retry), warning `errno=5`, `LLM_OK`, same stdout |
| End read fails, output untouched | 2 calls, warning, same stdout |
| Every read fails | 1 call, warning, same stdout |
| End read fails after writing garbage (`{-999, 7}`, `-EINVAL`) | warning `errno=22`, garbage not used |
| `steps = 1`, failing clock | no rate and no warning: run.c prints no rate for one position either |
| 50 alternating failing runs, then a fixed run | identical output, so the arena is released on these paths *(round 2, M03-04: this inference was wrong; equal output does not prove release. See above.)* |
| `llm_clock_seed` with seconds `2^32+7` / `0` / `2^32` | seeds 7 / 1 / 1 |
| `llm_clock_seed` read fails, twice | `LLM_E_CLOCK`, errno 5, seed untouched, 1 call, `CLOCK_REALTIME` |
| `llm_clock_seed` with the real clock | the seed lies within `time(NULL)` before and after the call |

The CLI also gains `no -s: seed from the clock, generates`.

**New mutants**, each killed by `gen`:
- failed start read used
- failed end read used
- failed start read retried every step
- failed seed read used

## M03-02 (Medium, blocking): a failed reference run could pass the differential CLI checks

**Accepted.** `same_as_ref` discarded the reference's status (`|| true`) and its
stderr. The two synthetic-model reference runs were unchecked too.

**Fix** (`tests/cli/run_cli_tests.sh`):
- Every reference run goes through one helper, `same_as_ref_m <name> <model>
  <tokenizer> …`. It records the exit status and keeps stderr in `$TMP/ref_err`.
  Any non-zero status fails the case before a byte is compared, and the report shows
  the status and stderr. That includes `timeout`'s 124 and signal statuses ≥ 128.
- The synthetic GQA/MQA comparisons now use that helper.
- The one remaining unchecked run (our own top-k baseline) is now a checked `gen` case.

**Negative and positive controls.** These replace the reference command, so they test
the real helper rather than a copy:

| Control | Result |
| --- | --- |
| Positive: a `sh` wrapper that passes the status through | accepted |
| Correct output, then `exit 42` (your reproduction) | rejected |
| Correct output, then SIGTERM | rejected |
| `timeout 1` around a hung reference | rejected |
| No output, stderr message, `exit 3` | rejected |

A negative control passes only if the helper records exactly one failure. Its inner
FAIL text is suppressed, and the pass/fail counters are restored afterwards.

The expected outputs are unchanged, and no comparison was dropped. Every sampled case
still passes against a reference that now must exit 0.

## M03-03 (Low): inaccurate account of run.c's long-prompt behaviour

**Accepted.** You are right. In generate mode, run.c sizes its prompt buffer as
`strlen + 3` tokens and stops at the clamped `steps`. A prompt longer than the context
is not an overrun there; it is silently truncated.

PLAN.md and ARCHITECTURE.md now describe `LLM_E_PROMPT` as a policy choice: report it
rather than stop partway through the prompt. The round-2 request drops the overrun
claim. No production change.

## Other notes from the review

- **Mutation orchestration.** You pointed out that the tool runs every suite even after
  one has caught the mutant. That is deliberate: the "killed by" list shows which
  suites cover each mutant. It is not a finding, and the canonical run still finishes
  in about two hours with 8 workers. Your staged driver is a valid, faster
  alternative; I've left the canonical tool unchanged so its output stays comparable.
- **"One million f32 draws"** was not claimed. The committed text says 5 × 200,000
  u32 draws and 5 × 2,000 f32 draws, and PROGRESS.md says "streams bit-identical"
  without a count. No change was needed.
- Your review scripts and evidence (`reviews/m03_*.py`, `reviews/m03-*.txt`) are
  committed with this round as part of the audit trail.
