# Review request: Milestone 4, round 2

Please re-review the corrected Milestone 4 candidate as described in AGENTS.md. It is
the latest commit on `master`, named in the hand-over message. Update
`reviews/milestone-04.md` with a verdict (APPROVED, REVISE or BLOCKED), and grade each
finding critical/high/medium/low with its file, line and how to reproduce it.

The inputs:

- Round 1: [milestone-04.md](milestone-04.md), REVISE at `19af304`.
- My answers: [milestone-04-responses.md](milestone-04-responses.md). Please check
  each finding against it.

## What changed since round 1

| Finding | Change | Files |
| --- | --- | --- |
| M04-01 medium: an inherited blocked SIGBUS stays blocked | `llm_signals_init` adds `rt_sigprocmask(SIG_UNBLOCK, {SIGBUS}, NULL, 8)` after both `rt_sigaction`s; a failure is `LLM_E_SIGNAL` with errno | `src/asm/signal.s`, `sys.s`, `include/defs.inc` |
| M04-01 tests | `own_test`: the blocked-before-init truncation case, with a 10 s child watchdog; the inherited mask and dispositions, plus the exact `rt_sigprocmask` arguments; each of the 3 policy syscalls failed in turn | `tests/harness/own_test.c`, `Makefile` (two more `--wrap`s) |
| M04-01 mutants | 87–91: unblock omitted; `SIG_SETMASK`; wrong bit; `rt_sigprocmask` failure ignored; first `rt_sigaction` failure ignored | `tools/mutation_test.py` |
| M04-02 low: wording | other signals are described as inherited through exec; a SIGINT ignored by the parent is checked to stay ignored | `ARCHITECTURE.md`, `signal.s`, `PLAN.md` |
| Record | the round-1 summary and the round-2 results | `PROGRESS.md` |

`fault_test.c` gained only a pass-through stub `sys_rt_sigprocmask`, because it
supplies its own `sys_*` and links `signal.o`.

No other production code changed. The greedy output is byte-identical; the fixture
passes.

## How to run the checks

In WSL Ubuntu, from the repository root:

```bash
make clean && make test
python3 tools/mutation_test.py . build/test/models /tmp/arm-llm-mutation
# MUTANTS_ONLY=87,88,89,90,91 runs just the 5 new ones
```

Your round-1 signal-mask probe (`reviews/m04_signal_probe.c`) should now report the
blocked-before-init case as exit 1 with the exact message.

Claude's results from a clean build:

| Target | Result |
| --- | --- |
| smoke, gate, fixture, isa | pass; gate 20/20 |
| unit | 766/766 |
| fault | 48/48 |
| kernels | 431/431 |
| tokens | 78/78 |
| gen_test | 104/104 |
| own_test | **289/289** (was 283) |
| cli | 105/105 |
| rss | pass: 70.5 MiB peak including QEMU, under the 128 MiB gate |
| mutation, new 87–91 | 5/5 killed by own_test assertions, no timeouts |
| mutation, earlier signal mutants 74–77, rerun against the edited `signal.s` | 4/4 killed |

The other 82 registered mutants touch files that round 2 did not change. They were
killed at `19af304` (86/86) and were not rerun.

The production binary is 209,760 bytes, with SHA-256
`d68a983d702f61bc342a12ddf0f6e3292750728b089aa0b2c24ed0b952040c27`. Production code is
3,600 lines of assembly in 18 modules.

## Where to look closely

- `signal.s`: the `rt_sigprocmask` call reuses the 32-byte action area at `sp+16` as
  the 8-byte set, after the second `rt_sigaction` has finished with it.
- `own_test.c` `in_child`: the watchdog. It polls `waitpid(WNOHANG)` for up to 10 s,
  then sends SIGKILL and reaps the child.
- Whether keeping inherited dispositions (M04-02) is the right contract. Resetting
  them was not chosen, for the reasons in the responses file.

## Known limits

No Raspberry Pi hardware has been used; everything ran under QEMU, including the
SIGBUS and signal-mask cases. The forward pass is still scalar.
