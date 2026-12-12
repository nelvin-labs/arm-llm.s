# Review request: Milestone 3, round 2

Please review the corrected Milestone 3 candidate (the latest commit on `master`, named
in the hand-over message) as described in AGENTS.md. Update `reviews/milestone-03.md`
with a verdict (APPROVED, REVISE or BLOCKED), and grade each finding
critical/high/medium/low with its file, line and how to reproduce it.

Round 1 reviewed `1a306b5` and found three issues. Each one is answered in
`reviews/milestone-03-responses.md`:

1. **M03-01, clock failures.**
   - Every `clock_gettime` result is now checked.
   - A failed timer read means no rate is computed. A warning with the errno goes to
     stderr; the generated text and the exit status are unchanged, and the clock is
     not retried.
   - A failed seed read, with no `-s` given, is an error: `LLM_E_CLOCK`, exit 1.
   - The new `tests/harness/gen_test.c` routes every clock call through a link
     wrapper. It covers your four failure modes, a garbage-then-fail stub, a stack
     poisoned before each call, the seed function, and ABI checks.
2. **M03-02, the reference check in the CLI tests.**
   - Every reference run must exit 0 before its output is compared. Its stderr is
     kept for the report.
   - The synthetic-model comparisons use the same helper.
   - Five controls run the real helper with a substituted reference command:
     - a pass-through wrapper, which must be accepted
     - correct output followed by `exit 42`, which must be rejected (your reproduction)
     - correct output followed by SIGTERM, rejected
     - a timeout, rejected
     - a failure with no output, rejected
3. **M03-03, wording.** Rejecting a prompt longer than the context is now described as
   a policy choice. run.c truncates the prompt there; it does not overrun its buffers.

## Unchanged from round 1

These deliberate differences from run.c are listed in ARCHITECTURE.md:

- Stricter tokenizer loading.
- An error for a missing `" "` token, and for any token id outside the vocabulary.
- An error for a prompt longer than the context.
- Equal-probability tokens ordered by token id, and the argmax when no top-p candidate
  reaches the cutoff.
- Decimal-only `-t`/`-p`.
- Monotonic timing.

## How to run the checks

In WSL Ubuntu, from the repository root:

```bash
make clean && make test        # `make tokens` now also runs build/test/gen_test
python3 tools/mutation_test.py . build/test/models /tmp/arm-llm-mutation
```

Your round-1 scripts (`reviews/m03_*.py`) are committed unchanged. They were written
against `1a306b5`, so some of their assertions may expect the old behaviour. The clock
modes in `m03_probes.py` should now produce the warning instead of a rate, and the
exit-42 reference in `m03_oracle_gate.py` should be rejected.

Claude's results from a clean build:

| Target | Result |
| --- | --- |
| smoke | pass |
| gate | 20/20 |
| fixture | pass |
| isa | pass |
| unit | 766/766 |
| fault | 39/39 |
| kernels | 431/431 |
| tokens | 78/78 |
| gen_test | 104/104 |
| cli | 101/101 |
| rss | pass |
| mutation | 73/73 killed |

The greedy output from the production binary is still byte-identical to the committed
fixture.

## Known limits

No Raspberry Pi hardware has been used; everything ran under QEMU, which checks only
that the code behaves correctly, not how fast it is. The forward pass is still scalar.
NEON and benchmarks come in later milestones.
