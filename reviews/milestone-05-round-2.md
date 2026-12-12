# Milestone 5 — Cortex-A53 AdvSIMD optimization

**Verdict: REVISE. Round 2.**

- Reviewed commit: `ad7f69ecc5af07baf45ac35b2c937fd5f99eced9` (`ad7f69e`).
- Review date: 2026-12-01, UTC+10.
- Request: [milestone-05-review-request.md](milestone-05-review-request.md).
- Responses: [milestone-05-responses.md](milestone-05-responses.md).
- [Round-1 report](milestone-05-round-1.md), archived byte for byte from the report
  committed in this candidate, preserves the REVISE verdict at `c1076c9`.

The seven round-1 findings are addressed in the implementation, controls and
replacement evidence. The new workload directly reaches 255 forward calls in all
three engine builds under QEMU, and the native records support the new comparison.
Three new medium findings remain in the added/changed helper scripts: the transition
test ignores failed valid builds, benchmark pipelines discard failures, and the
remote launcher interprets prompt text as shell syntax. One low finding corrects
an invalid inference from equal output bytes to equal execution counts.

No critical/high issue or new inference-kernel defect was verified. The full normal
suite, independent probes, canonical mutator controls and 99-mutation audit have
completed. Approval is held for the helper issues described below.

## Scope and environment

Reviewed AGENTS, CLAUDE, PLAN, PROGRESS, ARCHITECTURE, README, Makefile, Git history,
the request/responses, the round-1 report and the diff from `c1076c9`. Inspection
concentrated on all seven corrections, new gate controls, dependency stamp,
mutation healthy control, reference counter, benchmark launchers, archived attention
variant and replacement CSV/RSS records. Production `src/` and the numerical harness
are unchanged; their round-1 inspection and 45-configuration audit remain applicable,
with the full normal suite and registered mutations rerun at this SHA. Relevant
pinned run.c generation/counting logic was checked directly.

The source working tree initially was clean at the requested SHA. Builds ran in an
offline local clone at `/tmp/arm-llm-m05r2-review-v6bvvye8/checkout`, Ubuntu WSL2,
GNU binutils 2.42, AArch64 GCC 13.3.0 and QEMU 8.2.2, `-cpu cortex-a53`.
Reference commit: `350e04fe35433e6d2941dce5a1f53308f87058eb`. The copied model was
verified against SHA-256
`cd590644d963867a2b6e5a1107f51fad663c41d79c149fbecbbb1f95fa81f49a`.
Reference C is extracted from the pinned Git blob.

No real board, SSH connection or network access was used by this reviewer. Native
records were independently recomputed, not physically remeasured. Remote-shell
negative controls use private local fixtures and fake SSH/SCP tools. They are not
hardware measurements.

Reviewer changes are this report, its archive and new files under `reviews/`.
Implementation, committed tests, project instructions, responses, benchmark records,
other verdicts and Git configuration/history were preserved. No commit, push or
publication occurred. AGENTS already has the reviewer duties; the study guide is
deferred pending approval.

## Commands and results

[m05r2_validate.py](m05r2_validate.py) creates the exact-commit checkout and executes
these commands sequentially with checked exit statuses:

```bash
make clean
make test
make debug
aarch64-linux-gnu-readelf -h -lW -d build/arm-llm
aarch64-linux-gnu-nm -u build/arm-llm
make BUILD=build/repro build
```

Separately checked clean/test commands implement `make clean && make test` only in
the temporary checkout. [Primary evidence](m05r2-candidate-evidence.txt) records
actual output and successful completion. The normal suite and build checks all
exited zero; controlled failures are separately identified in the probe evidence.

| Check | Observed result |
| --- | --- |
| Smoke / M0 gate / pinned fixture | Pass / 20 passed / exact fixture match |
| ISA self-test / production scan | 38 forbidden forms and 9 defective executables rejected; production passes |
| Unit / fault injection | 766 / 48 passed, zero failed |
| Production / frozen scalar numerical suites | 1096 / 1100 passed; 510 ABI-checked calls each |
| Tokenizer-sampler / generation-clock / ownership-signals | 78 / 104 / 289 passed, zero failed |
| CLI | 105 passed, zero failed |
| New normal-suite controls | Fixture 5; variant gate 4; five valid reuse builds plus invalid-build refusal; stream UBSan boundary cases; summary 10/10 |
| Touched / generation RSS under QEMU | 72,276 / 69,440 KiB; both below 131,072 KiB |
| Debug / separate-directory production rebuild | Pass / byte identical |
| Original ISA/configuration/sample-count controls | Corrected behavior reproduced |
| Replacement A/B records | All 21 complete ten-pair datasets recompute consistently |
| New workload, direct forward counters | Reference, production, scalar and archived attention each reach 255 |
| Native RSS record conversion | Highest recorded 63,800 KiB = 62.3046875 MiB |
| Canonical mutation control | Missing models rejected with status 2; healthy control passes; mutant 25 detected (1/1 subset) |
| Independent registered-mutation audit | 99/99 detected; no setup/build failures or unexpected timeouts |

The default production binary retains SHA-256
`4dfcd6d55a7a69ae47d453459dfc083fddce6c7299f3ea3e7b1d50f19dec11bb`,
211,712 bytes, and rebuilds byte for byte in a separate output directory. The
logged GNU ld command links exactly 18 handwritten assembly objects, with no
libraries, `-static -z separate-code -z noexecstack`. ELF has no interpreter/dynamic
section or undefined symbols; code/constants/data and stack permissions remain
separated. Test-only instrumentation and controlled sampler binaries are separate
artifacts. No new register/stack/ISA or production memory-safety regression was
verified in this source-identical candidate.

## Round-1 findings

| Finding | Original severity | Round-2 disposition |
| --- | --- | --- |
| M05-01: scalar fixture ignores emulator failure | Medium | Corrected by checked command/output helper and five controls |
| M05-02: variant gate ignores ISA failure | Medium | Corrected; independent ISA-failure control now rejects the variant |
| M05-03: stale MM configuration in existing builds | Medium | Build dependency corrected; manual valid/invalid reuse controls pass. The new regression script has a separate failure-propagation defect, M05-08 |
| M05-04: capped workload executes 222 positions | Medium | Replacement workload directly verified at 255 in all builds, with replacement native comparisons. Metadata inference caveat is M05-10 |
| M05-05: KEEP from one pair | Low | Corrected; one pair is INVALID and the ten-pair positive control remains valid |
| M05-06: stream benchmark t[64] overrun | Low | Bounded parsing/loops and UBSan controls added |
| M05-07: RSS units and cooldown mismatch | Low | Corrected conversion/maximum; actual 48 °C procedure recorded as a deviation |

The fixture helper checks the command's own exit before comparing bytes, and the
Makefile propagates its failure. The variant gate records both kernel and scanner
statuses and requires both. [m05r2_gate_probe.py](m05r2_gate_probe.py) reruns the
original controlled ISA/configuration/single-pair cases against this candidate;
[gate evidence](m05r2-gate-evidence.txt) confirms their corrected behavior.

The MM stamp covers every ASFLAGS object, including main/debug/scalar objects and
the production C oracle build. Reused A1 -> A2 now equals a fresh A2 build exactly;
invalid A3 fails instead of silently reusing an old executable. Rebuilding all
objects also prevents mixed absolute MM_* symbols in the linked binary. M05-08
concerns the new test's response to a failed build, rather than a recurrence of
the original successful-but-stale build.

The reported no-op behavior is also independently verified:
[m05r2_noop_probe.py](m05r2_noop_probe.py) requests the existing default engine and
kernel test with AS, CC and LD set to fail if invoked. It exits zero, confirming
that an unchanged stamp does not rerun those tools. [No-op evidence](m05r2-noop-evidence.txt).

The stream benchmark validates range/parse/argument count before allocation or
indexing, with a maximum of 64 repeats and bounded MiB arithmetic. The updated
summary rejects insufficient/incomplete/duplicate/nonfinite data before KEEP.
New normal-suite controls exercise both tools.

### Replacement workload and native records

[m05r2_workload_audit.py](m05r2_workload_audit.py) runs the provided count helper,
then independently checks the instrumented pinned reference subprocess's exit
status and full output digest. It separately counts the actual forward calls in
production, frozen scalar and archived-attention engine builds, using unchanged
production generation logic and the original review counter wrapper.
[Workload evidence](m05r2-workload-evidence.txt) shows **255 calls in every build**
for "Lily and Tom went to the big forest", `-t 0 -n 255`.

All four outputs have full SHA-256
`38ea80d2b4487dfb2a1b58c1bbf5eea045d3a978c796d73a501fbfcc1546c44b`,
matching every row in both new Pi datasets. The archived attention executable is
rebuilt in a private scratch tree and matches the recorded `8ce3a46dd7f312c5...`
binary identity. Instrumented QEMU times are not used as benchmark evidence.

[m05r2_benchmark_audit.py](m05r2_benchmark_audit.py) independently validates row
counts, complete unique pairs, numeric/clock/throttle fields, hashes and decisions
for all 21 CSVs. [Benchmark evidence](m05r2-benchmark-evidence.txt):

| Replacement comparison | A median | B median | Gain / decision |
| --- | --- | --- | --- |
| Production vs archived attention | 31.777921 tok/s | 32.529782 tok/s | +2.365987%; 10/10 wins; DROP below 3% |
| M4 scalar vs M5 production | 15.575212 tok/s | 31.785581 tok/s | +104.077996% = 2.04078×; 10/10 wins |

Recorded temperature ranges are 43.5–52.6 °C and 47.2–53.7 °C; clocks remain within
the documented 1.4 GHz tolerance and throttle flags are zero. The corrected peak
RSS is 62.30 MiB, within 128 MiB. Original 222-position records remain preserved
and qualified. This addresses the actual workload gap; it does not make output
hash equality a general proof of token history or execution count.

## New findings

### M05-08 — MEDIUM — Transition test skips failed valid builds and succeeds

**Verified.** `tools/check_mm_params.sh:31–37` invokes each valid reused-directory
build as `build ... && expect ...`. When build fails, expect is skipped and rc is
never set. Lines 39–40 can then print that every transition passed and exit zero.
Because this script is in `make mm-params-test` / `make test`, the required
regression check can falsely pass a broken transition.

[m05r2_failure_probe.py](m05r2_failure_probe.py) supplies private controlled build
commands: fresh builds succeed, the invalid A3 case fails as expected, and every
valid reused-directory build returns 17. The unchanged test script exits zero and
prints its overall success message, despite doing no successful reused-build
comparisons. The healthy synthetic control also passes.
[Failure evidence](m05r2-failure-evidence.txt) records
`fail-all-reused=1; SCRIPT_EXIT=0` and only the invalid-case ok line.

**Correction:** explicitly fail or set rc when any expected-valid build fails,
while retaining the intentional invalid-build case. Check that all five valid
comparisons were performed. Add controls failing each valid transition individually
and all valid reused builds. `set -e` alone does not repair failures hidden on the
left side of an AND list.

### M05-09 — MEDIUM — New benchmark helpers still discard failure statuses

**Verified in two paths.**

- `tools/count_positions.sh:22–24`: the emulator is piped through sed without
  pipefail or a separate status check. A reference that emits the expected output
  and count, then exits 37, still produces a successful `calls=255 ...` report.
  Even `set -eu` does not recover the discarded upstream status.
- `tools/pi_ab_run.sh:35–40`: the summary group is piped to tee. If ab_summary
  rejects the CSV with status 2, tee returns zero and the launcher succeeds. Its
  `set -e` caller can therefore continue after an INVALID benchmark record.

The same [failure probe](m05r2_failure_probe.py) isolates both paths with controlled
local tools. It records `emulator-exit=37; SCRIPT_EXIT=0`. A one-pair CSV is visibly
rejected as INVALID by the real candidate summary, yet the board launcher returns
zero (`pairs=1; SCRIPT_EXIT=0`). The valid ten-pair control succeeds. Fake SSH/SCP
avoid any network or hardware action; these fixtures test error propagation only.

**Correction:** propagate emulator and summary failures through their pipelines
and callers. Check count/hash output is usable before publishing metadata. Add
right-output/nonzero-reference-exit, missing-count, INVALID-summary and valid-run
controls at the actual helper entry points. Keep the successful raw records;
these failures do not show the committed valid native measurements are wrong.

### M05-10 — LOW — Equal stdout is not proof of equal token counts

**Verified inference/documentation defect; nonblocking by itself.**
`tools/count_positions.sh:9–11`, `tools/pi_ab_run.sh:10–13,38–39` and the progress
summary treat equal decoded stdout hashes as proof of equal token histories and
engine forward-call counts. Decoding/printing is not one-to-one: valid nonprintable
pieces are suppressed, and different token sequences can concatenate to the same
bytes.

[m05r2_output_proof.py](m05r2_output_proof.py) demonstrates this with the real
production generation/decoding code. With byte 0x01 as prompt, one- and two-step
limits both output only a newline, while direct counters give one and two calls.
A stronger private sampler control uses **identical arguments** (empty prompt,
limit 3) with valid returned IDs `[1]` versus `[4,1]`: both output the identical
newline, but execute one versus two forward calls.
[Output evidence](m05r2-output-evidence.txt) preserves the outcomes. The sampler
substitutions are test-only counterexamples, not observations of the normal Lily
workload, which was independently counted at 255.

**Correction:** label the helper's result as a reference count, remove the claimed
hash implication, and obtain an engine count from direct instrumentation or token
trace when certifying a workload. Keep timing and instrumentation runs separate.
The independently verified replacement workload does not need to be discarded.

### M05-11 — MEDIUM — Prompt text is interpolated into a remote shell command

**Verified development-launcher command injection and ordinary-input failure.**
`tools/pi_ab_run.sh:28` places PROMPT inside literal single quotes in the SSH command
string without escaping its contents. A normal prompt containing an apostrophe,
"Lily's little dog", produces an unmatched-quote error. A prompt can also close the
quote and introduce a shell command under the remote user's existing privileges.

[m05r2_prompt_probe.py](m05r2_prompt_probe.py) replaces SSH with a **private local
shell fixture**, redirects every interpreted `~/m5` path into that fixture and
uses dummy board scripts. The ordinary positive case succeeds; the apostrophe case
fails with status 2. A controlled prompt containing a printf marker creates only
`private-remote/prompt-was-executed.txt`, proving prompt text became shell syntax.
[Prompt evidence](m05r2-prompt-evidence.txt). No real SSH connection, remote command
or destructive operation occurred.

**Correction:** transmit prompt and other interpolated argument values with robust
shell quoting/encoding that preserves arbitrary text as data. Add literal
apostrophe, spaces, newline and shell-metacharacter cases, including a marker that
must never execute. Current simple-prompt measurements are unaffected; no inference
assembly change is required to fix this launcher.

## Reproduction, remaining limitations and verdict

From WSL in the source repository:

```bash
python3 reviews/m05r2_validate.py --hold
# Once the temporary checkout's objects exist, in a second WSL shell:
tree="$(sed -n 's/^M05R2_WORKSPACE=//p' reviews/m05r2-candidate-evidence.txt)/checkout"
python3 reviews/m05r2_gate_probe.py "$tree"
python3 reviews/m05r2_failure_probe.py "$tree"
python3 reviews/m05r2_prompt_probe.py "$tree"
python3 reviews/m05r2_benchmark_audit.py "$tree"
python3 reviews/m05r2_workload_audit.py "$tree"
python3 reviews/m05r2_output_proof.py "$tree"
python3 reviews/m05r2_mutator_controls.py "$tree"
```

Run the dependent probes in that order when reproducing. The setup-failure and
controlled-counterexample drivers deliberately expect the observed bad behavior;
a zero driver exit means the reproduction succeeded, not that the affected
implementation is approved. Fake remote-shell commands are confined to a private
fixture. The project's reference-count helper also uses its own fixed
`/tmp/count_out.txt`; no real SSH or network operation is made by these probes.

The numerical error floor remains an empirical acceptance budget rather than a
formal forward-error proof. Native measurements were audited, not physically
repeated. The archived attention variant is not production, and the current exact
kernel model does not certify all its intermediate tensors; it remains discarded.
The M6 comprehensive benchmark is still pending.

The independent staged audit imports all 99 exact candidate tuples,
requires a healthy baseline, excludes build/setup errors and unexpected timeouts,
and stops at the first meaningful detecting harness/control. It is not the canonical
every-suite-on-every-mutant schedule. The canonical harness is separately exercised
on its missing-model setup refusal, healthy control and mutant 25. All 99 staged
mutations were detected; the only outer timeout is mutant 13's intended FIFO hang.
Retargeted matmul mutant 25 and mutants 92–99 fail kernel-harness assertions with
exit 1; their [exact diagnostics](m05r2-new-mutant-assertions.txt) are preserved.
The [mutation log](m05r2-mutation-evidence.txt) and
[canonical-control log](m05r2-mutator-controls.txt) record completion. The final
[artifact check](m05r2-artifact-check.txt) verifies counts, markers, archive/provenance,
unchanged source/binary, reviewer Python syntax and local report links.

**Final verdict: REVISE.** Correct M05-08, M05-09 and M05-11 before approval; resolve
the low metadata claim M05-10 in the same revision. No new production-kernel defect
was found. Record responses and controls in `reviews/milestone-05-responses.md` and
request review of the corrected SHA. No repeat of the valid native timing data is
required merely to repair these helper failures and text-handling defects.
This is round 2; the next review is the third allowed round under CLAUDE.md.
