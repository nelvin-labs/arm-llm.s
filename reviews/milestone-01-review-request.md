# Review request: Milestones 0 and 1, candidate `2a914e8` (round 2)

Please review commit `2a914e8b55027a3d80685efaa25369330ab7d8c1` on `master` (local only)
as described in AGENTS.md, and write a verdict for each milestone (APPROVED, REVISE or
BLOCKED) to `reviews/milestone-00.md` and `reviews/milestone-01.md`. The earlier reports
are kept as `reviews/*-round-1.md`.

The project is a small LLM inference program written in AArch64 assembly for the
Raspberry Pi 3 (Cortex-A53). Milestone 0 covers the toolchain and test setup. Milestone 1
loads a model file, checks its header and size, and sets aside memory for later
computation.

## How to run the checks

In WSL Ubuntu, from the repository root:

```bash
bash tools/fetch_stories15m.sh     # only if reference/stories15M.bin is missing
make clean && make test
python3 tools/mutation_test.py . build/test/models /tmp/arm-llm-mutation
```

Claude's results at this commit, from a fresh clone:

| Target | Result |
| --- | --- |
| smoke | pass |
| gate | 20/20 |
| fixture | pass |
| isa | pass |
| unit | 737/737 |
| fault | 39/39 |
| cli | 48/48 |
| rss | pass, 70.5 MiB (limit 256 MiB) |
| mutation | 24/24 |

## Changes since the previous candidate (`e2260a5`)

The previous review run stopped before writing a report. Its saved output
(`reviews/round2-*.txt`) showed three problems. All three are fixed, and each is
explained in `reviews/milestone-01-responses.md`:

1. **CPU-compatibility check** (`tools/check_isa.sh`). It missed an instruction stored
   in a section that was not marked as code but was loaded into executable memory. It
   now checks every byte of each executable segment, using the program headers.
2. **Memory alignment** (`src/asm/arena.s`). Alignment was applied to the offset rather
   than the address. The address is now aligned, and invalid alignment values are
   refused.
3. **State after a failed call** (`src/asm/model.s`, `src/asm/state.s`). Some fields
   kept old values after an error. They are now cleared, as ARCHITECTURE.md describes.

Re-running the scripts in `reviews/round2_*.py` against this commit should show all
three fixed.

## Known limits

- No Raspberry Pi hardware has been used. Everything ran under QEMU, and hardware
  results are pending.
- The model file must not change while the program is running (documented in
  ARCHITECTURE.md).
