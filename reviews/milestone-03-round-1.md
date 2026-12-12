# Milestone 3 — Tokenizer, sampling, generation and CLI

**Verdict: REVISE. Round 1.**

- Reviewed commit: `1a306b513556be181e9fd3973404c178abb8d65c`.
- Review date: 2026-11-29, UTC+10.
- Request: [milestone-03-review-request.md](milestone-03-review-request.md).
- Scope: implementation and plan review, independent build/test, numerical and
  tokenizer comparisons, malformed inputs, ABI/ISA/static-link checks, resource
  ownership, additional fault and negative-control tests, and M0–M2 regressions.

The production executable passes the milestone's fixed greedy-generation gate:
its stdout matches the committed 64-step reference fixture byte for byte. The
complete normal test suite also passes independently. Two medium findings block
approval: generation consumes failed clock-call outputs, and the CLI differential
gate accepts a failed reference process as a valid oracle. One low documentation
finding corrects an inaccurate claim about the reference's long-prompt behavior.
No critical or high defect was verified.

## Repository and environment

The starting working tree was clean at the requested SHA. Read AGENTS, CLAUDE,
PLAN, PROGRESS, ARCHITECTURE, README, Makefile, Git history/diff from `90954e4`,
new and changed assembly, test harnesses, CLI/mutation tooling, and relevant pinned
llama2.c tokenizer/sampler/generation/CLI code. The numerical core is unchanged
from the approved M2 baseline; its complete suite was rerun.

All builds used an offline local clone in Ubuntu WSL2:
`/tmp/arm-llm-m03-review-bdsoi2yf/checkout`. Reference commit:
`350e04fe35433e6d2941dce5a1f53308f87058eb`. The existing model was verified before
copying: SHA-256 `cd590644d963867a2b6e5a1107f51fad663c41d79c149fbecbbb1f95fa81f49a`.
Reference C compilation uses the pinned Git blob, unaffected by working-tree line
endings. Tools: binutils 2.42, AArch64 GCC 13.3.0, QEMU AArch64 8.2.2 with
`-cpu cortex-a53`.

Only new review artifacts under `reviews/` were written to the working repository.
Production sources, existing tests, instructions, project documentation and earlier
verdict files were not changed. No Git configuration/history changes, commit,
push, publication or network access occurred. No M3 study guide is issued before
approval; the existing study material is unchanged.

## Commands and actual results

The independent scripts retain compiler/QEMU invocations and temporary paths in
the linked logs. Baseline commands, executed sequentially with exit-status checks:

```bash
make clean
make test
make debug
aarch64-linux-gnu-readelf -h -lW -d build/arm-llm
aarch64-linux-gnu-nm -u build/arm-llm
make BUILD=build/repro build
```

All exited zero. Checked separate clean/test invocations have the same failure-stop
behavior as `make clean && make test`; they operated only inside the temporary clone.

| Check | Independently observed result |
| --- | --- |
| Smoke / M0 gate | Pass / 20 passed, 0 failed |
| Reference fixture | Pinned inputs verified; greedy output identical |
| ISA self-test | 27 forbidden forms and 9 single-defect executables rejected for the expected reason |
| Production ISA scan | Pass, allowed Cortex-A53 instructions throughout executable bytes |
| Unit | 766 passed, 0 failed; 200,553 ABI-checked calls |
| Fault injection | 39 passed, 0 failed |
| Numerical kernels/forward | 431 passed, 0 failed; 208 ABI-checked calls |
| Tokenizer/sampler | 78 passed, 0 failed; 1,381 ABI-checked calls |
| CLI | 94 passed, 0 failed |
| Touched RSS probe | 72,332 KiB, including QEMU overhead |
| Actual generation RSS, 32 tokens | 69,548 KiB, approximately 67.9 MiB; below 256 MiB gate |
| Debug / separate rebuild | Pass / byte-identical production binary |
| Additional boundary/sampler/decimal probes | 15,296 passed, 0 failed; 45 ABI-checked calls |
| Additional tokenizer fault checks | 29 passed, 0 failed |
| Direct generation ABI checks | 4 calls, no ABI violations, including simulated clock failures |
| Independent mutation audit | 69/69 detected; no setup/build failures or unexpected timeouts |

Production binary: 197,768 bytes; SHA-256
`f3d04192a7e96028c400660fbb71b05bca934b89f80ccfcae268eecb4dd2878a`.
It links the 17 handwritten assembly objects using direct GNU `as -mcpu=cortex-a53`
and `ld -static -z separate-code -z noexecstack`. ELF inspection shows AArch64 EXEC,
no interpreter or dynamic section, separate code/constant-data/writable mappings
and a non-executable GNU stack. `nm -u` printed nothing. C/libm and the fault wrappers
exist only in development executables.

### Numerical and tokenizer evidence

- Production-only greedy generation reproduces the committed fixture, SHA-256
  `32680de023a55d9eda57ec35c0a134eac7907285edf9b83827a946e2afaadfb5`.
  Normal CLI sampled-generation comparisons pass; their oracle-status handling has
  the separate M03-02 defect below.
- Vocabulary bytes/scores, 20,000 random lookups, 3,116 corpus/random encodings,
  decoding/printability on three vocabularies, and 48 synthetic 2/3/4-byte UTF-8
  encodings pass against pinned run.c. The 17-file tokenizer corpus has the expected
  statuses, including rejection of out-of-vocabulary byte fallbacks before merging.
- The committed sampler test checks 1,000,000 u32 draws and 10,000 f32 draws over
  five seeds; all agree bit for bit. Its 937 distributions, explicit CDF/top-p
  equality boundaries and eight full sampling configurations pass. Do not describe
  this as one million tested f32 draws. Full-pipeline C comparisons deliberately
  share assembly softmax; M2's independent math checks also remain necessary.
- Additional probes independently compare deterministic tie ordering and top-k on
  2,500 distributions; check NaN comparison behavior, a full-width 64-bit RNG seed,
  and 30,000 accepted decimal strings against `(float)strtod`. No mismatch occurred.
- Forty BOS/EOS/prompt combinations on max-token-length 1 and 65,535 fixtures use
  a guarded scratch buffer and output-capacity canary. No guard fault or canary
  overwrite occurred. These are boundary samples, not an exhaustive safety proof.
- Extra tokenizer faults check open/fstat/mapping/arena failures, EINTR retries,
  NUL/duplicate/trailing-data cleanup, full failure-state clearing and repeated free.
  All 29 assertions pass, including syscall stack alignment.

### Mutation orchestration and reproduction

The canonical command was initially started:

```bash
python3 tools/mutation_test.py . build/test/models /tmp/arm-llm-m03-review-bdsoi2yf/mutants
```

It repeats the full generation suite for every mutant even after another suite has
detected that mutant. The reviewer stopped that redundant run; its recorded return
is `-15`, not a candidate build/test failure. Its incomplete run is **not** counted
as a canonical 69/69 result. Only its verified descendants inside this review's
temporary mutant directory were terminated; see
[orchestration record](m03-mutation-orchestration.txt).

The independent replacement imports all **69 unchanged candidate mutation tuples**,
builds each mutant, runs relevant existing unmodified harnesses until detection,
and uses seven independently positive-checked CLI controls for main/generation
mutants. References for those controls must exit zero. Build/setup failures and
unexpected timeouts do not count as detections. The specific removed-O_NONBLOCK
mutant uses an expected FIFO-hang timeout. Four workers run inside separate scratch
directories; detection output was saved per mutant in that temporary workspace.
All 69 were detected. The removed-O_NONBLOCK unit test hung as expected and was
bounded at 45 seconds; other detections were assertion/output failures or a mutant
fault, not build failures. The temporary candidate checkout remained Git-clean.

The scripts now reproduce this review without the redundant canonical run:

```bash
# Run consecutively inside one WSL session, from the repository root.
# Requires the existing local model/reference/toolchain.
python3 reviews/m03_validate.py       # clean baseline, static/rebuild checks, staged mutations
python3 reviews/m03_probes.py         # guarded boundaries, sampling/decimal, clock failures, full oracle control
python3 reviews/m03_faults.py         # tokenizer allocation/mapping/cleanup faults
python3 reviews/m03_oracle_gate.py    # focused healthy/failed-reference control
python3 reviews/m03_check_report.py   # review artifact checks
```

During this session the staged audit was launched separately as
`python3 reviews/m03_mutation_audit.py`, after the baseline log had been completed
through reproducibility. The validation launcher was subsequently updated to use
that method by default. The saved primary log intentionally retains the initial
canonical command and its cancellation; it is not rewritten to imply completion.

## Findings

### M03-01 — Medium, blocking: failed timing calls are consumed as successful results

**Locations:** `src/asm/generate.s:105`–109 and `src/asm/generate.s:122`–131.
Related seed-time call: `src/asm/main.s:186`–193. Raw syscall contract:
`src/asm/sys.s:1`–3.

Both monotonic clock calls ignore their return values. The first unconditionally
marks timing started; the second immediately loads both timespecs and computes a
rate. Neither stack buffer is initialized by generation before the calls. If a
failed syscall leaves its output untouched, prior stack contents can be consumed.
Zero-filling alone would not make a failed timestamp valid.

**Reproduction:** `python3 reviews/m03_probes.py` links the exact production objects
into a development harness with `--wrap=sys_clock_gettime`. Modes 1, 2 and 3 return
`-EIO` on the first, second or both calls, respectively. Controlled invalid output
values are supplied to demonstrate consumption without printing arbitrary stack
contents. Every mode reports two clock calls, `generate_status=0` and no ABI failures.
When both calls fail, generation nevertheless prints `achieved tok/s: 1.000000`.
The first-call failure also produces a bogus rate; the second can silently omit it.

The ignored return/invalid-result consumption is dynamically verified. The possible
uninitialized stack read follows from the inspected stack layout when output is
left untouched; no memory-sanitizer result or naturally occurring WSL clock failure
is claimed. The ordinary successful-clock path passed.

**Required correction:** check both return codes before setting the started flag
or reading a timespec. Return a defined error with errno, or explicitly disable
timing on failure with a documented diagnostic policy. Do not report a rate from
invalid data. Apply an explicit failure policy to seed acquisition as well. Add
first/end-clock failure tests, including a stub that leaves output untouched, and
verify cleanup and ABI behavior. This addresses the new M3 use of failed outputs;
it does not require implementing every M4 hardening feature now.

### M03-02 — Medium, blocking: failed reference execution can pass differential CLI checks

**Locations:** `tests/cli/run_cli_tests.sh:71`–76, particularly `|| true` at line 75;
the unchecked synthetic reference calls at lines 159 and 161. The script uses
`set -uo pipefail`, without an explicit reference-status check on those paths.

`same_as_ref` discards reference stderr and suppresses every nonzero exit, including
timeout or signal-derived failures. It then treats the resulting bytes as trusted
expected output. The synthetic reference calls also continue after errors. Matching
output is insufficient evidence of a successful reference execution.

**Reproduction:** `python3 reviews/m03_oracle_gate.py` compiles pinned run.c with a
wrapper returning **42 after successful generation**. Healthy and failed-reference
stdout are verified identical. Their actual reference exits are 0 and 42. The
unchanged extracted helper reports `HELPER_PASS=1 HELPER_FAIL=0` in **both** cases.
The independent full-suite control in `m03_probes.py` likewise reports **94 passed,
0 failed** with its failed-reference wrapper.

This is a verified acceptance-tool defect. It does not establish that the reference
failed during the normal baseline run, or that current normal sampled outputs are
wrong. Independent strict reference controls and the fixed greedy fixture passed.

**Required correction:** check every reference execution for exit zero before
comparing any bytes. Preserve stderr for failure diagnostics. Treat timeout, signal
and arbitrary nonzero status as a failed case even when stdout matches. Add negative
controls for nonzero-after-correct-output and failed/partial reference execution;
keep the positive reference control. Do not merely change expected output or ignore
the problematic comparisons.

### M03-03 — Low, nonblocking: incorrect explanation of the reference's long-prompt behavior

**Locations:** `PLAN.md:286`, `ARCHITECTURE.md:467`–468,
`reviews/milestone-03-review-request.md:47`–48. Counterevidence is in pinned
`reference/llama2.c/run.c:735`, line 747, and its CLI step clamp at line 947.

The documents say a prompt longer than context would overrun run.c's buffers.
For its generate CLI, the prompt-token buffer is sized from `strlen(prompt)+3`;
the loop stops at `steps`, which the CLI clamps to `seq_len`. A longer prompt
therefore does not itself imply this claimed overrun.

**Reproduction:** `m03_probes.py` runs the pinned AArch64 reference on the valid
16-position GQA model with an in-vocabulary 200-byte `"a " * 100` prompt and
`-n 16`. It exits zero and prints 32 bytes of the forced prompt prefix. The source
allocation and loop bounds explain that result. This does not certify every
reference input or chat mode as safe.

**Recommended correction:** retain the project's deliberate context-length
rejection if desired, but describe it as a policy choice that prevents truncating
prompt processing. Remove the inaccurate claim that this fixes a generate-CLI
buffer overrun in the pinned reference. No production change is needed for this
documentation correction.

## Architectural, ABI, numerical and resource assessment

Factoring the regular-file mapper is appropriate: model and tokenizer paths share
O_NONBLOCK, fd-based fstat, EINTR retries and read-only private mapping. The original
loader regressions and new tokenizer failure checks support preserved ownership.
Rejecting NULs and duplicates makes length-delimited lookup agree with C-string
ordering; deterministic lower-id probability ties and an empty-top-p fallback are
reasonable documented choices. The decode hex grammar and decimal CLI grammar are
intentional restrictions, not universal compatibility with every sscanf/atof form.

Tokenizer lengths are bounded by 65,535 and vocab by INT32_MAX. Record bounds are
checked before reads. Those constraints also bound packed offsets below 2^48 and
the allocation arithmetic below 64-bit overflow. Merge candidates concatenate at
most two bounded entries into `2*max_len+8` scratch bytes. UTF-8 groups have at most
four bytes. The initial token-id validation now precedes all merge entry reads;
successful lookup IDs and EOS checks keep later IDs valid. Caller token capacity
is explicitly `strlen(text)+3`; the generator allocates that bound for its prompt.
No additional tokenizer out-of-bounds defect was found within valid API contracts.

The generation loop forces prompt IDs, samples only after the prompt, stops at BOS,
and bounds positions by clamped steps. stdout write failures use the existing
complete-write helper, return `LLM_E_WRITE`, record errno and release prompt memory;
the closed-fd CLI case passes. The clock path needs M03-01. General SIGPIPE policy
and exhaustive syscall hardening remain separate from the specifically tested
closed-descriptor behavior; no claim of signal-proof output on every pipe is made.

Inspected save/restore and stack layouts: tokenizer lookup 64 bytes, sort 96,
load/encode 112, free 32; sampler top-p/top-k 64, init 32, sample 48; generation 208;
mapper 176. Frames preserve required integer registers and used d8/d9 low halves,
and keep 16-byte alignment. Private sift helpers have an explicit local convention.
The additional direct generation/u32/table-boundary ABI calls supplement the
committed sampled probes. Bulk comparisons are direct calls after sampled ABI
checks, not millions of ABI-probed calls.

The pure-assembly/static-link and Cortex-A53 checks pass; no unsupported instruction,
new normal-path ABI violation or verified allocation/resource leak was found.
Sampled numerical agreement does not establish mathematical exactness, and top-k's
custom reference shares the documented retained-probability semantics rather than
establishing compatibility with an unrelated external implementation.

## Evidence and limitations

- [Validation launcher](m03_validate.py) and [baseline/build evidence](m03-candidate-evidence.txt).
- [Boundary/clock/full-oracle probes](m03_probes.py) and [results](m03-probe-evidence.txt).
- [Tokenizer fault probes](m03_faults.py) and [results](m03-tokenizer-fault-evidence.txt).
- [Focused oracle controls](m03_oracle_gate.py) and [results](m03-oracle-gate-evidence.txt).
- [Independent mutation driver](m03_mutation_audit.py), [results](m03-mutation-evidence.txt),
  and [original-run cancellation record](m03-mutation-orchestration.txt).
- [Report checks](m03_check_report.py) and [artifact validation](m03-report-validation.txt).

Physical Pi 3 validation, hardware performance/RSS, cache behavior and thermals are
pending. QEMU is functional evidence only. Reproducible bytes were established with
this toolchain, not across toolchain versions. Boundary samples, selected mutations
and finite corpora are not exhaustive proofs. M3 does not provide chat mode, NEON
optimization or detailed benchmarking. The review does not treat unavailable board
measurements as observed or claim that every prompt/seed matches the C reference.
The temporary WSL workspace was no longer present during final artifact checking;
its clean status was checked successfully at mutation-audit completion. The aggregate
logs, executable hashes and reproduction scripts survive under `reviews/`; individual
temporary build/detection files are unavailable. No cause for their removal is asserted.
If a recorded workspace has been removed, rerun the validation launcher before the
dependent probes to create a new one.

**Final verdict: REVISE.** Correct M03-01 and M03-02, address the reference-behavior
wording, and submit an exact correction commit with responses and new negative/fault
controls. The successful independent generation gate and normal suites are retained
as evidence, but do not remove the reproduced failure paths.
