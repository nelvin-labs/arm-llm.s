# Milestone 0 — Toolchain, reference and smoke test

## Metadata and final verdict

- Review date: **2026-11-29**, UTC+10.
- Reviewed commit: **2a914e8b55027a3d80685efaa25369330ab7d8c1**.
- Round: **3**, following the user's stated count: original reports were round 1,
  e2260a5 was round 2. The newer request's round-2 label does not reset that history.
- Scope: M0 regression review within the requested M1 candidate; smoke source/build,
  M0 gate/fixture/download tools, pinned reference and previously resolved findings.
- Environment: Ubuntu WSL2 on x86-64, Linux 6.6.87.2-microsoft-standard-WSL2,
  binutils 2.42, GCC 13.3.0, QEMU user-mode 8.2.2 with Cortex-A53. No physical Pi.
- All builds/fixtures for this round were in WSL `/tmp`, using local Git objects
  and the existing checksum-verified model. **No network access was used this round.**
- Later commits/worktree changes appeared during review and are outside this verdict.
  No production source, existing test/tool implementation, Git settings/history or
  publication state was changed by the reviewer. Reports/evidence are in reviews/.

**APPROVED — Milestone 0 acceptance criteria remain satisfied at the exact commit
above.** This does not approve M1 or any newer commit. See
[the separate M1 verdict](milestone-01.md).

## Commands executed and actual results

The independent runner created a fresh detached clone under
`/tmp/arm-llm-round3-lp383ovc/checkout`, cloned the reference locally and checked out
pin `350e04fe35433e6d2941dce5a1f53308f87058eb`. The model's recorded SHA-256 was
checked before copying it. It then executed **make clean followed by make test**,
with failure of either command stopping the runner.

```bash
set -o pipefail
python3 reviews/round3_validate.py 2>&1 | tee /tmp/round3-candidate.txt
python3 reviews/round3_adversarial.py 2>&1 | tee /tmp/round3-adversarial.txt
python3 reviews/round3_contract_controls.py 2>&1 | tee /tmp/round3-contracts.txt
```

The supplementary scripts default to the saved primary log in reviews/; when rerunning
them, direct the primary output to `reviews/round3-candidate-evidence.txt` or adapt a
copied runner to the newly printed path. They reuse the preserved round-2 diagnostic
fixtures, retargeted to the exact round-3 checkout. Temporary paths may disappear;
the primary runner reconstructs them offline.

| Personally executed check | Actual result |
| --- | --- |
| `git diff --name-only e2260a5 2a914e8 --` M0 scripts/gate/Makefile/smoke | No changes in M0 implementation or gates |
| Fresh offline candidate/reference clones and model hash check | Correct versions and model bytes |
| `make clean` then `make test` | Both exit 0 |
| Smoke | Explicit Cortex-A53, expected exact output and exit 0 |
| M0 gate regressions | **20 passed, 0 failed** |
| Pinned fixture | Verified, original greedy stdout unchanged |
| Deliberately uncompilable working-tree run.c in isolated reference | Fixture still verifies from pinned blob; original bytes restored |
| `make debug`, `make BUILD=build/repro build` | Pass; M1 production rebuild byte-identical |
| M1 full suite and mutation run | Independently completed; details in M1 report |
| Final isolated candidate status | Clean after the primary/mutation run |

Evidence: [full candidate transcript](round3-candidate-evidence.txt),
[additional probes](round3-adversarial-evidence.txt),
[contract/RSS controls](round3-contract-evidence.txt).

The model hash remains
`cd590644d963867a2b6e5a1107f51fad663c41d79c149fbecbbb1f95fa81f49a`;
fixture stdout remains
`32680de023a55d9eda57ec35c0a134eac7907285edf9b83827a946e2afaadfb5`.
Tokenizer identity is enforced by the fixture tool before execution.

## Findings and disposition

No new critical, high or medium M0 finding. The six original findings remain closed:
required CPU selection, input integrity before reference execution, checked ELF
inspection, byte-preserving stdout comparison, standalone fixture build-directory
creation and atomic verified downloads. Source and regression tests were inspected
again; M0 tooling is unchanged since the independently verified round-2 candidate.

The unchanged smoke artifact is one handwritten assembly object linked directly by
ld -static. It uses eight base instructions, a constant 44-byte write and exit, with
no SP/callee-saved-register changes, allocation, model parser or runtime library.
No smoke memory/ABI defect was found.

**LOW, nonblocking carry-forward:** the reference fixture script's opening comment
still mentions a clean reference tree rather than pinned-blob extraction. Update
that comment when next editing the tool. It does not change the verified oracle.

## Limitations and history

- This is QEMU functional approval, not physical Pi execution, performance, native
  RSS, caches, thermals or energy validation.
- No claim of cross-toolchain-version reproducibility or full upstream PyTorch-suite
  success is made.
- [Round 1](milestone-00-round-1.md) and [round 2](milestone-00-round-2.md) are preserved.
- M1's remaining scanner coverage defect does not introduce an unsupported instruction
  into the unchanged M0 executable. Its separate verdict remains REVISE at 2a914e8.
- Later source fixes or publication claims do not expand this exact-SHA approval.
