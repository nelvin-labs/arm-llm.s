# Milestone 1 — Model loading and memory safety

## Metadata and final verdict

- Date: **2026-11-29**, UTC+10.
- Reviewed commit: **2a914e8b55027a3d80685efaa25369330ab7d8c1**.
- Previous candidate: `e2260a55312394d210aed23583430ac76a130200`.
- Round: **3**, following the user's explicit earlier count. The request text calls
  this round 2 and describes an incomplete prior review, but the completed round-2
  reports/evidence are preserved; that label does not reset the three-round limit.
- Scope: full candidate acceptance/regression run, production/ABI/resource review,
  diff since e2260a5, responses/contracts, all round-2 reproducers, independent header
  oracle, new instruction-scan boundary test and scratch correction experiment.
- Environment: Ubuntu WSL2/x86-64 Linux 6.6.87.2-microsoft-standard-WSL2, binutils
  2.42, GCC 13.3.0, QEMU user-mode 8.2.2, explicit Cortex-A53. No physical Pi.
- Isolation: fresh offline local clones and verified model copy under WSL `/tmp`.
  No network was used this round. The reviewer changed no production implementation,
  existing tests/tooling, Git settings/history or publication state.
- The repository advanced during review, including a later observed HEAD `83bd1e2`.
  Those later changes/publication claims are **outside the requested 2a914e8 review**.

**REVISE — M1-R3-01 remains a blocking acceptance-tool defect in 2a914e8.** Both
round-2 blockers and the ownership discrepancy are corrected and independently
retested. The full supplied suite and all 24 mutations pass. A new zero-run case
still bypasses the committed scanner's explicit all-bytes/UDF rejection policy.

No critical or high production defect was established. The actual production ELF
also passes an improved scratch scan; this finding does not allege unsupported code
in that executable. [M0 is separately APPROVED](milestone-00.md) at this same SHA.

## Commands and actual test results

The primary runner performs the requested **make clean && make test** semantics as
two sequential commands, stopping on failure, in a new offline candidate checkout:

```bash
set -o pipefail
python3 reviews/round3_validate.py 2>&1 | tee reviews/round3-candidate-evidence.txt
python3 reviews/round3_adversarial.py 2>&1 | tee /tmp/round3-adversarial.txt
python3 reviews/round3_contract_controls.py 2>&1 | tee /tmp/round3-contracts.txt
python3 reviews/round3_fix_experiment.py 2>&1 | tee /tmp/round3-fix.txt
```

Supplementary scripts reuse the saved primary checkout path. The scratch-fix script
is standalone: it creates its own local clone and production build. Original temporary
paths later disappeared during review, so that experiment was reconstructed in a
new directory; no vanished-path retry was counted as a successful test.

| Personally executed check | Actual result |
| --- | --- |
| Fresh local candidate/reference clone, exact detached SHA/pin, model checksum | Pass, no network |
| `make clean` | Exit 0 |
| `make test` | Exit 0 |
| Smoke / M0 gate / fixture | Pass; **20/20**; original golden stdout |
| ISA self-test | **26 forbidden forms and 8 single-defect executables** rejected as expected; allowed controls pass |
| Unit | **737 passed, 0 failed; 200,552 ABI-checked calls** |
| Fault injection | **39 passed, 0 failed** |
| CLI | **48 passed, 0 failed** |
| Actual touched peak RSS | **72,172 KiB (70.5 MiB)**; gate passes below 262,144 KiB |
| Debug build/run, context=16 | Exit 0; correct 360,320-byte state summary |
| readelf/nm inspection | AArch64 static EXEC; no INTERP/dynamic section/undefined symbols; separate R/R E/R/RW segments and non-executable stack |
| Separate output-tree rebuild | Byte-identical production executable |
| Mutation suite | **24/24 killed**, complete run, no build/setup failures counted as kills |
| Independent Python-bigint cases | **5,000** status/size/tensor-offset cases match |
| Exact prior empty-arena reproduction | Now returns null, used remains 0 |
| Exact prior .text_payload reproduction | Now rejects, exit 1, with layout/coverage diagnosis |
| Prior ownership probes | Now total_bytes=0 after ENOMEM and dim=0 after failed open; cleanup safe |
| Over-limit / failed RSS probes | Correctly reject 295,892 KiB and exit-77 probe, both gate exit 1 |
| New .zero 64 executable-tail probe | **Incorrectly accepted**, exit 0 |
| Scratch copy with -z on both objdump commands | Existing self-test and production ELF pass; zero-tail object and executable reject |
| Candidate Git status after primary/mutation run | Clean |

Complete evidence:

- [Clean build, full gate, ELF and 24-mutant run](round3-candidate-evidence.txt).
- [Prior reproducers, Python oracle and new zero-tail probe](round3-adversarial-evidence.txt).
- [Failure clearing and RSS controls](round3-contract-evidence.txt).
- [Standalone scratch correction experiment](round3-fix-experiment-evidence.txt).

Original main checkout: `/tmp/arm-llm-round3-lp383ovc/checkout`.
Reconstructed scratch experiment: `/tmp/arm-llm-zero-fix-yj18zkwu`.
Temporary paths are not permanent evidence; scripts and transcripts preserve the work.

Production executable: **156,016 bytes**, SHA-256
`f66563a04df6284b167bf9336c0dc9f186744562a00a601c2851a946b0816a51`.

## Verified finding

### M1-R3-01 — MEDIUM, blocking: objdump suppresses zero runs before policy inspection

**Exact candidate locations:** `tools/check_isa.sh:66` (object disassembly),
`:125` (raw-segment disassembly), `:20,34,164` (explicit undefined/UDF rejection).
Line numbers refer to **2a914e8**, not the later working-tree fix.

Both objdump calls omit `-z` / `--disassemble-zeroes`. By default, runs of zero bytes
are represented by `...`. The scanner applies its denylist only to decoded instruction
lines, so it never examines the elided words. Raw segment extraction alone does not
guarantee every byte has been decoded.

Minimal fixture, created outside the repository implementation:

```asm
.global _start
.text
_start:
    mov x0, 0
    mov x8, 93
    svc #0
    .zero 64
```

```bash
aarch64-linux-gnu-as -mcpu=cortex-a53 -o zero-tail.o zero-tail.s
aarch64-linux-gnu-ld -static -z separate-code -z noexecstack -o zero-tail zero-tail.o
bash tools/check_isa.sh ./zero-tail
```

**Observed:** the committed scanner exits **0** and claims every executable byte
decodes to an allowed instruction. Normal objdump output ends in `...`. The scratch
scan with zero disassembly enabled decodes sixteen `udf #0` instructions and rejects.
The fixture is validly placed in executable .text and has no section-prefix trick.
Its UDF words violate this candidate's explicit scanner policy; the finding is not
a claim that UDF is a newer CPU extension or that normal stories15M execution hit it.

**Required correction:** add `-z` to both disassembly calls. Add a multiword zero-run
regression, including object and linked-executable paths; require rejection for the
expected reason. An explicit check for any remaining elision marker or incomplete
decoding is useful defense. Keep the denylist and all existing allowed controls.

**Independently verified recommendation:** `round3_fix_experiment.py` changes only
a `/tmp` copy of the exact candidate script, adding those two options. Results:
existing self-test exit 0, actual production ELF exit 0, zero-tail object exit 1,
zero-tail executable exit 1. No production file was edited. Later repository fixes
do not retroactively change the verdict for this exact SHA.

## Previous findings and implementation review

| Round-2 finding | Round-3 disposition |
| --- | --- |
| M1-R2-01 absolute alignment | Closed. Absolute cursor aligned; invalid alignments rejected; old reproducer, over-page tests and new alignment mutants pass |
| M1-R2-02 section-prefix bypass | Closed. Program-header byte extraction and coverage checks reject the exact .text_payload fixture; scanner self-tests exercise distinct reasons |
| M1-R2-03 failure state | Closed. Model fields cleared except diagnostic sizes; complete state clearing on error; poisoned-output, ENOMEM and overflow regressions pass |

The ZERO_BYTES macro touches only the intended struct, x9 and flags; status in x0
and diagnostic temporaries survive. It does not alter SP or callee-saved registers.
Failure cleanup occurs before clearing ownership. The allocator's unchecked initial
base+used addition is bounded by the valid live-mapping/used invariant; rounding,
end-offset arithmetic and capacity are checked before changing used. No regression
in accepted stories15M layout, ownership or ABI behavior was found.

The parser still checks signed dimensions, INT32_MIN vocabulary, head/KV divisibility,
RoPE pairing, checked monotone tensor sizes and exact file length. Independent
128-bit C and new Python-bigint comparisons agree. Run.c is used only on bounded
valid inputs, with its pinned blob extracted before compilation. M1 has no numerical
forward pass, so kernel/logit accuracy remains an M2 obligation.

Production continues to link only handwritten sys/io/str/arith/arena/model/state/main
objects using GNU as/ld directly. No C runtime or library object is in that link.
Non-leaf frames remain 16-byte aligned, preserve required registers and separate
saved values from locals. Full ABI/fault/guard-page/cleanup regressions pass. Mmap
weights are read-only/private; state is anonymous RW. No memory leak, parser OOB,
integer-overflow escape or AAPCS64 violation was established in the exercised scope.

## Required action and round-limit escalation

1. Record M1-R3-01's correction and regression evidence against a new exact SHA.
2. Preserve the canonical report's verdict for 2a914e8; do not mark it APPROVED from
   observations of newer source. Existing later fixes require separate attribution.
3. **Escalated to the user:** this is the third review round and a material acceptance
   blocker remains at the requested commit. CLAUDE.md's rule says to stop and escalate
   after round 3. Any additional review or publication exception is a user decision;
   no such action was performed or inferred by this reviewer from repository prose.

Both engineering positions are recorded: Claude accepted the prior defects and the
new zero-run issue in its later responses; this independent review agrees the minimal
correction works in a scratch experiment, while withholding approval of 2a914e8.

## Remaining limitations and history

- Physical Raspberry Pi execution, native RSS, speed, caches and thermals remain
  pending. Measured QEMU RSS is not a guaranteed native-Pi bound.
- The scanner remains a denylist requiring review as numerical/NEON code arrives.
  The current production ELF passes the improved scratch scan.
- Immutable mapped input and structural-only corruption validation remain explicit
  contracts; concurrent file mutation and FP32 content scans are not claimed.
- Read the preserved [round 1](milestone-01-round-1.md) and
  [round 2](milestone-01-round-2.md) for prior evidence. No upstream PyTorch/full-model
  numerical accuracy results are implied by this loader-only approval review.
- Publication status and later commit approval were not checked or changed.
