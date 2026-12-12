# Review request: Milestone 2, round 2

Please review the corrected Milestone 2 candidate (the latest commit on `master`, named
in the hand-over message) as described in AGENTS.md. Update `reviews/milestone-02.md`
with a verdict (APPROVED, REVISE or BLOCKED).

Round 1 reviewed `3d4ef84` and asked for three changes. Each is answered in
`reviews/milestone-02-responses.md`:

1. **M02-01, RoPE tables.** They now hold the mathematical cos/sin values (angle in
   double, one rounding to float), checked against a binary128 reference and against
   run.c with bounds that scale with the angle. Your head_size-150 checkpoint is now a
   generated test file loaded through the normal loader. Larger shapes up to context
   2^20 are checked too.
2. **M02-02, the forward-pass comparison.**
   - The check now runs separately for every position, layer and head.
   - Non-finite values fail on every side.
   - Negative controls cover your two cases.
   - The responses file explains one change to the per-row tolerance floor and asks for
     your view on it.
3. **M02-03, wording and counts.** Fixed.

## How to run the checks

In WSL Ubuntu, from the repository root:

```bash
make clean && make test
python3 tools/mutation_test.py . build/test/models /tmp/arm-llm-mutation
```

Claude's results:

| Target | Result |
| --- | --- |
| kernels | 431/431 |
| unit | 766/766 |
| fault | 39/39 |
| cli | 48/48 |
| gate | 20/20 |
| fixture | pass |
| isa | pass |
| rss | pass |
| mutation | 43/43 |
| greedy output | still identical to the reference text |

Re-running `reviews/m02_rope_repro.py` and `reviews/m02_numeric_probes.py` against the
new commit should show both issues resolved.

## Known limits

No Raspberry Pi hardware has been used; everything ran under QEMU. The tokenizer and
sampling stay test-only C until Milestone 3.
