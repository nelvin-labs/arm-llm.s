# Milestone 0 — Environment, toolchain, reference and smoke test

## Review metadata

- Date: 2026-11-29 (UTC+10).
- Reviewed commit: **d8c8b55e6e79f47d47f501a9d9f1b4b1de0addaa**.
- Reference gitlink: **350e04fe35433e6d2941dce5a1f53308f87058eb**.
- Reviewer: independent systems engineering / QA review.
- Scope: entire initial commit, its documentation, Makefile, assembly smoke program,
  three shell scripts, committed reference fixtures, pinned reference loader/exporter
  and available reference tests. Milestone 1 is assessed separately in
  [milestone-01.md](milestone-01.md).
- Environment: Windows-hosted WSL2 Ubuntu 24.04.3 LTS, x86-64 Linux
  `6.6.87.2-microsoft-standard-WSL2`; GNU assembler/linker 2.42; native/cross GCC
  13.3.0; QEMU user-mode 8.2.2, Ubuntu package `1:8.2.2+ds-0ubuntu1.18`.
- No physical Raspberry Pi was used. No production source, project build output,
  existing fixture, Git configuration, history or remote was changed by this review.
  Review scripts, reports and AGENTS.md are new review material. Another engineer's
  working-tree changes appeared during review and are excluded from M0 approval.

## Verdict

**REVISE.** The actual M0 smoke executable is correct within its narrow scope,
reproducible, Cortex-A53 compatible by inspection and QEMU execution, and contains
only the handwritten assembly object with no runtime libraries. The committed
reference fixture independently reproduces. However, the acceptance tooling can
report success without the required CPU/ELF evidence, and the fixture workflow uses
an altered checkpoint without enforcing its documented checksum. Correct M0-01,
M0-02 and M0-03 before approval. The lower-severity items should be addressed in the
same small tooling correction or explicitly answered with rationale.

No critical or high-severity defect was established in the committed executable.
This verdict concerns verified validation defects; it does not claim the known-good
binary currently executes an unsupported instruction or links libc.

## Commands and actual evidence

Run from the project root in WSL Ubuntu:

```bash
set -o pipefail
python3 reviews/milestone-0-qa.py 2>&1 | tee /tmp/m0-review-repeat.txt
python3 reviews/review-supplement.py /tmp/m0-review-repeat.txt 2>&1 | tee /tmp/m0-supplement-repeat.txt
python3 reviews/check-clean-checkout.py 2>&1 | tee /tmp/m0-clean-repeat.txt
```

The supplemental script obtains its isolated workspace from the primary log passed
as its argument (default: `reviews/milestone-0-evidence.txt`). These are diagnostic
scripts for the reviewed version: false passes are
deliberately asserted as reproductions of defects. After fixes, those assertions
must be inverted in independent regression tests rather than interpreted as passing
acceptance tests.

Original complete command transcripts:

- [milestone-0-evidence.txt](milestone-0-evidence.txt)
- [review-supplement-evidence.txt](review-supplement-evidence.txt)
- [clean-checkout-evidence.txt](clean-checkout-evidence.txt)
- [artifact-validation-evidence.txt](artifact-validation-evidence.txt): local links,
  Python syntax and exact educational exercise commands, independently checked.

The scripts retain isolated sources and artifacts under `/tmp/arm-llm-*-review-*`.
The primary run used `/tmp/arm-llm-m0-review-sicnxz6s`; the clean Git checkout used
`/tmp/arm-llm-clean-review-lknfkvci/checkout`. These temporary paths may disappear;
the scripts and transcripts preserve reproduction instructions.

| Personally executed command/check | Actual result |
| --- | --- |
| `wsl --list --verbose` | Ubuntu running, WSL version 2 |
| `uname -a`, `/etc/os-release`, tool `--version` commands | Environment above confirmed |
| `git log`, `git show --stat d8c8b55`, `git ls-files`, `git diff`, `git submodule status` | Initial commit exists; gitlink and clean original reference match the recorded pin |
| `git archive` of the reviewed SHA, local reference clone and detached checkout | Isolated tree created without M1 files |
| `make smoke`, `make clean`, `make smoke` in isolated M0 tree | Both passed; object and executable byte-identical |
| Fresh local Git clone, detached checkout with command-scoped `core.autocrlf=true`, `git submodule update --init --recursive`, `make smoke` | Passed; shell scripts/Makefile remain LF; same executable hash; final checkout status clean |
| `aarch64-linux-gnu-readelf -h -l -d -s build/smoke` | ELF64 little-endian AArch64 EXEC; two LOAD segments; no INTERP or dynamic section |
| `file build/smoke`, `aarch64-linux-gnu-nm -u build/smoke` | Statically linked; no undefined symbols |
| `aarch64-linux-gnu-objdump -d build/smoke` | Eight instructions: `mov`, `adr`, `svc`; no unsupported instructions |
| `qemu-aarch64 -cpu cortex-a53 -strace build/smoke` | `write(1,...,44) = 44`, `exit(0)`; expected message |
| Original `bash tools/fetch_stories15m.sh` over network | Exit 0; 60,816,028-byte pinned checkpoint hash verified |
| Two original `bash tools/reference_fixture.sh` runs | Exit 0; stdout identical to committed fixture both times |
| Static AArch64 C reference, built with `-O3 -mcpu=cortex-a53`, executed under QEMU Cortex-A53 | Exit 0; same committed stdout byte-for-byte |
| `make -C reference/llama2.c testcc` in isolated reference clone | Exit 0; `ALL OK` |
| Wrong-message and exit-3 assembly binaries | Correctly rejected, gate exit 1 |
| Dynamically linked AArch64 C binary with correct output; `QEMU_LD_PREFIX=/usr/aarch64-linux-gnu` | Correctly rejected for NEEDED, gate exit 1; INTERP confirmed independently |
| SDOT assembled normally with `-mcpu=cortex-a53` | Assembler rejected, exit 1 |
| Executed SDOT enabled by `.arch_extension dotprod` | Cortex-A53 QEMU SIGILL; gate rejected guest exit 132 |
| Missing newline / extra newlines / embedded NUL output | All incorrectly accepted, gate exit 0 |
| CPU-list shim omitting A53, delegating execution to real default QEMU | Executed SDOT incorrectly accepted, gate exit 0 |
| `readelf` shim failing `-d` and `-l` with exit 42 | Gate incorrectly reported success, exit 0 |
| Unreachable SDOT appended to executable text | Gate incorrectly accepted; this scanner gap was already documented for M1 |
| Original fixture script after flipping final model byte | Exit 0; altered hash recorded, original stdout still matches |
| Original fixture script after `make clean` | Exit 1: cannot open `build/run_ref`, directory absent |
| Injected curl exit 22 after writing `broken` to output | Fetch exits 22 but leaves unverified checkpoint at final model path |

Recorded SHA-256 values:

```text
smoke ELF    0b63be1045a593c77db7c158133d1f73f0929cec0ebd11d639b9933db598afe0
smoke object 777d719f51238997f88c65194a72f0ce79b1e0bb5523f55bacc972f083a9555c
model        cd590644d963867a2b6e5a1107f51fad663c41d79c149fbecbbb1f95fa81f49a
tokenizer    50a52ef822ee9e83de5ce9d0be0a025a773d019437f58b5ff9dcafb063ece361
golden text  32680de023a55d9eda57ec35c0a134eac7907285edf9b83827a946e2afaadfb5
```

### ABI, memory and resource audit

`src/asm/smoke/smoke.s:7-16` modifies only x0, x1, x2 and x8. It does not change
SP, use SIMD registers, call another function, or return to a caller. `_start` is a
process entry point, not a C-callable function: there is no callable callee-save
exercise here. No register preservation or stack alignment violation was found.
This is consistent with the [AAPCS64 register and stack rules](https://github.com/ARM-software/abi-aa/blob/main/aapcs64/aapcs64.rst).

The constant buffer is 44 bytes, and the write length is the assembler expression
`. - msg` at `smoke.s:21`. There is no model parsing, heap allocation, file opening,
size multiplication, or indexing in the M0 executable. No OOB access, allocation
overflow or resource leak was identified in it. `smoke.s:12-16` intentionally ignores
write errors and exits zero; robust I/O belongs to later runtime work, so this is
recorded as scope, not an invented M0 blocker.

`Makefile:10-14` at the reviewed commit assembles exactly one `.s` file and links
exactly that object using direct `as`/`ld`. Together with disassembly and ELF checks,
this establishes the assembly-only/no-runtime requirement for this artifact.
Absence of NEEDED alone would not establish assembly provenance: a statically linked
C program can also have no NEEDED entries.

## Verified findings

### M0-01 — MEDIUM, blocking: CPU fallback changes the compatibility test

Location: `tools/run_smoke_test.sh:20-27,43`.

If the help command fails or does not advertise `cortex-a53`, the gate runs the
binary with no CPU restriction. The diagnostic acknowledges the fallback, but the
result remains `SMOKE TEST PASSED`. A PATH shim that reports only `max` for help and
otherwise executes the real QEMU made a binary containing **executed SDOT** pass.
The same binary fails with SIGILL on `-cpu cortex-a53`.

Reproduce: primary QA script, `executed-dot` and `qemu-shim` cases. The shim is fault
injection, not a claim that the installed QEMU lacks Cortex-A53 support.

Correction: require `-cpu cortex-a53` unconditionally, or fail with an unavailable
environment diagnosis if that model cannot be selected. Missing CPU evidence must
never produce a compatibility pass. Add a negative test for unavailable CPU help.

### M0-02 — MEDIUM, blocking: reference integrity is recorded but not enforced

Location: `tools/reference_fixture.sh:17-24,27-32`; constraint `CLAUDE.md:40-42`.

The generator checks only model existence, executes the reference, then records the
hash. It does not compare that hash with the pinned expected value before use.
Flipping the last byte of the unused legacy RoPE table changed model SHA-256 to
`b0f388ccdccbaa71731678f1f2a96ee98cbc68be3187371fd3f363d37fe8090b`.
The script still exited 0 and produced the same golden stdout, so the documented
stdout-only Git comparison cannot detect this input change.

Reproduce: final case in the primary QA script, entirely in its isolated checkout.

Correction: verify model hash before execution and fail on mismatch. Also enforce
the recorded tokenizer identity, reference gitlink/HEAD and clean reference sources
before generating an oracle. Keep intentional fixture regeneration separate from a
non-mutating verification command so routine checking cannot replace its baseline.

### M0-03 — MEDIUM, blocking: failed ELF inspection is treated as no dependencies

Location: `tools/run_smoke_test.sh:35-39`.

`readelf | grep` runs in an `if` condition. A failed inspection makes the condition
false; `set -e` does not turn that into a failure of the gate. A shim delegating
`-h` to real readelf but returning 42 for `-d`/`-l` yielded `SMOKE TEST PASSED`.
The dynamic inspection's stderr is also discarded. This proves missing evidence can
pass, not that a normally generated dynamic executable escaped the current test.

Reproduce: readelf fault case in `review-supplement.py`.

Correction: capture each inspection output only after checking readelf's exit
status, use a fixed locale, then search the captured output. This also avoids the
early-exit `grep -q`/SIGPIPE pipeline pattern already discussed in PROGRESS.md:73-75.
Add inspection-failure regression tests.

### M0-04 — LOW: stdout is compared after lossy shell conversion

Location: `tools/run_smoke_test.sh:9,27,32`.

Command substitution removes trailing newlines; Bash also drops NUL bytes. The
gate accepted 43 bytes without LF, 46 bytes with three LFs, and 45 bytes including a
NUL, instead of the program's 44 expected bytes. The NUL case prints a warning and
still passes. These false passes are recorded with raw byte representations.

Reproduce: primary QA script's `no-newline`, `extra-newlines`, `embedded-nul` cases.
Correction: redirect stdout to a temporary file and compare using `cmp` against the
expected complete byte sequence. Clean up with a trap; preserve guest exit status.

### M0-05 — LOW: standalone fixture command depends on a previous smoke build

Location: `tools/reference_fixture.sh:19-20`.

The script creates its output directory but not `build/`. After `make clean`, its
documented command fails at link time. The README's full sequence happens to create
the directory earlier, so the complete README sequence remains reproducible.

Reproduce: `make clean; bash tools/reference_fixture.sh` with a valid model in the
isolated tree. Correction: create `build/` explicitly or express the reference build
as a Makefile target with its own directory prerequisite.

### M0-06 — LOW: interrupted download replaces the usable model with unchecked data

Location: `tools/fetch_stories15m.sh:14-22`.

The download writes directly to the final path. If curl fails, `set -e` exits before
hash verification/deletion. Injected curl exit 22 left the literal bytes `broken`
at the model path. This compounds M0-02 if the fixture command is then run.

Reproduce: curl fault in the supplemental script. Correction: download to a temporary
file, verify it, atomically rename it into place, and remove temporary data on failure.
Using curl's HTTP failure option is useful but does not replace checksum validation.

## M1 carry-forward and documentation reconciliation

- `PROGRESS.md:92-94` already acknowledges the all-path ISA scan gap. The isolated
  unreachable-SDOT test confirms it. The current eight-instruction artifact is fully
  inspected and clean; adding and adversarially testing the static scanner remains
  an M1 requirement, not a retroactive demand that M0 implement an inference engine.
- `PROGRESS.md:109-110` calls negative vocabulary malformed. In the pinned
  `run.c:148-150` and `export.py:84-90`, a negative vocabulary denotes a valid
  **unshared classifier**. Correct that corpus description; reject zero and INT32_MIN,
  but include a valid negative-vocabulary model as a positive case.
- `CLAUDE.md:50-51` contains an older noreply email than the user's explicit current
  instruction. New AGENTS.md records the current instruction's precedence. No Git
  identity/configuration was inferred or changed, and no commit was made.
- Uncommitted `CLAUDE.md:74-76` uses `CHANGES REQUESTED`; the user's required verdict
  is `REVISE` (with `APPROVED` and `BLOCKED` as alternatives). Align the workflow text.
- New M1 files appeared while `PROGRESS.md:9` still said "Not started". Claude should
  update status and link these reviews; this report does not overwrite that work.

## Remaining limitations

- Raspberry Pi 3B execution, a real 64-bit Linux userspace/kernel on that board,
  performance, memory bandwidth, thermals and energy remain untested.
- Exact build hashes were reproduced with the installed binutils version; this is
  not a cross-version toolchain reproducibility claim.
- Native x86-64 and AArch64 QEMU reference generations match this one fixed greedy
  workload. No assembly numerical kernel exists in M0 to differential-test.
- The upstream C tokenizer tests passed. Upstream `pytest`/PyTorch/260K-model tests
  were inspected but not executed: they are separate model/dependency workflows,
  not M0 acceptance evidence. No claim is made that the whole upstream suite passed.
- No M1 memory-safety, arena, ABI-probe or RSS suite is approved here. The separate
  architecture review contains only explicitly identified draft checks.

## Required response from Claude

Address M0-01 through M0-03, answer the low-severity findings, and preserve the golden
fixture/provenance. Add negative tests demonstrating the corrected gates fail for
the injected cases. Record finding-by-finding responses beside this report, provide
the exact corrected candidate SHA, and request independent re-review before treating
M0 as approved. Publication remains Claude's responsibility.
