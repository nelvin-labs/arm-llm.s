# Milestone 1 — Model loading and memory safety

## Round 2 metadata and verdict

- Date: **2026-11-29**, UTC+10.
- Reviewed candidate: **e2260a55312394d210aed23583430ac76a130200**.
- Baseline: `d8c8b55e6e79f47d47f501a9d9f1b4b1de0addaa`.
- Reference: `350e04fe35433e6d2941dce5a1f53308f87058eb`.
- Round: **2 of 3**. [Round-1 architecture review](milestone-01-round-1.md).
- Scope: complete M1 candidate and diff, plan/contracts/docs, eight production
  assembly modules, Makefile, tests/tooling, prior findings and responses, independent
  acceptance/adversarial tests. M0 has a [separate APPROVED verdict](milestone-00.md).
- Environment: WSL2 Ubuntu 24.04.3 LTS, x86-64 Linux
  `6.6.87.2-microsoft-standard-WSL2`, binutils 2.42, GCC 13.3.0, QEMU user-mode
  8.2.2 with `-cpu cortex-a53`. No physical Raspberry Pi.
- Isolation: fresh detached Git checkout in WSL `/tmp`, verified model copy and freshly
  generated fixtures. Main-checkout production/test sources, build output and Git
  configuration/history were not changed. Only review material was added/updated.

**REVISE — correct M1-R2-01 and M1-R2-02 before approval.** Every supplied suite and
all 20 mutations independently passed. Additional boundary checks reproduced an
allocator alignment defect and an executable-section coverage hole in the ISA gate.
Neither demonstrates a bad instruction in the current production ELF or misalignment
of its current 64-byte buffers. Both violate the exported API or gate's stated behavior.

No critical or high defect was established. A low documentation discrepancy is also
recorded. Keep this combined candidate unpublished; round 3 must review the corrected
commit and responses. All previous findings were investigated rather than accepted
closed solely on Claude's claims.

## Commands executed and actual results

Reproduce from the project root in WSL. Scripts now default to **offline** local
cloning/model reuse and create build/fixture directories under `/tmp`:

```bash
set -o pipefail
python3 reviews/round2_validate.py 2>&1 | tee /tmp/round2-candidate.txt
python3 reviews/round2_adversarial.py /tmp/round2-candidate.txt 2>&1 | tee /tmp/round2-adversarial.txt
python3 reviews/round2_m0_controls.py /tmp/round2-candidate.txt 2>&1 | tee /tmp/round2-m0-controls.txt
python3 reviews/round2_contract_controls.py /tmp/round2-candidate.txt 2>&1 | tee /tmp/round2-contracts.txt
```

The scripts contain the exact temporary C/assembly/linker programs and arguments.
They deliberately reproduce the candidate's false passes; script completion is not
acceptance of those defects. Original complete transcripts:

- [Build, full acceptance gate, ELF/syscall inspection and mutations](round2-candidate-evidence.txt).
- [Independent allocator, header/layout and hidden-code probes](round2-adversarial-evidence.txt).
- [Negative RSS controls and ownership probe](round2-contract-evidence.txt).
- [M0 provenance controls](round2-m0-controls-evidence.txt).
- [Later fresh offline local clone and production build](round2-offline-build-evidence.txt).

The original full run initialized the submodule over the network before the user's
later offline steering. Remaining work was offline; a second local-only clone/build
verified that no network is necessary with the existing reference/model. The review
does not claim the full suite was rerun in that second build directory.

| Personally executed command/check | Actual result |
| --- | --- |
| Fresh detached clone, pinned submodule, command-scoped autocrlf=true | Correct SHA/pin; checked scripts/Makefile remain LF |
| `make test` | Exit 0 |
| M0 smoke / gate / fixture | Pass; **20/20** regressions; original golden stdout |
| ISA self-test / production scan | Pass: 25 forbidden forms and 4 hidden-code executables rejected; allowed set accepted |
| Unit harness | **677 passed, 0 failed; 200,531 ABI-checked calls** |
| Fault harness | **37 passed, 0 failed** |
| CLI suite | **48 passed, 0 failed** |
| RSS, actual page-touching probe | **72,172 KiB (70.5 MiB)** touched peak; baseline 8,184 KiB; loader 8,580 KiB; gate exit 0 |
| `make debug`; execute at ctx=16 | Exit 0; expected summary and state size 360,320 |
| `readelf -h -lW -d -sW`, `nm -u`, `file` | Static AArch64 EXEC; no INTERP, dynamic section or undefined symbols; separate data, non-executable stack |
| `qemu-aarch64 -cpu cortex-a53 -strace build/arm-llm reference/stories15M.bin` | Read-only private model map, fd closed, anonymous RW state map, expected stderr summary, exit_group(0) |
| `make BUILD=build/repro build` | Production executable byte-identical |
| `python3 tools/mutation_test.py . build/test/models <scratch>` | **20/20 killed**, exit 0; all built, none killed merely by build/setup failure |
| Independent Python-bigint oracle, 5,000 newly seeded cases | All status, expected-size and returned tensor-offset comparisons match |
| Empty arena, one byte, alignment 2^63 | **Defect:** returns misaligned non-null pointer and advances used |
| SDOT in allocated non-code `.text_payload` inside executable LOAD | **Defect:** ISA gate returns 0 |
| High-memory scratch probe | RSS gate rejects **295,768 KiB** against 262,144 KiB limit, exit 1 |
| Scratch probe exits 77 | RSS gate rejects failed measurement, exit 1 |
| Wrapped-mmap ENOMEM and poisoned failed-open output | Ownership handles safe; complete-output-zeroing documentation inaccurate |
| Final isolated candidate `git status --porcelain` | Empty after full candidate/mutation run |

Original checkout: `/tmp/arm-llm-round2-mlb84zgs/checkout`. Additional reproductions:
`/tmp/arm-llm-round2-mlb84zgs/adversarial-jtzuillq`. These temporary paths may disappear;
scripts preserve their construction. The FIFO mutant was killed by unit timeout and
CLI failure. The entire mutation command completed; no discarded partial run is used.

Production ELF: **156,016 bytes**, SHA-256
`7e2d231205786f8f8e95a1670bb0419f0cfce620787a4a5462e5a8a351224f31`.
The final main checkpoint checksum remained unchanged.

## Verified findings

### M1-R2-01 — MEDIUM, blocking: empty arena can return an unaligned allocation

**Location:** `src/asm/arena.s:42-55`; coverage gap at
`tests/harness/test_main.c:765-773`.

The only documented alignment precondition is a nonzero power of two. The allocator
rounds `arena.used`, then adds `arena.base`. It does not align the absolute address.
This works for current 64-byte allocations because mmap bases are page-aligned, but
not for alignments that do not divide the base. Linux guarantees page alignment,
not every requested power-of-two alignment ([mmap documentation](https://man7.org/linux/man-pages/man2/mmap.2.html)).

Minimal reproduction linked against the candidate's actual assembly objects:

```c
LlmArena a;
llm_arena_init(&a, 4096);
void *p = llm_arena_alloc(&a, 1, UINT64_C(1) << 63);
```

Observed:

```text
base=0x400000812000 requested_alignment=2^63
pointer=0x400000812000 used=1 remainder=70368752640000
```

This is a valid nonzero power of two, but no suitable address fits in this mapping.
Expected: null, unchanged used. Actual: misaligned non-null pointer. The existing
huge-alignment test runs only after used becomes 74, so it misses this initial state.
This is not an invalid-alignment test or a demand to add a new optimization.

**Required correction:** align the absolute cursor using checked arithmetic, derive
its offset from the mapping base, check capacity, then commit used. Alternatively,
explicitly constrain and enforce supported alignment values at the API boundary and
document that narrower contract. Add empty/nonempty cases, alignments larger than a
page, and cases with no fitting aligned address. Failure must leave used unchanged.
Keep existing 64-byte state tests. No current CLI buffer misalignment/OOB is claimed.

### M1-R2-02 — MEDIUM, blocking: `.text` prefix bypasses executable coverage

**Location:** `tools/check_isa.sh:37-40,63-79`, specifically line **78**.

The segment check accepts any name beginning `.text`, while `objdump -d` skips
non-code sections. Removing mapping symbols does not resolve that mismatch.
GNU distinguishes code-section disassembly from [all-section disassembly](https://sourceware.org/binutils/docs/binutils/objdump.html).

The isolated fixture creates an allocated, non-SHF_EXECINSTR `.text_payload` section
containing `.word 0x4e829420`. A small linker script puts it alongside `.text` in an
R E LOAD segment. Section and segment tables confirm:

```text
.text          PROGBITS ... AX
.text_payload  PROGBITS ... A
LOAD ... R E
Section to Segment mapping: .text .text_payload
```

`objdump -D -j .text_payload` decodes **SDOT**, but
`bash tools/check_isa.sh <fixture>` says "uses only Cortex-A53 instructions; .text
is the only executable section" and exits **0**. `round2_adversarial.py` contains
the complete assembly and linker script, with no modification to the candidate.

**Required correction:** enforce the exact `.text`-only segment policy and verify
that permitted executable bytes were inspected. If multiple text sections are
supported, check their code flags/coverage explicitly rather than trusting prefixes.
Add this fixture and prefix lookalikes to the self-test. Keep existing allowed and
forbidden controls; do not allow SDOT or weaken the segment requirement.

This is a demonstrated **coverage bypass**, distinct from denylist completeness.
The current production ELF has only genuine `.text` in its executable LOAD and was
independently inspected as clean. No unsupported instruction in that artifact is
alleged.

### M1-R2-03 — LOW: failure postconditions overstate output initialization

**Location:** `ARCHITECTURE.md:149,152-157`; `src/asm/state.s:109-122`,
`src/asm/model.s:193-194`.

The table says a failed state allocation leaves `s` zeroed, and prose says open/alloc
fully initialize output structs. An independent wrapped-mmap/poisoned-output probe
observed:

```text
state_alloc: status=15 arena.base=(nil) total_bytes=640
model_open: status=1 map_base=(nil) dim=0x5a5a5a5a5a5a5a5a
```

State size is written before mmap fails; open failure clears ownership fields but
can retain unrelated bytes. Both cleanup calls remained safe. This is a documentation
defect, not an observed leak or invalid access.

**Recommended correction:** promise cleared ownership and safe cleanup, with other
fields unspecified until success (or explicitly retained diagnostic metadata).
Alternatively implement/test complete zeroing if that is intended. The current
harness checks arena.base/map_base, not all bytes. Nonblocking once documented
accurately; callers must check status before using other fields.

## Previous findings and requested design points

| Item | Independent disposition |
| --- | --- |
| M1-01 FIFO | Closed: NONBLOCK/NOCTTY plus descriptor fstat; real FIFO tests pass and removing NONBLOCK is killed |
| M1-02 RSS outside gate | Closed: rss is part of make test; normal, over-limit and failed-command controls behave correctly |
| M1-P1 file lifetime/corruption meaning | Accepted explicit contract: immutable mapped input; structural corruption only; concurrent mutation/NaN scan not claimed |
| M1-P2 ownership/faults/ABI | Substantially addressed; repeated cleanup, failure/retry and ABI tests pass. Low contract wording discrepancy remains in M1-R2-03 |
| M1-P3 independent oracle | Accepted: bounded valid inputs reach run.c, hostile inputs use separate 128-bit rules; 5,000 additional Python cases match |
| M1-P4 whole-code ISA audit | Improvements verified; new M1-R2-02 must close the remaining section-coverage hole |

### Reference and numerical independence

`tests/harness/test_main.c:83-95,354-368` computes a consolidated 128-bit size
expression and structural checks without calling assembly or using CKADD/CKMUL.
Products at signed-32-bit input bounds fit its 128-bit temporaries. Invalid fields
are rejected before valid-format comparisons. Inspection found no evidence of the
fuzz oracle simply comparing assembly against itself.

The review's Python oracle separately enumerates ordered tensors using unbounded
integers, checking status, size and all applicable tensor offsets. All 5,000 cases
match. Six bounded configurations compare offsets against run.c; three actual loads
compare config, bytes and mappings. No numerical forward pass exists in M1: this
does not certify FP32 kernel/logit accuracy, which belongs to M2.

Pinned-blob reference extraction is accepted and independently tested with an
uncompilable working-tree run.c. Tokenizer/model hashes and reference HEAD remain
enforced. A dirty source tree cannot silently replace the compiled oracle.

### AAPCS64, checked arithmetic and resource audit

Production non-leaf frames are multiples of 16; saved registers/local arrays occupy
distinct frame slots. The parser/loader restore callee-saved registers; leaf routines
use scratch registers; x18 is unused. `_start` is noreturn. The ABI canary probe,
deliberate clobber controls and call-time alignment detector pass. No production
AAPCS64 defect was found. These are source/test evidence, consistent with
[AAPCS64](https://github.com/ARM-software/abi-aa/blob/main/aapcs64/aapcs64.rst), not a proof of every path.

Dimensions, vocabulary INT32_MIN, head divisibility, KV ratios and even head sizes
are validated before layout. Positive monotone tensor sizes, checked products/sums
and exact final file-length equality bound all accepted tensor ranges. Header guard
tests pass. No parser overflow/OOB defect was reproduced.

State sizing checks element counts, FP32 byte sizes, padding and sums. Later shifts
and products are bounded by that successful calculation under the single-threaded,
nonmutating-model contract. The allocator exception is M1-R2-01. Current story buffers
are in-bounds, distinct, zero-filled and writable in the independent suite.

Openat/fstat retry EINTR with arguments preserved. Mmap failure uses the Linux
-4095..-1 error range; close is issued once and not retried. Parse failure unmaps the
original base/length and closes the fd. Repeated load cycles reveal no fd/mapping
leak. Short writes, EINTR, zero progress and partial-then-error cases work in tested
helpers. Object reuse requires freeing prior ownership, as documented.

### Production provenance and Cortex-A53 assessment

Production inputs are exactly sys/io/str/arith/arena/model/state/main objects, built
by GNU `as -mcpu=cortex-a53`. Direct `ld -static -z separate-code -z noexecstack`
links no compiled C, crt startup objects, libc/libm or archives. Test/reference C
artifacts remain separate.

The actual ELF has R headers, R E `.text`, R `.rodata`, RW `.bss` LOAD segments,
RW GNU_STACK, and no interpreter/dynamic section/undefined imports. Source and code
inspection found target-supported instructions. Its larger size is consistent with
64 KiB segment alignment, not runtime libraries. This artifact is clean despite the
generic scanner hole.

## Required corrections for round 3

1. Correct M1-R2-01. Test an initially empty arena and a satisfiable over-page
   alignment if the broader contract remains supported.
2. Correct M1-R2-02 and add the supplied hidden-data fixture as an expected rejection.
3. Reconcile M1-R2-03 and answer each finding in the responses file.
4. Rerun the full gate/relevant mutations and provide the new exact candidate SHA.
   No production implementation or existing tests were changed by this reviewer.

## Remaining limitations

- Physical Pi execution, RSS, timing, caches and thermals remain pending. The 70.5 MiB
  result is QEMU host-process RSS, not a guaranteed native-Pi bound.
- Denylist completeness requires review as numerical/NEON code is added. That does
  not excuse the specific coverage bypass reproduced here.
- Concurrent model mutation is outside the stated contract. No broader hostile
  filesystem or kernel-policy resilience is implied by the tested cases.
- Upstream PyTorch/full-model accuracy tests and numerical assembly differential
  tests are not claimed as executed or applicable to this loader-only milestone.
- Three review rounds are allowed. If material blockers remain after round 3, follow
  the escalation process instead of publishing without approval.
