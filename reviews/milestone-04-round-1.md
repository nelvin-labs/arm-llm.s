# Milestone 4 — Syscalls and error-handling hardening

**Verdict: REVISE. Round 1.**

- Reviewed commit: `19af304b0d1f2551326dd5161e74c87362cd4eac` (`19af304`).
- Review date: 2026-11-30, UTC+10.
- Request: [milestone-04-review-request.md](milestone-04-review-request.md).

The complete clean test suite passes independently, and the production executable
rebuilds byte for byte. One medium finding blocks approval: successful signal
initialization leaves an inherited blocked SIGBUS blocked, defeating the new
truncated-mapping failure policy. A separate low finding concerns the documented
policy for other inherited signals. No critical or high finding was identified.

## Scope and environment

Read AGENTS.md, CLAUDE.md, PLAN.md, PROGRESS.md, ARCHITECTURE.md, README.md,
Makefile, the request, Git history, previous review conclusions, the candidate diff
from `8c84803`, relevant production/test code, and the pinned llama2.c reference.
Inspection concentrated on `signal.s`, `io.s`, syscall wrappers, startup/diagnostic
routing, new ownership instrumentation, failure sweeps, mutations and the revised
nonblocking-pipe test contract. Unchanged numerical/model/tokenizer/sampler modules
were covered by the complete regression suite rather than a fresh full line-by-line
audit of those previously reviewed implementations.

The source working tree initially was clean at the requested SHA. All assembly,
compilation and execution took place in an offline local clone at
`/tmp/arm-llm-m04-review-arwlj9us/checkout`, under Ubuntu 24.04.3 LTS / WSL2,
Linux `6.6.87.2-microsoft-standard-WSL2`. Tools: GNU binutils 2.42, AArch64 GCC
13.3.0 and QEMU AArch64 8.2.2, always `-cpu cortex-a53`.

The reference was locally cloned and detached at
`350e04fe35433e6d2941dce5a1f53308f87058eb`; reference C is extracted from that
pinned Git blob. The existing stories15M model was checksum-verified before copying:
`cd590644d963867a2b6e5a1107f51fad663c41d79c149fbecbbb1f95fa81f49a`.
No network was needed for builds/tests; authoritative online documentation was
consulted separately for hardware specifications and signal inheritance semantics.

Reviewer changes are confined to new files under `reviews/`. Production sources,
committed tests, project instructions, previous verdicts and implementation docs
were preserved. No commit, push, publication or Git configuration/history change
was made. AGENTS.md already contains the requested persistent reviewer duties;
no instruction update was needed. The study guide is deferred pending approval.

The first artifact-check attempt used Linux Git on the shared Windows checkout and
reported the reference submodule dirty because of its existing 21 CRLF-converted
files. The check was corrected to use native Windows Git for that checkout; no
repository files or Git settings were changed. The independent Linux clone remains
clean, and all reference comparisons use the pinned Git blob, so these host line
endings do not affect the build/test evidence.

## Commands and actual results

[m04_validate.py](m04_validate.py) created the exact-commit local clone and ran:

```bash
make clean
make test
make debug
aarch64-linux-gnu-readelf -h -lW -d build/arm-llm
aarch64-linux-gnu-nm -u build/arm-llm
make BUILD=build/repro build
```

Each command exited zero. The separately checked clean/test commands stop on failure
and implement the requested `make clean && make test` sequence entirely in `/tmp`.
[Primary evidence](m04-candidate-evidence.txt) records the actual commands and output.

| Check | Independently observed result |
| --- | --- |
| Smoke / M0 gate | Pass / 20 passed, 0 failed |
| Reference fixture | Pinned inputs verified; greedy stdout SHA-256 `32680de023a55d9eda57ec35c0a134eac7907285edf9b83827a946e2afaadfb5` unchanged |
| ISA scanner self-test / production scan | 27 forbidden forms and 9 defective executables rejected; production passes |
| Unit | 766 passed, 0 failed; 200,553 ABI-checked calls |
| Fault injection | 48 passed, 0 failed |
| Numerical kernels / forward pass | 431 passed, 0 failed; 208 ABI-checked calls |
| Tokenizer / sampler | 78 passed, 0 failed; 1,381 ABI-checked calls |
| Generation / clock | 104 passed, 0 failed |
| Ownership / failure sweep / signals | 283 passed, 0 failed |
| CLI | 105 passed, 0 failed |
| Touched peak RSS | 72,148 KiB, approximately 70.5 MiB including QEMU |
| Generation RSS, 32 tokens | 69,432 KiB, approximately 67.8 MiB including QEMU |
| New RSS threshold | Both measured workloads pass the `< 131,072 KiB` gate |
| Debug build / second production build | Pass / byte-identical binary |
| Independent registered-mutation audit | 86/86 detected; no setup/build failures or unexpected timeouts |
| Independent additional probes | Signal-mask failure reproduced; 3 syscall-boundary cases and delayed-reader-disconnect control pass |

The numerical suite compared the unchanged kernels/forward pass with the pinned
C reference and separate oracles. stories15M logits and KV values were bit-identical
to the operation-matched reference at 64/64 tested positions, with no argmax mismatch
against run.c; the 64-step greedy fixture matched exactly. Tokenizer/sampler
differential and randomized-header checks also passed.

Production ELF SHA-256:
`a568834775c50c26b12d92876f46a6b374b3b9329a1b521a5cf0d499b42416e5`;
size **208,824 bytes**. The logged link command uses GNU `ld` directly with exactly
the 18 assembly objects, `-static -z separate-code -z noexecstack`, and no libraries.
`readelf` reports no dynamic section or interpreter; `nm -u` prints no undefined
symbols. The load segments separate code (`R E`), constants (`R`) and data (`RW`);
the stack is `RW`. Their alignment is 64 KiB. These checks support assembly-only,
static production linkage and the configured A53 instruction restriction.

### Registered mutations

The launcher subsequently executed [m04_mutation_audit.py](m04_mutation_audit.py),
using all **86 exact mutation tuples** imported from the candidate's unchanged
`tools/mutation_test.py`. [Mutation evidence](m04-mutation-evidence.txt) records
86/86 detected and its completion marker. Each mutant was built in its own WSL
temporary directory. The audit used four workers and stopped after the first
meaningful detection by an appropriate existing harness or a targeted CLI control.
Each targeted CLI control was first checked on the healthy candidate, and fresh
pinned-reference subprocesses were required to exit zero.

Build/setup failures and unexpected timeouts were excluded from detection. Mutant
13 alone produced its intended FIFO-open hang. All 13 new M4 mutants were detected;
78 and 79 failed fault-harness assertions with status 1, without a timeout. The six
ownership mutants (81–86) failed the new ownership harness, including the original
M03-04 prompt-arena leak. This supplies direct sensitivity evidence for the new
ownership coverage.

This is an independent staged audit, **not** a claim to have rerun the canonical
script's every-suite-on-every-mutant schedule. The complete unmodified `make test`
suite passed before mutation testing. The final temporary candidate Git status was
clean. [Artifact checks](m04-artifact-check.txt) verify evidence markers, all 86
unique mutation results, the unchanged candidate/binary, reviewer-script syntax and
the report's local links.

### Independent adversarial controls

[m04_run_extra.py](m04_run_extra.py) builds three dev-only C probes against the
candidate's unchanged production objects and ABI probe. All artifacts stay in the
temporary workspace. [Adversarial evidence](m04-adversarial-evidence.txt) records
the full compiler/QEMU commands and actual outcomes.

- [Signal-mask probe](m04_signal_probe.c): no policy gives SIGBUS termination;
  normal policy gives the exact message and exit 1; a blocked-before-init SIGBUS
  remains blocked and the child requires the five-second watchdog; explicitly
  unblocking after initialization restores the exact message and exit 1.
- [Syscall-boundary probe](m04_syscall_probe.c): healthy initialization and failure
  of either the first or second `rt_sigaction` pass. Failures return `LLM_E_SIGNAL`
  (26) and errno 13. The argument/layout/alignment-error count and ABI mask are zero.
  An intentionally inherited ignored SIGINT remains ignored in all three cases.
- [Poll probe](m04_poll_probe.c): fills a real nonblocking pipe, then closes the
  reader after a delay while the writer is waiting. The exact production helper
  returns `-32`, after two writes, one EAGAIN and one `ppoll`; `revents=0x8`
  (`POLLERR`). Arguments, stack alignment and ABI checks pass. It does not spin on
  this disconnect path.

The signal-mask executable deliberately returns 1 to identify the reproduced defect;
the Python runner checks that expected failure and returns zero after all controls
complete. That runner's zero exit does **not** mean the candidate has no defect.

## Findings

### M04-01 — MEDIUM — Inherited blocked SIGBUS defeats successful initialization

**Verified defect; required correction.** Locations: `src/asm/signal.s:21–42`
(installs dispositions and returns success without changing the thread mask),
`src/asm/main.s:35–36` (startup relies on that result), and
`tests/harness/own_test.c:348–361` (truncation controls only exercise an unblocked
SIGBUS). The published guarantee is in `PLAN.md:411` onward and
`ARCHITECTURE.md:528,536`.

Installing a handler changes a signal's disposition; it does not unblock that signal.
A launcher may pass a blocked SIGBUS through exec. Signal masks survive both fork
and exec; fault-generated SIGBUS while blocked has undefined behavior. Therefore
the engine must establish its own unblocked SIGBUS before relying on that handler.
This is supported by the [Linux sigprocmask documentation](https://man7.org/linux/man-pages/man2/sigprocmask.2.html).

The isolated AArch64 probe blocks SIGBUS before calling the exact initializer, then
maps a four-page regular file through the actual loader, truncates it to zero and
reads the third mapped page. It observes:

```text
normal-policy: init=OK SIGBUS-blocked-after-init=0 ABI=preserved
normal-policy: exit=1 signal=0 watchdog-timeout=0 exact-diagnostic=1
blocked-before-init: init=OK SIGBUS-blocked-after-init=1 ABI=preserved
blocked-before-init: exit=-1 signal=9 watchdog-timeout=1 exact-diagnostic=0 stderr=<empty>
unblock-after-init: init=OK SIGBUS-blocked-after-init=1 ABI=preserved
unblock-after-init: exit=1 signal=0 watchdog-timeout=0 exact-diagnostic=1
```

Signal 9 is sent by the test watchdog after the child fails to finish; it is **not**
the natural fault result. The hang is a personally observed QEMU outcome. This
report does not predict a native Linux/Pi hang from an operation whose blocked-fault
behavior is undefined. The verified portable problem is entering that operation
with SIGBUS still blocked despite a successful initialization result.

**Reproduction in WSL**, from the repository root:

```bash
python3 reviews/m04_validate.py --hold
# In a second WSL shell while the first remains alive:
tree="$(sed -n 's/^M04_WORKSPACE=//p' reviews/m04-candidate-evidence.txt)/checkout"
python3 reviews/m04_run_extra.py "$tree"
cat reviews/m04-adversarial-evidence.txt
```

The first command performs the full offline validation/mutation audit before holding
the session; the second probe can run once that checkout's production objects exist.
Each child and fixture has a bounded lifetime in the final reproduction; the parent
watchdog kills and reaps a stuck child. Signal-mask changes are confined to children.

**Recommended correction:** after installing the SIGBUS handler, unblock SIGBUS with
the AArch64 `rt_sigprocmask(SIG_UNBLOCK, ...)` syscall, preserving unrelated mask
bits. Check syscall failure and route it through `LLM_E_SIGNAL`/errno. Add committed
controls that start with SIGBUS blocked, verify initialization unblocks it, preserve
an unrelated blocked signal, and reproduce the exact truncated-file message/exit 1.
Retain the normal/no-policy controls; add a mutant for omission of the unblocking
step. Update the syscall inventory and status description for the additional syscall.

### M04-02 — LOW — Other signals are inherited, rather than reset to default

**Verified documentation mismatch; nonblocking by itself.** Locations:
`ARCHITECTURE.md:529` says all other signals use their defaults and SIGINT/SIGTERM
terminate as usual; `src/asm/signal.s:9–10` makes the same default-action claim.
The implementation only touches SIGPIPE and SIGBUS.

The independent syscall probe sets SIGINT to `SIG_IGN` before initialization and
queries it afterwards. All three cases print `SIGINT-still-ignored=1`. Ignored
dispositions can survive exec, so this also matters to executables launched by
shells or other parents with an inherited ignore policy. See the
[Linux signal documentation](https://www.man7.org/linux/man-pages/man7/signal.7.html).

**Reproduce:** use the same extra-probe command above; inspect its three
`rt_sigaction fail-at=...` lines. No signal is sent to the host or shell.

**Recommended correction:** describe the other dispositions/masks as preserved from
the launching environment, subject to exec semantics. If default-resetting is
actually desired, specify and test that behavior explicitly. Resetting every other
signal is not required to correct M04-01.

## Design and acceptance assessment

The plan's separation of raw syscalls, output policy, signal policy and ownership
tests is sound. Waiting on EAGAIN is a deliberate blocking-output contract, so the
old `-EAGAIN` expectation legitimately changes: the revised unit case validates every
byte through a 4 KiB pipe, and the fault suite adds scripted partial/EINTR combinations
plus an actual delayed drain. This does not weaken the previous partial-write check.

`llm_write_all` uses a 48-byte aligned frame: saved x21 occupies bytes 32–39 and its
8-byte pollfd occupies bytes 40–47, with no overlap. It restores x19–x21 and x29/x30.
The signal initializer's 48-byte frame contains the 32-byte kernel action at byte 16.
The handler/flags/restorer/mask layout matches the installed AArch64 UAPI headers;
real disposition queries and independent syscall-argument checks confirm it under
QEMU. The never-returning fatal handler uses only raw write and exit_group; no
runtime library, allocator or unsafe formatting is called from the handler.

The errno bitmask contains the seven specified syscall-derived statuses. No numerical
algorithm or untrusted tensor-size arithmetic changed. Full malformed-input and
numerical regression suites passed. No new memory-safety or integer-overflow defect
was verified in the changed paths.

The ownership wrappers intercept all current production mmap/munmap/openat/close
calls, whose normal call sites use `sys_*`. Exact address/length and fd matching is
meaningful at the tested capacities. The sweep reaches all five stages with each
of six mmaps and two opens failed in turn. This addresses the previously missing
ownership evidence from M03-04. The table records release requests rather than
proving the kernel succeeded when cleanup errors are deliberately ignored; it is
also an API-level reconstruction of the pipeline, rather than a tracing of `_start`.

The hardware correction is coherent: official Raspberry Pi documentation lists the
3A+ as BCM2837B0, 512 MB, quad-core Cortex-A53 at 1.4 GHz. The conservative A53
assembly/instruction policy remains applicable. Completed functional QEMU results
did not depend on a board clock or RAM capacity. The new 128 MiB gate passes this
candidate. [Official board specifications](https://www.raspberrypi.com/documentation/computers/sbcs.html).
The 3A+/3B+ default soft limit of 60 °C and reduction from 1.4 to 1.2 GHz are supported
by the [official configuration documentation](https://www.raspberrypi.com/documentation/computers/config_txt.html#overclocking-options).
Recording actual clock, temperature, throttling and memory split during future
native benchmarks is appropriate.

## Remaining limitations and final verdict

- Physical Raspberry Pi 3 Model A+ validation, native peak RSS, thermals and
  performance remain pending. QEMU timings and host RSS do not establish them.
- No verified busy loop was found in the tested EAGAIN/pipe paths. An indefinitely
  stalled reader can block indefinitely by design; no timeout/cancellation guarantee
  is provided. This is not a proof of progress for every exotic descriptor or external
  writer race.
- A fatal handler's single raw diagnostic write is best effort if stderr is closed,
  full/nonblocking or otherwise broken. The normal successful diagnostic control
  does not prove delivery under every stderr failure.
- Registered mutation detection measures sensitivity to those specific planted bugs;
  it does not prove complete correctness or cover the inherited-mask defect above.
- Production libraries and existing tests were not modified to resolve these findings.

**Final verdict: REVISE.** Correct M04-01 and add the inherited-mask regression before
approval. Correct the M04-02 wording in the same revision. Claude should record its
response in `reviews/milestone-04-responses.md` and request review of the corrected
candidate SHA; the existing passes do not override the demonstrated failure.
