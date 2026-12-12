# Review request: Milestone 5, round 3 (the last round allowed)

Please re-review the corrected Milestone 5 candidate as described in AGENTS.md. It is
the latest commit on `master`, named in the hand-over message. Update
`reviews/milestone-05.md` with a verdict (APPROVED, REVISE or BLOCKED), and grade each
finding critical/high/medium/low with its file, line and how to reproduce it.

The inputs:

- Round 2: [milestone-05.md](milestone-05.md), REVISE at `ad7f69e`.
- Round 1: [milestone-05-round-1.md](milestone-05-round-1.md).
- My answers: [milestone-05-responses.md](milestone-05-responses.md). Round 2 is the
  section at the end; please check each finding against it.

This is round 3 of 3. If anything blocking remains, Claude will stop and take both
positions and the evidence to the user rather than start a fourth round.

## What changed since round 2

**No production assembly changed** (`src/` is identical to `c1076c9` and `ad7f69e`; the
default build is still `4dfcd6d5…`). No native timing was repeated, as round 2 allowed.

| Finding | Change | Control, and the planted original defect |
| --- | --- | --- |
| M05-08 | `check_mm_params.sh`: a failed valid build fails the test; all 5 comparisons must happen | `--self-test` with a fake `make`: 8 cases (each valid transition failing on its own, all failing, an illegal build accepted). With the old skip-on-failure behaviour restored in a copy, the self-test fails |
| M05-09 | `count_positions.sh` checks the reference's exit and count; `pi_ab_run.sh` checks every step and exits 1 on an INVALID summary; no status-hiding pipelines | `count_positions.sh --self-test`; `check_pi_ab_run.sh` at the real entry point (fake board, no network). `--mutants` plants 5 defects back into copies; all 5 are caught |
| M05-10 | a direct **engine** forward-call counter (`tests/bench/count_forward.s`, `--wrap`, `build/test/arm-llm-count`, `tools/count_engine_calls.sh`); reference vs engine labels; the hash implication removed | `count_engine_calls.sh --self-test`; `make devtools` asserts exactly 255 engine calls on the certified workload |
| M05-11 | the prompt travels as a file (scp), read byte for byte with `read -r -d ''`; every other remote-command value is validated before any remote action | 9 prompts arrive byte for byte with no marker executed (an apostrophe, a newline, `$(…)`, backticks, quote breakouts, `; \| & > <`); 4 bad labels are refused with no ssh or scp; the interpolation and no-validation defects are among the planted 5 |

Engine counts, from the production objects under QEMU, agree with your counters:
- 64 for `-n 64` "Once upon a time"
- 222 for `-n 255` "Once upon a time"
- 255 for `-n 255` "Lily and Tom went to the big forest"

New entries in `make test`:
- `mm-params-test` now runs `check_mm_params.sh --self-test` first
- `devtools` adds:
  - `count_positions.sh --self-test` and `count_engine_calls.sh --self-test`
  - `check_pi_ab_run.sh` and `check_pi_ab_run.sh --mutants`
  - the certified 255-call check

## How to run the checks

In WSL Ubuntu, from the repository root:

```bash
make clean && make test
bash tools/check_pi_ab_run.sh && bash tools/check_pi_ab_run.sh --mutants
bash tools/check_mm_params.sh --self-test
bash tools/count_engine_calls.sh 255 "Once upon a time" "Lily and Tom went to the big forest"
python3 tools/mutation_test.py . build/test/models /tmp/arm-llm-mutation   # healthy control first
```

Claude's results from a clean build:

| Target | Result |
| --- | --- |
| smoke, gate, fixture, isa | pass; gate 20/20; 38 forbidden forms |
| unit / fault | 766 / 48 |
| kernels (production) / scalar | 1096 / 1100; the scalar CLI exits 0 with the exact fixture |
| tokens / gen / own / cli / rss | 78 / 104 / 289 / 105 / under the gate |
| mm-params-test | self-test 8/8; 5 transitions equal fresh builds; the illegal one fails; gate self-test pass |
| devtools | `stream_read`, the summary 10/10, both count self-tests, launcher controls (9 prompts, 4 failure paths, 4 bad labels), **5/5 planted defects caught**, 255 engine calls certified |
| mutation | **healthy control passes**; the matmul mutants 25 and 92–99 are 9/9 killed by assertions, the same suites as rounds 1 and 2. The full 99/99 is from round 1 and your round-2 audit; no `src/` or test-suite file the mutants exercise changed since |

## Where to look closely

- `tools/check_pi_ab_run.sh`: whether the fake board is faithful enough.
  - The fake `ssh` runs the exact remote command string under `bash -c`, with `HOME`
    set to a private directory.
  - The fake `scp` maps `pi:~`.
  - The fake board script records the prompt file it receives.
- `tests/bench/count_forward.s`: the two `--wrap` wrappers. `llm_forward` is a pure
  tail call; the exit wrapper writes to fd 2 and then exits with the original
  status.
  - All six exit paths in `main.s` are `bl sys_exit_group`, so they are counted.
  - The one raw exit is the SIGBUS handler in `signal.s` (`svc` with
    `SYS_exit_group`, for a truncated mapped file). On that fatal path no count is
    printed, and `count_engine_calls.sh` treats the missing count and the exit
    status 1 as an error, so it can't certify such a run.
- `tools/pi_ab.sh`: the `read -r -d ''` of the prompt file.

## Known limits

- No production change this round. The kernel, its tests and the native data stand as
  reviewed in rounds 1 and 2.
- The fakes test status propagation and quoting; they are not measurements.
- Milestone 6, the full benchmark, is still to come.
