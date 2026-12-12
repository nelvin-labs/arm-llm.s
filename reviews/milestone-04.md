# Milestone 4 — Syscalls and error-handling hardening

**Verdict: APPROVED. Round 2.**

Both round-1 findings are resolved. The complete clean suite, independent boundary
probes and all 91 registered mutations pass review. No blocking correction remains.

- Reviewed Git commit: `3a5e8c8cc2dfdebafbd9677e6154d20ace946e53` (`3a5e8c8`).
- Review date: 2026-11-30, UTC+10.
- Request: [milestone-04-review-request.md](milestone-04-review-request.md).
- Implementation responses: [milestone-04-responses.md](milestone-04-responses.md).
- [Round-1 report](milestone-04-round-1.md), archived byte for byte from the report
  committed with this candidate, preserves the REVISE verdict at `19af304`.

## Scope and environment

Reviewed AGENTS, CLAUDE, PLAN, PROGRESS, ARCHITECTURE, README, Makefile, Git history,
the request/responses, the round-1 report and the correction diff from `19af304`.
Production changes are the added mask syscall wrapper/constants and the initializer's
SIGBUS-unblocking step. Inspected the revised signal tests, watchdog, five new
mutations and documentation. Unchanged numerical, loading, generation, output and
ownership behavior retains the round-1 inspection, with the full regression suite
rerun on this exact SHA. Relevant pinned run.c generation/reference paths were also
consulted; this is not a new exhaustive line-by-line review of all unchanged code.

The source working tree initially was clean at the requested SHA. Builds ran in a
local offline clone at `/tmp/arm-llm-m04r2-review-64tkahnw/checkout`, Ubuntu 24.04.3
LTS / WSL2, kernel `6.6.87.2-microsoft-standard-WSL2`. Tools: GNU binutils 2.42,
AArch64 GCC 13.3.0, QEMU AArch64 8.2.2, `-cpu cortex-a53`.

The reference was locally cloned and detached at
`350e04fe35433e6d2941dce5a1f53308f87058eb`; C is compiled from the pinned Git blob.
The model was checksum-verified before copying: SHA-256
`cd590644d963867a2b6e5a1107f51fad663c41d79c149fbecbbb1f95fa81f49a`.
No network was used for builds/tests. Public primary documentation was consulted
separately for ABI/OS explanations in the study material.

Reviewer changes are the canonical report, its archive and new round-2 files under
`reviews/`, plus companion study material outside the repository as directed by
AGENTS. Production, existing tests, project instructions, responses, engineering
docs and other milestone verdicts were preserved. AGENTS already contains the
reviewer duties. No commit, push, publication or Git configuration/history change
was made. Native Windows Git checks the shared Windows checkout; Linux Git checks
the isolated Linux clone, avoiding the known reference-checkout CRLF mismatch.

## Commands and actual results

[m04r2_validate.py](m04r2_validate.py) created the exact-commit temporary clone and
ran these commands sequentially, checking every exit status:

```bash
make clean
make test
make debug
aarch64-linux-gnu-readelf -h -lW -d build/arm-llm
aarch64-linux-gnu-nm -u build/arm-llm
make BUILD=build/repro build
```

Each exited zero. Separate checked clean/test calls have the same failure-stop
behavior as `make clean && make test`, without cleaning the user's build directory.
[Primary evidence](m04r2-candidate-evidence.txt) records the commands and output.

| Check | Independently observed result |
| --- | --- |
| Smoke / M0 gate | Pass / 20 passed, 0 failed |
| Reference fixture | Pinned inputs verified; greedy stdout unchanged |
| ISA self-test / production scan | 27 forbidden forms and 9 defective executables rejected; production passes |
| Unit | 766 passed, 0 failed; 200,553 ABI-checked calls |
| Fault injection | 48 passed, 0 failed |
| Numerical kernels / forward | 431 passed, 0 failed; 208 ABI-checked calls |
| Tokenizer / sampler | 78 passed, 0 failed; 1,381 ABI-checked calls |
| Generation / clock | 104 passed, 0 failed |
| Ownership / signal policy | 289 passed, 0 failed |
| CLI | 105 passed, 0 failed |
| Touched peak RSS | 72,148 KiB, approximately 70.5 MiB including QEMU |
| Generation RSS, 32 tokens | 69,436 KiB, approximately 67.8 MiB including QEMU |
| RSS gate | Both workloads below 131,072 KiB (128 MiB) |
| Debug / second production build | Pass / byte-identical rebuild |
| Independent extra probes | Original mask regression fixed; 18 additional policy cases pass; syscall/pipe/CLI controls pass |
| Registered mutations | 91/91 detected; no setup/build failures or unexpected timeouts |

The unchanged numerical suite again compares the forward pass with pinned C and
separate oracles. stories15M logits/KV are bit-identical to the operation-matched
reference at 64/64 tested positions, with no argmax mismatch against run.c. Greedy
stdout matches SHA-256
`32680de023a55d9eda57ec35c0a134eac7907285edf9b83827a946e2afaadfb5`.
Tokenizer/sampler differential tests and the 200,000-header randomized oracle also
pass. No previous-milestone regression was observed in the complete normal suite.

Production binary: **209,760 bytes**, SHA-256
`d68a983d702f61bc342a12ddf0f6e3292750728b089aa0b2c24ed0b952040c27`.
The recorded GNU `ld` command links exactly 18 assembly objects with `-static
-z separate-code -z noexecstack` and no libraries. ELF has no interpreter/dynamic
section; `nm -u` produces no undefined symbols. Code is `R E`, constants `R`, data
and stack `RW`; load alignment is 64 KiB. Together with the source/build inspection,
these verify assembly-only production and no runtime-library dependency. Test-only
C probes and the deliberately substituted CLI executable are separate artifacts;
they are not the production binary.

## Round-1 findings and corrections

| Finding | Original severity | Round-2 result |
| --- | --- | --- |
| M04-01: inherited blocked SIGBUS defeats initialization | Medium | Resolved |
| M04-02: other dispositions described as reset to defaults | Low | Resolved |

**M04-01.** `src/asm/signal.s:46–53` now invokes
`rt_sigprocmask(SIG_UNBLOCK, {SIGBUS}, NULL, 8)` after both dispositions have been
installed. The new wrapper is `src/asm/sys.s:27`, with constants in
`src/asm/include/defs.inc:14,36`. The mask is `1 << (7 - 1)`, i.e. `0x40`; it clears
only the SIGBUS bit. Errors take `signal.s:56–59`, preserving positive errno and
returning status 26. The syscall is documented at `ARCHITECTURE.md:514`.

The 48-byte stack frame is unchanged and remains 16-byte aligned. Reusing bytes
16–23 of the completed action area for the 8-byte set does not overlap the saved
frame/link registers or retain a pointer to unfinished kernel work. The initializer
preserves the required registers; direct syscall argument/alignment probes and
AAPCS64 canaries pass. The handler remains a never-returning raw write/exit path.

The original independent [m04_signal_probe.c](m04_signal_probe.c), unchanged, now
reports:

```text
blocked-before-init: init=OK SIGBUS-blocked-after-init=0 ABI=preserved
blocked-before-init: exit=1 signal=0 watchdog-timeout=0 exact-diagnostic=1
BLOCKED_SIGBUS_POLICY_VIOLATION=0
```

The normal/no-policy/unblock controls still behave as expected. The committed
`tests/harness/own_test.c:366–397,444–460` also checks inherited state and each of
three syscall failures. Its child watchdog (`own_test.c:308–338`) turns the known
blocked-fault hang into a failed wait-status assertion and reaps the child. It does
not count that signal as successful handling. Five added mutants target this fix.

**M04-02.** `src/asm/signal.s:13–15`, `ARCHITECTURE.md:530` and `PLAN.md:392,481–482`
now describe the inherited dispositions/masks. Keeping unrelated state is a sound
contract for a program launched by a shell/job runner. The committed inherited-state
case and independent probes confirm SIGINT ignored before initialization stays
ignored afterwards. Resetting unrelated signals is neither implemented nor required.

There are **no new critical, high, medium or low findings requiring correction**.
No new memory-safety, overflow, resource-ownership or numerical defect was verified
in the changed paths. Recommended blocking corrections from round 1 are satisfied;
the remaining limitations below are not newly discovered acceptance failures.

## Independent adversarial evidence and reproduction

[m04r2_run_extra.py](m04r2_run_extra.py) builds and runs the original three round-1
probes against the unchanged candidate objects, plus
[m04r2_policy_probe.c](m04r2_policy_probe.c) and a test-only
[startup syscall-failure substitution](m04r2_cli_fault.c).
[Adversarial evidence](m04r2-adversarial-evidence.txt) contains full commands/results.

The new policy probe has 18 child cases:

- Five masks, each initialized twice: empty, SIGBUS, SIGBUS+SIGUSR1,
  SIGBUS+signal 49, and all requested bits. It compares the actual kernel-accepted
  mask before initialization with the result, requiring exactly `before & ~0x40`.
  The high-bit control proves setup took effect:
  `0001000000000040 -> 0001000000000000`.
- An already pending, blocked SIGBUS is delivered to the installed handler upon
  unblocking, giving the exact diagnostic and exit 1. This checks installation order.
- Twelve syscall failures: four injected errnos (13, 1, 22, 12) at each of the three
  policy calls. Every case checks status/errno, stopping at the failed call, raw
  arguments, stack alignment and callee-saved registers.

All 18 pass. The all-bits test uses the mask actually accepted by the emulator;
it does not claim that QEMU exposes every native realtime signal unchanged.
The original syscall probe's three cases pass, and a real full nonblocking pipe
whose reader disconnects during the wait returns `-EPIPE` after one EAGAIN and one
`ppoll(POLLERR)`, without a spin. The test-only CLI substitution makes
`rt_sigprocmask` return `-EPERM`; startup exits 1 before model loading, stdout empty,
with exactly `arm-llm: error: cannot install the signal policy (errno=1)`.

To reproduce in WSL from the source root:

```bash
python3 reviews/m04r2_validate.py --hold
# Second WSL shell; once the temporary production objects exist:
tree="$(sed -n 's/^M04R2_WORKSPACE=//p' reviews/m04r2-candidate-evidence.txt)/checkout"
python3 reviews/m04r2_run_extra.py "$tree"
```

The first command uses local Git/model data and runs the clean suite, static checks,
rebuild comparison and staged mutations. The second uses its temporary checkout.
Signal-state changes and truncation are confined to child processes/private fixtures;
stuck children have bounded watchdogs. There is no dependency on Raspberry Pi access.

### Mutation audit

[Staged audit driver](m04r2_mutation_audit.py) and
[mutation log](m04r2-mutation-evidence.txt) record this round's independent run.
The final result is **91/91 detected**. As in round 1, it imports the exact candidate tuples,
uses four workers, builds every mutant separately and stops at its first meaningful
detection. Healthy candidate CLI controls and strict successful pinned-reference
subprocesses are checked first. Setup/build failures and unexpected timeouts cannot
count as detections. This is not the canonical every-suite-on-every-mutant schedule.

Only mutant 13 uses its expected FIFO-open timeout. All five new policy mutants
(87–91) fail ownership-harness assertions with exit 1; the committed child watchdog
catches blocked-SIGBUS cases inside the harness, rather than the suite timing out.
[New-mutant assertion output](m04r2-new-mutant-assertions.txt) preserves those exact
diagnostics. The final candidate clone remains Git-clean. The
[artifact check](m04r2-artifact-check.txt) verifies evidence completion, 91 unique
detections, assertion output, report/archive consistency and the unchanged binary.

## Remaining limitations and verdict

Physical Raspberry Pi 3 Model A+ validation, native peak RSS, performance, thermal
and throttle behavior remain pending. QEMU tests validate functional behavior only.
A blocked synchronous fault has undefined behavior; the fixed policy avoids leaving
SIGBUS blocked rather than assuming a native outcome from the former QEMU hang.
Signal-mask inheritance and that caveat are described in the
[Linux signal-mask documentation](https://man7.org/linux/man-pages/man2/sigprocmask.2.html).

Output waits can block indefinitely behind a reader that never drains; this milestone
adds no timeout/cancellation contract. A fatal handler's single diagnostic write is
best effort with broken/full stderr. Ownership tests track exact release requests
and do not establish successful kernel cleanup when cleanup errors are ignored;
they reconstruct API ownership rather than tracing every `_start` instruction.
Randomized tests and registered mutants do not prove absence of other defects.

**Final verdict: APPROVED.** All required Milestone 4 acceptance criteria are satisfied
for this exact candidate in the specified WSL2/QEMU environment. No required
correction remains for Claude. The separate physical-board obligations remain pending.
