# Milestone 5 — Cortex-A53 AdvSIMD optimization

**Verdict: APPROVED. Round 3 of 3.**

- Reviewed commit: `f1387f16b5f1a239f9ac2c40317fbfa1c28e6f45` (`f1387f1`).
- Review date: 2026-12-01, UTC+10.
- Scope: Milestone 5, including the round-2 helper corrections, new direct engine
  counter, regressions, numerical correctness, build/ISA/ABI requirements and
  committed native evidence.
- Request: [milestone-05-review-request.md](milestone-05-review-request.md).
- Responses: [milestone-05-responses.md](milestone-05-responses.md).
- Historical verdicts: [round 1](milestone-05-round-1.md), REVISE at `c1076c9`;
  [round 2](milestone-05-round-2.md), REVISE at `ad7f69e`. The round-2 archive is
  byte-identical to the report committed in this candidate.

All eleven previous findings are resolved. No remaining critical, high, medium or
low acceptance blocker was verified. One nonblocking documentation correction is
recorded below for the publication step. The complete normal suite, clean
rebuild, independent adversarial controls and 99-mutation audit passed at the exact
candidate. The production binary is unchanged from the earlier M5 candidates.

## Environment and boundaries

Read AGENTS.md, CLAUDE.md, PLAN.md, PROGRESS.md, ARCHITECTURE.md, README.md, Makefile,
Git history, request/responses, both prior reports, relevant tests and pinned
llama2.c code. Reviewed the entire implementation diff from `ad7f69e` and retained
round-1 production inspection where the code is byte-identical. In particular,
`src/`, `tests/harness/`, `tests/oracle/` and `tools/mutation_test.py` are unchanged
from round 2; production and the numerical harness/oracles also match `c1076c9`.

The source tree initially was clean at the requested SHA. Offline local clones
and test fixtures were created under WSL `/tmp`, primarily:
`/tmp/arm-llm-m05r3-review-9nx2msk_/checkout`.

- Ubuntu WSL2, x86-64 host, kernel `6.6.87.2-microsoft-standard-WSL2`.
- GNU binutils 2.42, AArch64 GCC 13.3.0, QEMU 8.2.2; `-cpu cortex-a53`.
- Reference: `350e04fe35433e6d2941dce5a1f53308f87058eb`; reference C extracted
  from its Git blob rather than trusting submodule working-tree line endings.
- Model SHA-256 verified before copying:
  `cd590644d963867a2b6e5a1107f51fad663c41d79c149fbecbbb1f95fa81f49a`.

No physical board, real SSH/SCP connection or network was used by this reviewer.
Native records were recomputed and checked against reproducible binaries and
workload outputs; they were not physically remeasured. Fake remote controls are
explicitly synthetic and make no performance claim. The actual board script was
exercised locally with private HOME, fake platform probes and a sudo input sink;
no system governor was written.

Reviewer changes are this report, its round-2 archive, and scripts/evidence under
`reviews/`; educational material is maintained outside the repository as AGENTS
requires. Production sources, existing tests, benchmark records, responses,
project instructions and other verdicts were preserved. No commit, push or Git
configuration/history change occurred. AGENTS already contains the review duties.

## Commands and actual results

[m05r3_validate.py](m05r3_validate.py) creates an exact-commit local checkout,
checks prerequisites and executes each command with its exit status checked:

```bash
make clean
make test
make debug
aarch64-linux-gnu-readelf -h -lW -d build/arm-llm
aarch64-linux-gnu-nm -u build/arm-llm
make BUILD=build/repro build
```

These separately checked commands implement `make clean && make test` in the
isolated checkout. Every command above exited zero. The two production outputs
were byte-identical. [Primary output](m05r3-candidate-evidence.txt) includes the
actual compiler/linker invocations, suite results and completion marker.

| Check | Independently observed result |
| --- | --- |
| Smoke / M0 gate / pinned fixture | Pass / 20 passed / exact stdout match |
| ISA | 38 forbidden forms and 9 defective executables rejected; production scan passes |
| Unit / fault injection | 766 / 48 passed; zero failed |
| Production / frozen scalar numerical suites | 1096 / 1100 passed; 510 ABI-checked calls each |
| Tokenizer-sampler / generation-clock / ownership-signals | 78 / 104 / 289 passed; zero failed |
| CLI | 105 passed; zero failed |
| Parameter transitions | 8 self-test cases pass; all 5 real valid reuse builds equal fresh builds; illegal A3 fails |
| Other dev-tool controls | Fixture 5; variant gate; stream_read UBSan/input boundaries; summary 10/10; both counter self-tests; launcher controls; 5/5 planted helper defects caught |
| QEMU RSS | Touched peak 72,148 KiB; generation 69,436 KiB; both below 131,072 KiB |
| Release / debug / reproducibility | Pass; release byte-identical in separate build directory |
| Independent helper controls | Each failed valid transition and all-valid-fail case rejected; all 7 remote-step failures and both count failures rejected |
| Actual board-script prompt path | 9 ordinary/hostile prompts × 20 engine invocations preserved exactly; no injected marker; 4 invalid token cases refused before remote action |
| New counter, independent checks | Actual 64 / 222 / 255 calls; stdout equals uninstrumented production; exit statuses 0 / 1 / 2 preserved |
| Wrapped-forward numerical/ABI probe | 468 passed, zero failed; 204 ABI-checked calls |
| Independent registered mutations | 99/99 detected, including all 9 matmul mutants by assertions |
| Canonical mutator controls | Missing models rejected, status 2; healthy control passes; mutant 25 killed, 1/1 subset |
| Native-record audit | All 21 complete ten-pair CSV datasets recompute consistently |

The production executable is 211,712 bytes, SHA-256:
`4dfcd6d55a7a69ae47d453459dfc083fddce6c7299f3ea3e7b1d50f19dec11bb`.
GNU ld links exactly 18 handwritten assembly objects directly, with
`-static -z separate-code -z noexecstack` and no libraries. ELF has no interpreter,
dynamic section or undefined symbols. Code, constants and writable storage retain
separate permissions; the stack is non-executable. The new counting object is
linked only into a test executable (`Makefile:196–206`).

### Additional reproducible checks

With the isolated checkout path as `$TREE`, run these from WSL, using this
repository's absolute path for the reviewer scripts:

```bash
python3 reviews/m05r3_helper_probe.py "$TREE"
python3 reviews/m05r3_gate_probe.py "$TREE"
python3 reviews/m05r3_counter_probe.py "$TREE"
python3 reviews/m05r3_workload_audit.py "$TREE"
python3 reviews/m05r3_benchmark_audit.py "$TREE"
python3 reviews/m05r3_mutator_controls.py "$TREE"
python3 reviews/m05r3_noop_probe.py "$TREE"
```

The validation runner additionally invokes
[m05r3_mutation_audit.py](m05r3_mutation_audit.py). It imports all 99 exact
candidate mutation tuples, uses the unmodified candidate harnesses and
positive-checked CLI comparisons, and stops at the first meaningful detection.
Build/setup failures and unexpected timeouts do not count as kills. The one
expected FIFO hang is mutant 13. This is a staged detection audit, not a claim
that every full suite was run separately on every mutant. The complete healthy
candidate suite ran first; the canonical mutator's healthy control also passed.

Evidence: [helper probes](m05r3-helper-evidence.txt),
[gate probes](m05r3-gate-evidence.txt), [counter/ABI probes](m05r3-counter-evidence.txt),
[workload audit](m05r3-workload-evidence.txt),
[benchmark recomputation](m05r3-benchmark-evidence.txt),
[mutation audit](m05r3-mutation-evidence.txt),
[matmul assertion transcripts](m05r3-new-mutant-assertions.txt),
[canonical mutator controls](m05r3-mutator-controls.txt),
[no-op rebuild](m05r3-noop-evidence.txt),
[final artifact verification](m05r3-artifact-check.txt).

Two reviewer-fixture attempts were corrected and rerun, without changing candidate
code or weakening an acceptance check. The [first helper attempt](m05r3-helper-attempt-1.txt)
encountered a negative host wall-clock duration, which the candidate correctly
rejected; the synthetic test now supplies deterministic timestamps. The
[first counter attempt](m05r3-counter-attempt-1.txt) incorrectly expected usage
status 1; `src/asm/main.s:15,280–285` specifies 2. The final run checks 2 and passes.

## Findings: correction verification

The following severity grades belong to the historical findings; none remains
open. Reproduction commands now reject the controlled failures as required.

| ID | Original severity | Round-3 verification / required correction status |
| --- | --- | --- |
| M05-01 | Medium | Scalar fixture uses a checked command plus exact output comparison; five controls pass. `Makefile:213–216`, `tools/check_fixture_cmd.sh`. Resolved. |
| M05-02 | Medium | Variant checker requires both kernel and ISA success. Own ISA-failure-only control returns nonzero. `tools/mm_variants.sh`; gate evidence. Resolved. |
| M05-03 | Medium | Effective MM stamp forces changed configurations to rebuild. A1→A2 matches fresh A2; illegal A3 fails; unchanged build succeeds with AS/CC/LD=false. `Makefile:62–71`. Resolved. |
| M05-04 | Medium | Lily workload directly executes 255 calls in production, frozen scalar and archived attention builds. Replacement native decisions use that workload. Workload evidence and `bench/m5/rerun-*-full255.*`. Resolved. |
| M05-05 | Low | One-pair data produces INVALID/status 2; complete ten-pair control succeeds. `tools/ab_summary.py`; gate evidence. Resolved. |
| M05-06 | Low | stream_read validates bounds including 65 repeats; UBSan/input controls remain in the full suite. `tests/bench/stream_read.c`, `tools/check_stream_read.sh`. Resolved. |
| M05-07 | Low | KiB/MiB conversion and 48 °C cooldown deviation remain accurately recorded. Highest supplied native RSS is 63,800 KiB = 62.3046875 MiB. Resolved. |
| M05-08 | Medium | `tools/check_mm_params.sh:28–54` explicitly fails each failed valid build and requires 5 comparisons. Independent injected failures at steps 1,2,4,5,6, and all valid builds, each return 1. Eight built-in controls also pass. Resolved. |
| M05-09 | Medium | `tools/count_positions.sh:33–47` checks the reference status and a decimal count; `tools/pi_ab_run.sh:45–56,64–73` checks remote steps, both counts and summary status. Correct output followed by failure is rejected; INVALID one-pair data fails; planted status-loss defects are caught. Resolved. |
| M05-10 | Low | `tests/bench/count_forward.s:17–44` directly counts production forward calls. `tools/count_engine_calls.sh:17–31` checks status/count, and docs distinguish reference count, engine count and stdout equality. Independent C counters agree. Resolved. |
| M05-11 | Medium | `tools/pi_ab_run.sh:35–52` validates remote tokens and transfers the prompt as a file. `tools/pi_ab.sh:23–27,48` reads it and passes a quoted argv value. The actual board script preserves all tested hostile prompts, including trailing newlines; no commands execute. Resolved. |

No required code correction remains. Claude should finalize publication/status
wording through the existing workflow and retain the regression controls and raw
records. Review approval authorizes neither a push by Codex nor a production edit.

### M05-12 — LOW — Historical executable-size wording needs publication cleanup

**Verified, nonblocking documentation correction.** `ARCHITECTURE.md:26–27` still
says the executable is about 156 KB. The current release is 211,712 bytes
(206.75 KiB), independently reproduced in both build directories. Reproduce with
`stat -c %s build/arm-llm` after `make build`; the primary evidence records the
same byte count and full hash.

**Recommendation:** update the current-size statement, or label 156 KB as an
earlier milestone's measurement, when Claude finalizes the documentation. This
does not affect a correctness, ABI, ISA, RSS or performance acceptance criterion;
CLAUDE.md explicitly places final documentation after review approval. No source
or binary change is requested.

## Numerical, architectural and safety assessment

The production matmul's deliberate FP32 reduction order remains documented in
`src/asm/kernels.s:10–24` and operation-matched by
`tests/harness/kernel_test.c:132–159`. The independent full suite checks that model
and scalar/double comparisons at 16+8+64+256 positions, with finite-value checks
and per-tensor bounds. The scalar path preserves pinned-reference order and the
fixture. There were zero unexplained argmax differences. Guard-page, alignment,
zero-size, tail, row-stride and cancellation cases remain active.

Round 1's separate partition-first oracle and 45-configuration audit remain valid
for byte-identical production source; they were not rerun in round 3. The full
normal suites and all registered mutants were rerun. Matmul preserves d8–d15 in
its aligned 64-byte frame, avoids callee-saved x19–x28, and leaves x29/x30 intact
(`src/asm/kernels.s:237–265`). No new production allocation, ownership change or
unchecked tensor arithmetic was introduced.

The new test-only forward wrapper touches caller-saved x9/x10 and tail-calls with
arguments intact. Its exit wrapper saves x29/x30 and the original status in a
32-byte aligned frame. Counter storage is a private aligned 64-bit BSS word;
these bounded single-threaded workloads cannot overflow it. Separate linking of
the unchanged numerical harness through this wrapper passed 468 checks and 204
ABI canaries. SIGBUS's raw fatal exit bypasses the printer; the helper rejects a
nonzero exit or missing count rather than certifying that path.

## Native evidence and remaining limitations

The supplied records identify the Pi 3 Model A+, 1.4 GHz clock policy, temperatures
and throttle state. All 21 A/B datasets have ten complete unique pairs, finite
positive times/rates and unflagged rows. Independent recomputation gives:

| Workload / comparison | Baseline median | Candidate median | Decision |
| --- | --- | --- | --- |
| 64 calls, scalar→production | 16.420647 tok/s | 35.541218 tok/s | 2.1644×; 10/10 wins; KEEP |
| Full 255 calls, scalar→production | 15.575212 tok/s | 31.785581 tok/s | 2.0408×; 10/10 wins; KEEP |
| Full 255 calls, production→archived attention | 31.777921 tok/s | 32.529782 tok/s | +2.366%; 10/10 wins; DROP, below 3% |

Full-coverage output SHA-256 independently reproduced by reference and all three
engine builds:
`38ea80d2b4487dfb2a1b58c1bbf5eea045d3a978c796d73a501fbfcc1546c44b`.
The archived attention executable rebuilds to
`8ce3a46dd7f312c5613201a6abf071c7230c78147221e28cf6a44b9ca96eb72b`.
The native RSS maximum in the supplied record is 62.3046875 MiB, below 128 MiB.

Limitations:

- These native records were provided by the implementation workflow and audited;
  this reviewer did not personally measure the physical board. QEMU correctness
  results establish no native throughput, thermal or power property.
- Direct engine counts are measured under QEMU on identified builds. Equal native
  stdout alone is not a per-native-run token trace or execution counter. This
  distinction is now stated accurately and does not invalidate the fixed-workload
  comparison supported by the separate direct counters.
- Rejected attention's intermediate-tensor traces were not retained. It is archived
  development material and is not linked into the accepted production executable.
- Bounds, random samples, guards and mutations are finite evidence, not exhaustive
  proof over every FP32 bit pattern or every operating-system state.
- The launcher retains its default for an explicitly empty prompt
  (`tools/pi_ab_run.sh:25`); this optional-argument behavior is not a production
  inference defect or a blocker for the certified nonempty workloads.
- Milestone 6's broader benchmark, multicore and INT8 work remain separate future
  milestones. No generalized model/workload speedup is claimed here.

All required Milestone 5 acceptance criteria are satisfied by the independent
functional/static checks and audited native evidence, with those limits recorded.

**Final verdict: APPROVED.**
