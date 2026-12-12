# Milestone 0 — Environment, toolchain, reference and smoke test

## Round 2 metadata and verdict

- Date: **2026-11-29**, UTC+10.
- Reviewed candidate: **e2260a55312394d210aed23583430ac76a130200**.
- Baseline: `d8c8b55e6e79f47d47f501a9d9f1b4b1de0addaa`.
- Reference pin: `350e04fe35433e6d2941dce5a1f53308f87058eb`.
- Round: **2 of 3**. [Round 1 preserved here](milestone-00-round-1.md).
- Scope: M0 smoke executable, corrected gate, download and fixture tools, reference
  provenance, gate regressions and build reproducibility. Read the request/responses,
  instructions, plan, architecture, progress, README, Makefile, sources, tests and diff.
- Environment: WSL2 Ubuntu 24.04.3 LTS, x86-64 Linux
  `6.6.87.2-microsoft-standard-WSL2`, binutils 2.42, GCC 13.3.0, QEMU user-mode
  8.2.2 (`1:8.2.2+ds-0ubuntu1.18`), explicit Cortex-A53.
- Builds/fixtures ran in isolated WSL `/tmp` directories. No production or existing
  test implementation, main-checkout build output, Git configuration/history, remote
  or visibility was changed. The initial worktree difference was only the completed
  review-request metadata. No physical Raspberry Pi was used.

**APPROVED — M0 acceptance criteria are satisfied at this exact candidate.** All six
round-1 findings are closed by inspected changes and independent tests. This approves
M0's scope, not the combined candidate: [Milestone 1 remains REVISE](milestone-01.md).

## Commands, actual results and evidence

A fresh local Git clone was detached at the candidate using command-scoped
`core.autocrlf=true`; its pinned submodule was initialized. The model was copied only
after checking its SHA-256. Engineer-generated build output was not reused.

Reproduce from the project root in WSL:

```bash
set -o pipefail
python3 reviews/round2_validate.py 2>&1 | tee /tmp/round2-candidate.txt
python3 reviews/round2_m0_controls.py /tmp/round2-candidate.txt 2>&1 | tee /tmp/round2-m0-controls.txt
python3 reviews/round2_adversarial.py /tmp/round2-candidate.txt 2>&1 | tee /tmp/round2-adversarial.txt
python3 reviews/round2_contract_controls.py /tmp/round2-candidate.txt 2>&1 | tee /tmp/round2-contracts.txt
```

The first script also runs the complete M1 gate/mutation suite. Diagnostic probes
deliberately demonstrate current defects; script completion is not approval of a
false pass. The original run used `/tmp/arm-llm-round2-mlb84zgs/checkout`.

Original transcripts:

- [Candidate build, full gate, ELF inspection and mutations](round2-candidate-evidence.txt).
- [Download, provenance and standalone fixture controls](round2-m0-controls-evidence.txt).
- [Additional boundary checks and changed-reference-source control](round2-adversarial-evidence.txt).

The initial independent clone/submodule initialization and separate successful
download used network access before the user's later offline-only steering. Remaining
review/report work was offline. Rerunning the controls above may access the network;
the scripts now default to cloning the reference locally and reusing the verified
model, so the commands above work offline. Network fetching requires an explicit
`--allow-network` option and was not repeated after that steering.

| Personally executed command/check | Actual result |
| --- | --- |
| Fresh detached clone, pinned submodule, LF checks | Correct candidate/reference; checked scripts and Makefile remain LF |
| `make test` | Exit 0, including smoke, 20/20 gate regressions and fixture verification |
| Wrong message, missing/extra LF, embedded NUL, exit 3, dynamic binary, SDOT | All correctly rejected |
| Missing-A53 and failed-readelf shims | Correctly rejected; good smoke control accepted |
| Changed final checkpoint byte / missing checkpoint | Rejected before reference execution |
| Failed and checksum-invalid downloads | Rejected; previous model retained; partial files removed |
| Candidate fetch script into separate scratch model path | Exit 0; expected hash installed; no partial file remains |
| Fixture verification with no build directory | Exit 0; original golden stdout unchanged |
| Changed tokenizer / reference HEAD moved to a parent in a separate clone | Both rejected, exit 1 |
| Working-tree run.c replaced with an uncompilable `#error` in isolated checkout | Fixture still verifies because pinned blob is compiled; original bytes restored |
| `make debug`, `make BUILD=build/repro build` | Exit 0; M1 production rebuild byte-identical |
| Final isolated candidate `git status --porcelain` | Empty after full candidate/mutation run |

Verified model SHA-256:
`cd590644d963867a2b6e5a1107f51fad663c41d79c149fbecbbb1f95fa81f49a`.
Tokenizer identity enforced before execution:
`50a52ef822ee9e83de5ce9d0be0a025a773d019437f58b5ff9dcafb063ece361`.
Greedy stdout remains byte-identical, SHA-256
`32680de023a55d9eda57ec35c0a134eac7907285edf9b83827a946e2afaadfb5`.

## Round-1 findings: disposition

| Finding | Correction and independent evidence | Result |
| --- | --- | --- |
| M0-01: default-CPU fallback | run_smoke_test.sh requires A53 listing and executes with explicit CPU; unavailable-CPU/SDOT cases reject | Closed |
| M0-02: integrity recorded but not enforced | reference_fixture.sh checks model/tokenizer hashes and HEAD, then extracts pinned run.c; altered inputs reject and edited source cannot enter oracle | Closed |
| M0-03: inspection failures ignored | readelf exit statuses checked before examining captured output under C locale; exit-42 probes reject | Closed |
| M0-04: lossy stdout capture | File capture and cmp preserve exact bytes; all newline/NUL regressions reject | Closed |
| M0-05: missing build directory | Script creates build/ref; verified without any build directory present | Closed |
| M0-06: interrupted download clobbers model | Same-directory temporary file, verification, cleanup trap and final rename; success/failure controls pass | Closed |

Replacing clean-working-tree checks with pinned-blob extraction is accepted. The
Linux run.c oracle has no project-local source dependency requiring additional
mutable files; tokenizer identity is separately enforced. The uncompilable-source
control verifies this trust boundary. The script's help-status handling also preserves
the CPU restriction: actual execution always requires the named Cortex-A53 model.

## Executable, ABI and safety assessment

`src/asm/smoke/smoke.s` is unchanged. Its only linked object is handwritten assembly,
assembled with `-mcpu=cortex-a53` and linked directly with `ld -static`. The known
eight-instruction program still writes its assembler-calculated 44-byte buffer and
exits. No stack manipulation, callable callee-save obligation, dynamic allocation or
model parsing was introduced into this M0 artifact. No memory, ABI or unsupported
instruction defect was found in it.

Fresh builds establish source provenance in addition to ELF checks; static linking
alone would not establish absence of compiled-in C/library code. The added M1 binary
has its own separate assessment.

## Findings this round

No new critical, high or medium M0 finding. All blocking M0 issues are resolved.

**LOW, nonblocking documentation cleanup:** `tools/reference_fixture.sh:3-5` still
describes requiring a clean reference tree, while the implementation deliberately
extracts the pinned blob. Update the comment to describe the actual policy.
Reproduction: inspect that comment and the successful changed-source control above.

## Remaining limitations and publication boundary

- Approval establishes functional M0 acceptance under WSL2/QEMU, not physical Pi
  execution, native RSS, A53 timing/cache behavior, thermals or energy.
- Identical builds were checked with installed tool versions, not across toolchains.
- This round regenerates the fixed greedy fixture, not all upstream PyTorch tests
  or future numerical assembly kernels.
- M1's generic ISA-scanner bypass is not an unsupported instruction in this M0 smoke
  artifact. It remains an M1 approval condition.
- Keep the combined candidate unpublished until both milestones are approved.
  No publication or Git changes were performed by this reviewer.
