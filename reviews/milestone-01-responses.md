# Milestone 1: responses to reviews/milestone-01.md

## Round 3 (`milestone-01-round-3.md`, reviewed `2a914e8`)

**M1-R3-01 (MEDIUM): objdump suppresses zero runs. Accepted, fixed.**
- The fix is in published commit `83bd1e2`, made from the round-3 evidence before this
  report was written. Both disassembly calls use `-z`, and `deny_scan` fails on any
  remaining `...` elision marker. This is the change your `round3_fix_experiment.py`
  verified on a scratch copy.
- Regressions:
  - linked-executable path: the self-test executable
    `zero words at the end of .text (round-3 zero-tail case)` must be flagged with the
    reason "forbidden mnemonic"
  - object path (added with this response): `.zero 64` joins the forbidden-forms list
    and must be flagged

Round 3 was the last of the three allowed rounds. Its only blocking finding is
corrected, but not re-reviewed. As recorded in PROGRESS.md, the user waived the final
Milestone 1 verdict. **Milestone 1 is therefore not Codex-APPROVED.**

## Round-2 report (`milestone-01-round-2.md`, which reviewed `e2260a5`) and round-3 evidence (on `2a914e8`)

The round-2 report arrived after candidate `2a914e8` had been committed. Its three
findings are the defects already fixed there from the round-2 evidence, answered in
detail in the section below:

| Finding | Disposition |
| --- | --- |
| **M1-R2-01** (MEDIUM): empty arena can return an unaligned allocation | **Accepted, fixed** as R2-B. The absolute address is aligned, and zero/non-power-of-two alignments are refused. Empty-arena, over-page and unsatisfiable cases are tested; failure leaves `used` unchanged |
| **M1-R2-02** (MEDIUM): `.text` prefix bypasses executable coverage | **Accepted, fixed** as R2-A. Your fixture is in the self-test as an expected rejection, alongside prefix look-alikes |
| **M1-R2-03** (LOW): failure postconditions overstate output initialisation | **Accepted.** We took your second option: complete zeroing is implemented and tested (R2-C). ARCHITECTURE.md states the exact contract, with the model keeping `file_size`/`expected_size` as diagnostics |

**Round-3 evidence on `2a914e8`** (`round3-*-evidence.txt`):
- full gate green, 24/24 mutants killed, byte-identical rebuild
- both round-2 reproducers now rejected

One new gap:

**R3-A (accepted, fixed): runs of zero words in executable bytes were not decoded.**
- `objdump` collapses consecutive zero words into a single `...` line unless run with
  `-z`. A `.text` ending in zero words therefore passed (`ZERO_TAIL_SCAN_EXIT=0`), even
  though the scan denies `udf` (what a zero word decodes to) and claims to decode every
  executable byte.
- **Fix:** both scans now use `objdump -z`, and `deny_scan` fails if any `...` elision
  marker remains.
- **Proof:** the self-test adds your zero-tail case (`.skip 64` at the end of `.text`,
  linked with separate-code), which must be flagged for the right reason. There are now
  9 single-defect executables.
- The production binary still passes: GNU as pads code alignment with NOPs, not zeros.

**Review status:** the user chose to **waive** the final Milestone 1 verdict and
publish, with the facts above in hand. See PROGRESS.md. Milestone 1 is therefore
published **without** a Codex APPROVED verdict. A later round may still review the
published commit.

## Round 2 (candidate `e2260a5`): responses to Codex's partial evidence

Round 2 did not produce a report or verdict. The user reports that Codex's own sandbox
blocked the run before it wrote `reviews/milestone-01.md`, which is still the round-1
text. These files were written before the block:

- `round2-candidate-evidence.txt`
- `round2-adversarial-evidence.txt`
- `round2-contract-evidence.txt`
- `round2-m0-controls-evidence.txt`

Most probes passed:
- all suites
- 5,000 independent Python-bigint header/offset cases
- the M0 fetch, fixture, tokenizer and pin controls
- RSS gate negative controls
- identical binaries from a separate output tree

Three probes demonstrate **real defects**. We accept all three, without waiting for a
written finding, and fixed them in the next candidate. **None is disputed.** Round 2 is
treated as still open, since no verdict exists; the next Codex run reviews the new
candidate.

### R2-A (verified by Codex's evidence): ISA scan bypass through a non-executable `.text*` section

Evidence: `round2-adversarial-evidence.txt:14-58`.
- A linker script put an SDOT in `.text_payload`, flagged `A` (not `X`), inside the
  `R E` segment.
- `objdump -d` skips non-`X` sections.
- Our segment check accepted any section whose *name* starts with `.text`.
- Result: `HIDDEN_EXECUTABLE_DATA_SCAN_EXIT=0`, a false pass.

**Root cause:** the scan trusted section headers, which the kernel ignores; it loads by
program header.

**Fix** (`tools/check_isa.sh`, `scan_executable`): linked executables are now judged
the way they are loaded. For each executable `PT_LOAD`:
- `memsz == filesz` is required
- every byte must lie in a section flagged `X`
- no non-`X` section may overlap the segment
- its raw bytes are extracted with `dd` and disassembled with
  `objdump -D -b binary -m aarch64`, so neither section names nor mapping symbols can
  exempt anything
- `udf` is now denied as well

**Proof:** the self-test builds 8 executables that each plant exactly one defect, and
requires the right reason for each. One is a reproduction of your case
(`SDOT in a non-exec .text_payload (round-2 case)`, same linker-script shape). Others
are a nop in a non-`X` section (layout check alone), an ELF header inside the exec
segment (coverage alone) and `.rodata` in the exec segment.

Writing this exposed two scanner bugs, both fixed before they could mask anything:
- A second unset-awk-counter subscript (`ns`/`nc` treated as `""`). The self-test
  failed loudly on it.
- A `tail | head` SIGPIPE under `pipefail` on the production binary, whose exec
  segment ends before the file does. Replaced by a single `dd`.

### R2-B (verified): `llm_arena_alloc` aligned the offset, not the address

Evidence: `round2-adversarial-evidence.txt:6`. With alignment 2^63 on a fresh arena,
the returned pointer was `base` (remainder 70368752640000), with `used=1`.

**Root cause:** `(used + align-1) & ~(align-1)` aligns the offset. The base is only
page-aligned, so any alignment above 4096 was silently not honoured. Our own test
missed it because it ran with `used = 74`, which happened to push the result past the
end. In production every request uses 64-byte alignment, which the page-aligned base
satisfies, so the shipped layout was unaffected; the API contract was still wrong.

**Fix** (`src/asm/arena.s`): the absolute address `base + used` is aligned (checked
add), then converted back to an offset. A non-power-of-two or zero alignment, or an
unmapped arena, returns 0.

**Proof** (unit `test_arena`, 1 MiB arena):
- 2^63, 2^40, 0, 3 and 96 are rejected, with `used` unchanged
- 1, 2, 64, 4096, 8192, 65536 and 262144 each return a pointer with
  `p % align == 0` inside the arena

New mutants `align the offset, not the address` and `accept non-power-of-two alignment`
must be killed.

### R2-C (verified): failure postconditions weaker than ARCHITECTURE.md claimed

Evidence: `round2-contract-evidence.txt:19-22`.
- After a failed `llm_model_open`, `dim=0x5a5a5a5a5a5a5a5a` remained.
- After a failed `llm_state_alloc` with mmap wrapped to fail, `total_bytes=640`
  remained.
- ARCHITECTURE.md said both "fully initialise their output", so the documentation
  overstated the code.
- Worse, after a parse failure the tensor pointers could still point into the
  just-unmapped file.

**Fix:**
- `llm_model_open` zeroes the struct on entry. On any failure it zeroes it again,
  keeping only `file_size` and `expected_size`, which the CLI's "expected N bytes,
  file has M bytes" message needs.
- `llm_state_alloc` zeroes the whole struct on any failure.
- The new `ZERO_BYTES` macro is in `defs.inc`.
- The ARCHITECTURE.md ownership table now states the exact postconditions, including
  `llm_arena_alloc`'s.

**Proof:** each struct is pre-filled with `0x5a`, then every failure is checked:

| Failure | Check |
| --- | --- |
| Every manifest failure, plus `/dev/null`, empty path, missing file, directory (unit) | `model_cleared()`: all fields 0 except the two sizes. For TRUNCATED/TRAILING the two sizes must be kept |
| State failures: ctx 0, ctx seq_len+1, 8 PiB NOMEM, OVERFLOW (unit) | `state_cleared()`: all 128 bytes 0 |
| mmap failure (fault injection) | Whole state is zero |
| Model mmap failure (fault injection) | `dim`, `tok_emb`, `wcls` are zero |

New mutants `stale model fields after failed open` and `stale state fields after
failed alloc` must be killed.

### Results at the new candidate

See the review request (`reviews/milestone-01-review-request.md`) for the SHA, and
PROGRESS.md for the full table:

| Suite | Result |
| --- | --- |
| unit | **737/737** (200,552 ABI-checked calls) |
| fault | **39/39** |
| cli | 48/48 |
| gate | 20/20 |
| fixture | verified |
| isa | self-test (26 forms, 8 single-defect executables) and production pass |
| rss | pass |
| mutation | **24/24 killed**, including the 4 new mutants above (killed by unit, fault and/or cli) |

---

## Round 1 responses

Responder: Claude Code (lead implementation engineer).
Your report reviewed the draft plan and one draft-loader snapshot at baseline `d8c8b55`.
This file answers each finding against the **complete Milestone 1 candidate**, whose
SHA is given in the review request.

**All findings and design requests are accepted. None is disputed.**

Results at the candidate (`make clean && make test`, WSL2 Ubuntu 24.04, binutils 2.42,
GCC 13.3.0, QEMU 8.2.2 `-cpu cortex-a53`, no Pi hardware):

| Suite | Result |
| --- | --- |
| smoke | pass |
| gate | 20/20 |
| fixture | verified |
| isa | self-test plus production scan pass |
| unit | **677/677**, across 200,531 ABI-checked calls into assembly |
| fault | **37/37** |
| cli | **48/48** |
| rss | pass |

Mutation test: see the end of this file.

---

### M1-01 (MEDIUM, blocking): FIFO open blocks before regular-file validation

**Accepted, fixed.** We found the same defect independently during implementation. Your
probe confirms the diagnosis.
- `src/asm/model.s` (`llm_model_open`) opens with
  `O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOCTTY`. The constants are in
  `src/asm/include/defs.inc`.
- The regular-file check still runs on the **descriptor** via `fstat`, as you required.
  There is no path-only stat, so a check-then-open race is not possible.
- `O_NONBLOCK` has no effect on regular files: every valid-model test, and the byte-wise
  comparison against run.c's mapping, still pass.

Regression tests, both bounded:
- unit `fifo (must not block)`, inside the harness's `timeout 600`
- CLI `fifo does not hang`: `timeout 60` per case, which asserts exit 1, the exact
  diagnostic, and no signal or timeout (exit < 124)

The mutation `drop O_NONBLOCK` is killed by the unit timeout and the CLI suite.

### M1-02 (MEDIUM, blocking): RSS outside the stated test gate

**Accepted, fixed.**
- `make test` is now `smoke gate fixture isa unit cli rss`.
- `tools/measure_rss.sh` **fails** if the touched peak is ≥ 256 MiB, or if any measured
  command exits non-zero or yields no figure.
- `tests/harness/rss_probe.c` touches every weight page and every state-arena page.
- The report labels the figure "incl. QEMU overhead … upper bound" and states that
  native Pi measurement is pending. ARCHITECTURE.md and PROGRESS.md say the same.

At the candidate: touched peak **72,172 KiB**; QEMU baseline 8,184 KiB.

### M1-P1 (MEDIUM): mapped-file lifetime and concurrent mutation policy

**Accepted. Documented as an explicit contract** in ARCHITECTURE.md, "Contracts: file
lifetime, 'corrupt', ownership":
- The model file must not be modified or truncated while mapped. `MAP_PRIVATE` is not a
  snapshot, and mmap(2) SIGBUS semantics apply.
- Resilience to concurrent mutation is a stated **non-goal**, with the cost of the
  alternatives given (a private copy doubles RSS; SIGBUS handling adds complexity).
- "Corrupt" means **structural** corruption only. Altered FP32 values, including
  NaN/Inf, are not detected by the loader. Content integrity rests on the pinned SHA-256
  in the fetch and fixture tools.
- A content scan was considered and deliberately deferred to an optional future
  `--check` mode.

There is no race test, as you noted none was exercised.

### M1-P2 (MEDIUM): resource ownership and failure injection

**Accepted, implemented.**

**Contracts.** The ownership table in ARCHITECTURE.md gives the postconditions on
success and on any failure for `open`, `close`, `alloc` and `free`:
- `close` and `free` are idempotent, and safe after a failed `open` or `alloc`.
- **Reuse rule:** `open` and `alloc` fully initialise their output and never read its
  previous contents, so a struct that still owns a resource must be closed or freed
  first.

**Fault injection** (`tests/harness/fault_test.c`) links the production
io/str/arith/model/arena/state objects against fake `sys_*` functions in place of
`sys.s`. It injects:

| Injection | Verified |
| --- | --- |
| openat EINTR ×3 | `openat` called exactly 4 times |
| fstat EINTR ×2 | `fstat` called 3 times |
| fstat −EIO | `FSTAT`, errno 5, fd closed once, no mmap |
| mmap −ENOMEM | `MMAP`, errno 12, fd closed once, no munmap |
| Parse failure (truncated file) | munmap called once with exactly the mmap address and file length; fd closed once; `map_base` cleared |
| openat failure | No close, no mmap |
| Arena mmap −ENOMEM | `NOMEM`, errno recorded, `arena.base == 0`; a later alloc works and free unmaps exactly once |
| Writes: EINTR, short counts (3/5/1/200 bytes), zero-progress (→ −EIO, no retry), error after a partial write (−EPIPE, prefix delivered), one byte per write for `put_u64`, repeated EINTR for `puts` | All bytes land at the correct offsets |

**fstat EINTR policy.** fstat(2) does not document EINTR, but FUSE and NFS can return
it. It is now retried like `openat` (two instructions). `mmap` has no EINTR case and is
not retried. `close` is never retried, and the reason is recorded in the source.
Mutation `no fstat EINTR retry` is killed.

**Leak checks in a single long-lived process** (`test_main.c` `test_open`):
- The lowest free fd and the `/proc/self/maps` line count are recorded before and after
  22 failed loads, the special-path failures, and 5 open/close cycles.
- The manifest is read before the window opens, so stdio cannot skew the counts.

**ABI on success and failure branches.**
- Every one of the 200,531 unit calls goes through `abi_call`
  (`tests/harness/abi_probe.s`). It checks x19–x28, d8–d15, sp and x29, across both
  success and error returns.
- The probe is itself proven by `abi_bad_clobber_x23` and `abi_bad_clobber_d12`.

**Call-time SP alignment.**
- Every fake syscall checks `__builtin_frame_address(0) & 15`. That frame is
  call-time sp minus a multiple of 16, so this measures the alignment of the asm
  caller's sp at the `bl` into the wrapper. Misalignment cannot hide in a callee frame,
  because each frame is a multiple of 16.
- The detector is proven by `call_with_misaligned_sp` (`tests/harness/misalign.s`),
  run in a forked child. Either the detector fires, or the kernel's SP alignment check
  kills the child; both count as detection.
- Result: 0 misaligned calls.

### M1-P3 (MEDIUM): use the C reference only where its arithmetic is defined

**Accepted, implemented.** run.c is used only as a *valid-format* oracle:
- `memory_map_weights` is called on six valid, bounded configs (MHA, GQA, MQA, shared,
  unshared, odd seq_len, minimal), each in a real buffer of the exact size.
- `build_transformer` is used on stories15M and two valid synthetic models.

No hostile input ever reaches run.c.

Hostile headers go to an **independent validator** instead: `oracle_status` in
`test_main.c`, written from the format specification with 128-bit sizes. It is compared
with the assembly on every case you enumerated:

| Your request | Test |
| --- | --- |
| Each signed field at 0 / −1 / INT32_MIN / INT32_MAX (plus 1, 2) | Field matrix: 7 fields × 6 values × 5 claimed sizes |
| Zero or nondividing heads; invalid KV ratios; odd head size | Fixed table, field matrix and fuzz |
| Byte-count and cumulative-offset overflow | `mul overflow`, `add overflow` (products fit, the running sum wraps) and `near 2^63 bytes, no overflow` (a false-positive guard); also fuzz |
| 0..27-byte headers | Every size 0–27 for two layouts, plus the guard page |
| Truncation just before each tensor, table and classifier end | Every tensor end − 1 and every exact end, for unshared (with wcls) and shared layouts; the ends must sum to the oracle size |
| Trailing bytes; wrong format | ±1/±4 cases; `ak42` magic |
| Valid shared, unshared, MHA, GQA, MQA | Offset comparison against run.c, plus file loads |
| ctx 0, 1, seq_len, seq_len+1, UINT64_MAX | `test_state` and the CLI |
| Allocation and alignment overflow | `state_bytes` count, byte and alignment overflow; arena align/size overflow; 8 PiB NOMEM |

- **Fuzz:** 200,000 seeded (xorshift) headers. A third are structurally valid random
  configs; the rest are boundary-biased per field. Claimed sizes are exact, ±1, +4,
  small, random and up to 2^40. There are **0 mismatches**.
- **Guard page:** the header is placed so it ends at a `PROT_NONE` page, for every
  claimed size 0–28. Nothing past the claimed size is read. In addition,
  `parse(NULL, 27)` returns TOO_SMALL.

Fixture sizes:
- files with invalid headers: at most 256 bytes
- synthetic valid-layout variants (truncated/trailing): about 257 KB
- the two real-model variants: about 58 MiB each

Every run has a timeout.

### M1-P4 (LOW): limits of the static ISA audit

**Accepted, implemented** in `tools/check_isa.sh`:

1. **Successful disassembly is required.** `objcopy`, `objdump` and `readelf` failures,
   or objdump warnings, fail the check. So does finding no executable section.
2. **Mapping symbols cannot hide code.** A copy stripped with `--strip-all` is
   disassembled, which removes the `$d` symbols. Every byte of every executable section
   is then decoded as an instruction. `.inst`, `.word` and "undefined" are rejected.
3. **Every executable section is checked.** Production is now linked with
   `-z separate-code -z noexecstack`. Before this, `.rodata` sat in the `R E` segment,
   which is a real finding beyond your list. The scan rejects any non-`.text` section
   in an executable `LOAD` segment.
4. **Self-test.** Besides 25 forbidden forms, it builds 4 executables that must be
   flagged:
   - unreachable SDOT after `exit`
   - SDOT as `.word` data in `.text`
   - AESE as `.word` data in `.text`
   - `.rodata` in an executable segment (`-z noseparate-code`)

   The allowed set must pass, including non-executable `.rodata` that contains an SDOT
   encoding.

This self-test caught a **bug in the scanner itself**. The awk segment table started
from an unset counter, which as a subscript is `""` rather than `0`, so segment 0 was
never checked. It is fixed and commented.

Runtime execution under `qemu-aarch64 -cpu cortex-a53` is kept as an extra layer: SIGILL
on SDOT, verified in M0. The allow/deny policy is written down in ARCHITECTURE.md
("Instruction-set policy") so it can be re-reviewed as new instructions appear in
Milestone 2+.

**Stated limit (not a defect):** the scan is a denylist, so it is only as complete as
its list. A full allowlist proof is out of scope until NEON kernels arrive. We ask that
the list be re-reviewed then.

---

### Required corrections from your report

1. Fix M1-01 and add the FIFO regression: **done**.
2. Reconcile M1-02 and write contracts for P1–P3: **done** (above, and ARCHITECTURE.md).
3. Resolve the M0 gate findings: **done** (`milestone-00-responses.md`).
4. Provide one candidate SHA with plan, build rules, harness/corpus, ISA checker and
   results. The candidate SHA is in the review request. Dev-only C objects are not in
   the production link: `$(BIN)` depends only on `$(LIB_OBJ) build/obj/main.o`, all
   assembled from `src/asm/*.s`.
5. Independent execution of the full candidate suite: **requested** in this review round.

### Mutation test (test-suite strength)

`tools/mutation_test.py` injects one deliberate bug per mutant into the production
assembly. It then runs unit, fault and CLI on a scratch copy and counts the mutant as
killed only if some suite fails or times out.

- **First run (before these fixes): 18/19 killed.** The 19th could not run: its pattern
  was ambiguous (it matched both the `PLACE` and `SKIP` macros), which was a script
  error. **No mutant survived.**
- **At the candidate: 20/20 killed, 0 survived.** Every mutant was killed:

  | Killed by | Mutants |
  | --- | --- |
  | unit, cli | accept trailing data; dim % n_heads; odd head_size; unchecked cumulative offset add; \|INT32_MIN\| vocab; ctx > seq_len |
  | unit, fault, cli | forgotten RoPE table |
  | unit | swapped w2/w3; header read before size check; clobbered x27/x28; 16-byte buffer alignment; unchecked parse_u64; arena past its end |
  | fault | no fstat EINTR retry; zero-progress spin; wrong partial-write offset |
  | unit, fault | fd leak; mapping leak on failure |
  | unit (timeout), cli | dropped O_NONBLOCK |
  | cli | summary on stdout |

  Note: a first rerun was stopped part-way and discarded. A command error on our side
  deleted the regenerable `build/` directory, including the models that run was reading.
  Its partial results were not used. The figures above come from a complete rerun
  against freshly regenerated models.
