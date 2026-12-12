# Milestone 3 — Tokenizer, sampling, generation and CLI

**Verdict: APPROVED. Round 2.**

- Reviewed Git commit: `d20f00ff9004a04062a77e77e479ea584bfe189f`.
- Review date: 2026-11-30, UTC+10.
- Request: [milestone-03-review-request.md](milestone-03-review-request.md).
- Implementation responses: [milestone-03-responses.md](milestone-03-responses.md).
- First-round report: [milestone-03-round-1.md](milestone-03-round-1.md), archived
  byte for byte from the report committed with this candidate.

All three round-1 findings are resolved. The complete normal suite, independent
failure/cleanup controls and all 73 registered mutations passed review. The
production executable still reproduces the committed greedy fixture byte for byte.
No blocking correction remains. One new low, nonblocking finding concerns the
committed test's claim to prove arena release; independent instrumentation confirms
the actual candidate releases the arena correctly.

## Scope and environment

Reviewed AGENTS, CLAUDE, the request/responses, PLAN, ARCHITECTURE, PROGRESS, README,
Makefile, Git history and the implementation/test diff from `1a306b5`. Production
changes are concentrated in generation clock handling, the extracted clock-seed
function, CLI routing and the new error code/message. The tokenizer, numerical
kernels, mapping and sampling behavior retain the first-round inspection; their
full regression suites were rerun. New `gen_test.c`, CLI oracle controls and the
four new clock mutations were inspected directly.

The starting working tree was clean at the requested SHA. Builds ran in an offline
local clone at `/tmp/arm-llm-m03r2-review-oa_t_tdt/checkout`, under Ubuntu WSL2.
Tools: binutils 2.42, AArch64 GCC 13.3.0, QEMU AArch64 8.2.2, `-cpu cortex-a53`.
The reference was locally cloned and detached at
`350e04fe35433e6d2941dce5a1f53308f87058eb`; reference C is compiled from its pinned
Git blob. The existing model was verified before copying: SHA-256
`cd590644d963867a2b6e5a1107f51fad663c41d79c149fbecbbb1f95fa81f49a`.
No network access was used.

Reviewer changes are this report, its archive, and new scripts/logs under `reviews/`.
Study material was added outside the repository in `../ARM64-LLM-Study/`, as directed
by AGENTS. Production sources, existing tests, project instructions, implementation
responses, other engineering documentation and M0–M2 verdicts were not changed.
No commit, push, publication, Git configuration or history change was performed.

## Commands executed and actual results

The validation launcher created its own exact-commit checkout and ran, sequentially:

```bash
make clean
make test
make debug
aarch64-linux-gnu-readelf -h -lW -d build/arm-llm
aarch64-linux-gnu-nm -u build/arm-llm
make BUILD=build/repro build
```

All exited zero. Separately checked clean/test commands have the same failure-stop
behavior as `make clean && make test`, and operate only in the temporary clone.
The launcher then ran the staged mutation audit and checked the checkout remained
Git-clean. [Primary evidence](m03r2-candidate-evidence.txt) records the commands,
actual output, tool versions, hash and successful completion marker.

| Check | Independently observed result |
| --- | --- |
| Smoke / M0 gate | Pass / 20 passed, 0 failed |
| Reference fixture | Pinned inputs verified; greedy stdout identical |
| ISA self-test / production scan | 27 forbidden forms and 9 defective executables rejected; production passes |
| Unit | 766 passed, 0 failed; 200,553 ABI-checked calls |
| Fault injection | 39 passed, 0 failed |
| Numerical kernels/forward | 431 passed, 0 failed; 208 ABI-checked calls |
| Tokenizer/sampler | 78 passed, 0 failed; 1,381 ABI-checked calls |
| Generation/clock harness | 104 passed, 0 failed |
| CLI, including oracle controls | 101 passed, 0 failed |
| Touched peak RSS | 72,208 KiB, approximately 70.5 MiB including QEMU |
| Actual generation RSS, 32 tokens | 69,424 KiB, approximately 67.8 MiB including QEMU; below 256 MiB gate |
| Debug / independent output-directory rebuild | Pass / byte identical |
| Independent registered-mutation audit | 73/73 detected; no setup/build failures or unexpected timeouts |
| Independent clock/cleanup/seed assertions | 97 passed, 0 failed; 38 ABI-checked calls |
| Independent oracle controls | Healthy reference accepted; five failure modes rejected |

Production binary: 198,512 bytes, SHA-256
`6ad94fd5977346078b4b65ea245ff2ab062213f98294fe0407e97c94292732ab`.
It links 17 handwritten assembly objects assembled with `-mcpu=cortex-a53` and
linked directly with `ld -static -z separate-code -z noexecstack`. ELF inspection
confirms AArch64 EXEC, separate code/constant-data/writable load mappings,
non-executable GNU stack, no interpreter and no dynamic section. `nm -u` printed
nothing. The additional C wrappers are confined to development test executables;
they are not linked into the production artifact.

Normal CLI comparisons require successful reference execution now. The 64-step
production greedy stdout remains byte-identical to the committed fixture,
SHA-256 `32680de023a55d9eda57ec35c0a134eac7907285edf9b83827a946e2afaadfb5`.
All previous operation-identical, pinned-reference and double-oracle checks pass;
no numerical implementation change was introduced by these corrections.

### Reproduction

Run consecutively in a WSL Ubuntu shell, from the repository root, with the existing
local model/reference and installed tools:

```bash
python3 reviews/m03r2_validate.py
python3 reviews/m03r2_probes.py
python3 reviews/m03r2_leak_control.py
python3 reviews/m03r2_check_report.py
```

The first creates a fresh temporary clone and writes its path to the evidence log;
subsequent scripts use that path. Rerunning replaces the corresponding review logs.
If temporary files have been removed, recreate them with the validation launcher
before running dependent probes. An optional `--hold` attempt met closed stdin
after all build/test checks completed; it did not keep this noninteractive session
open. The launcher now catches that EOF for future runs. The session note below
distinguishes this review-tool lifecycle error from the successful test results.

### Mutation method

The independent audit imports all **73 unchanged mutation tuples** from the exact
candidate's `tools/mutation_test.py`. It builds each mutant and stops after a relevant
existing harness detects it. Main/generation cases use seven CLI controls checked
first on the healthy candidate, with strict successful references. The four new
clock mutants run the new generation harness. All four were killed by `gen`.

No production test was weakened or edited. Build/setup failures and unexpected
timeouts do not count as detections. The removed-O_NONBLOCK mutant's known FIFO
hang is deliberately bounded at 45 seconds; other detections are failed assertions,
wrong output/status, or a planted mutant fault. Four independent workers are used.
The log lists one detection for each registered mutant and ends with
`INDEPENDENT_MUTATION_AUDIT=73/73`.

This staged audit follows the valid faster method discussed in the responses. The
canonical all-suites-per-mutant two-hour command was not run in this round, and no
claim is made to have reproduced its full per-suite coverage matrix. The separate
leak negative control below is not included in the 73 registered-mutant count.

## Disposition of round-1 findings

### M03-01 — Medium, previously blocking: resolved

**Locations:** `src/asm/generate.s:113`–145; seed function at
`src/asm/sampler.s:316`–340; CLI call/status check at `src/asm/main.s:184`–188.

The generator now checks each clock return before consuming the timestamp. Start
failure changes the state to 2, distinct from 0/not-started and 1/active, so no later
step retries it. End failure bypasses timestamp arithmetic. The timespec storage
is also initialized. Both multi-position timing failures print the documented errno
warning, preserve generated stdout and return `LLM_OK`. A one-position run reports
neither a rate nor a timing warning, as explicitly tested and accepted.

The new `llm_clock_seed` checks CLOCK_REALTIME, records errno on failure and leaves
the output seed untouched. Main routes `LLM_E_CLOCK` to runtime exit 1. A **nonzero**
explicit `-s` bypasses the seed read; `-s 0` still requests the documented default.
Diagnostic monotonic reads remain independent of the seed choice. The error-table
size assertion at `src/asm/main.s:402` guards the expanded message table.

Independent probes link the original assembly objects with controlled syscall
wrappers. Untouched and garbage-on-failure start/end timestamps no longer produce
a bogus rate. Failed start reads make one call only. A fixed interval from 10.9 s
to 12.1 s correctly prints `0.833333` for one timed position; a zero interval is
not divided. Seed truncation/zero cases, failed untouched and garbage-written seed
reads, and seed-output preservation pass ABI checks.

Actual allocation/release events were checked separately from text stability.
Timing-failure and repeated paths release their prompt mapping with matching
address/length. Stdout failure releases its prompt mapping and reports `LLM_E_WRITE`
with errno; failed prompt allocation returns `LLM_E_NOMEM` without attempting to
unmap an allocation that never succeeded.

Development-only CLI links containing a clock wrapper verify the complete assembly
entry-point route: failed default seed gives exit 1, empty stdout and the exact
errno=5 diagnostic. Explicit seed 42 still generates normally. A failed monotonic
read gives the warning and successful generation with unchanged stdout. The
production binary and its objects remain untouched.

### M03-02 — Medium, previously blocking: resolved

**Locations:** `tests/cli/run_cli_tests.sh:76`–89, synthetic callers at lines 188–191,
and committed negative controls at lines 195–209.

All reference-generation comparisons now use the status-checking helper. A nonzero
reference status fails the case before byte comparison, and reference stderr is
preserved for diagnosis. Synthetic GQA/MQA use the same path. The top-k baseline
also checks the production run instead of silently accepting a failed one.

The independent replay compiles pinned run.c with a wrapper that returns 42 after
successful generation. Its stdout is verified identical to the healthy reference;
their actual exit statuses are 0 and 42. The current helper accepts the healthy
case and records exactly one failure for exit 42. Additional independent substitutions
for a signal, timeout, empty failure and partial-output failure are each rejected.
These run the actual helper body extracted from the candidate, not a reimplemented
comparison. The committed five controls also pass in the full 101-case CLI suite.

### M03-03 — Low: resolved

`PLAN.md:286` and `ARCHITECTURE.md:468` now accurately describe rejection of an
over-context prompt as a policy choice. Pinned run.c sizes its prompt-token buffer
from `strlen+3` and stops its generate loop at clamped steps; the former blanket
buffer-overrun claim has been removed. No production change was required.

## New finding

### M03-04 — Low, nonblocking: repeated output is not a leak test

**Locations:** `tests/harness/gen_test.c:167`–170 and
`reviews/milestone-03-responses.md:65`.

The test comment claims the repeated failing runs demonstrate no address-space
growth. The response infers arena release from identical repeated output. The
assertion actually compares output; it measures neither mappings nor address space.

**Reproduction:** `python3 reviews/m03r2_leak_control.py` makes a temporary copy of
`generate.s`, replacing only the `llm_arena_free` call at line 189 with a NOP.
The unchanged committed generation harness still passes **104/104**. The independent
mapping-ownership checker rejects that same planted leak: **29 failed ownership
assertions**, exit 1, with `maps=1, unmaps=0`. These failures are the expected negative
control, not failures of the actual candidate.

The actual candidate passes all 97 independent checks, including the ownership
checks, and its cleanup branch was inspected. **No production leak is reported.**
This gap does not block approval: the required clock behavior and actual cleanup
have independent evidence, and the 73 selected registered mutants are all detected.

**Recommended improvement:** describe the existing repeat test as functional
stability, or add map/unmap ownership counters and retain this leak control in the
committed harness. Avoid claiming memory release from output equality alone.

## ABI, safety, architecture and limitations

The new seed helper uses a 48-byte frame, preserves x19 and the frame/return registers,
and leaves required FP callee-saved state untouched. Generation retains its 208-byte
aligned frame; the initialized timespecs and new state/errno slots fit within it
without overlapping the arena or register-save area. Static inspection, committed
ABI probes and 38 independent ABI-checked calls found no new violation.

The changes introduce no new tensor/index arithmetic or memory ownership scheme.
Tokenizer ids/lengths, bounded merge scratch space, state sizing, model/mapper
cleanup and numerical contracts retain their earlier inspection and pass regression
tests. The new failure branches keep valid status/errno ownership and converge on
the existing prompt-arena release. No verified new overflow, out-of-bounds access,
resource leak or unsupported instruction was found in the actual candidate within
its documented valid model/state/API contracts.

Physical Raspberry Pi validation, native performance/RSS, cache behavior, bandwidth
and thermals remain pending. QEMU timing is not a board measurement. Repeatable
executable bytes are demonstrated with this toolchain, not across versions. Finite
corpora, fault scenarios and selected mutations are not exhaustive proofs. Model
weight finiteness, arbitrary forged API pointers and general SIGPIPE policy are not
new guarantees. M4 hardening, chat mode, NEON and detailed benchmarking remain outside
this milestone. Ordinary successful and injected-failure observations are explicitly
distinguished; no naturally occurring clock failure is claimed.
The temporary workspace was no longer present at final artifact checking; no cause
for its removal is asserted. Git cleanliness, binary hashing and byte equality were
checked during the completed run. Saved logs, hashes and scripts remain available;
the final artifact check cannot re-open the former binaries or per-mutant files.

## Saved artifacts

- [Validation launcher](m03r2_validate.py) and [full baseline/build evidence](m03r2-candidate-evidence.txt).
- [Independent fault/cleanup/oracle probes](m03r2_probes.py) and [results](m03r2-probe-evidence.txt).
- [Mutation driver](m03r2_mutation_audit.py) and [73-mutant results](m03r2-mutation-evidence.txt).
- [Additional leak control](m03r2_leak_control.py) and [negative-control evidence](m03r2-leak-control-evidence.txt).
- [Artifact checker](m03r2_check_report.py) and [validation result](m03r2-report-validation.txt).
- [Optional session-hold and temporary-workspace note](m03r2-session-note.txt).
- [Study guide](../../ARM64-LLM-Study/03-Tokenizer-Sampling-and-Generation.md), outside the repository.

**Final verdict: APPROVED** for Milestone 3 at
`d20f00ff9004a04062a77e77e479ea584bfe189f`. All required acceptance criteria are
satisfied for this functional scalar baseline. M03-04 is a nonblocking test/documentation
improvement. This approval does not authorize Codex to publish and does not claim
physical board validation.
