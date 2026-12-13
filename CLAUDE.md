# Project constraints: arm-llm.s

A from-scratch LLM inference engine (llama2.c / stories15M architecture), targeting
ARMv8-A specifically on the Cortex-A53 (Raspberry Pi 3 Model A+).

## Target hardware (corrected 2026-11-30; earlier documents said Pi 3 Model B)

- **Raspberry Pi 3 Model A+.** Broadcom BCM2837B0 SoC, quad-core Cortex-A53 at
  1.4 GHz, **512 MB RAM**.
- The BCM2837B0 has the same Cortex-A53 cores and instruction set as the BCM2837:
  ARMv8.0-A with AdvSIMD and CRC32, and no crypto extension. Every instruction
  constraint below is unchanged.
- **Memory budget.** 512 MB is shared with the kernel, the OS and the GPU memory split.
  - The engine's native peak RSS must stay **≤ 128 MiB**. stories15M needs about
    62 MiB: 58 MiB of weights plus about 3.6 MiB of state at context 256.
  - The QEMU RSS gate (`make rss`) fails at ≥ 128 MiB, including QEMU's own roughly
    8 MiB.
  - Models whose FP32 weights do not fit this budget (stories42M at about 160 MiB,
    stories110M at about 420 MiB) are out of scope until the INT8 milestone.
- **Benchmarks.** Record the board model, the ARM clock, temperature and throttle state
  for every run (see PLAN.md, Milestone 6). The BCM2837B0 drops from 1.4 GHz to
  1.2 GHz at its 60 °C soft limit, so unmonitored runs are not comparable.

## Hard architecture constraints (production executable)

- Target: ARMv8-A, Cortex-A53 specifically. Assemble with `-mcpu=cortex-a53`.
- The production executable is **entirely handwritten AArch64 assembly**.
- No libc, libm, external numerical libraries, Python runtime, or compiled C/C++ may be
  linked into the production executable.
- No instructions unavailable on the Cortex-A53: no SDOT, UDOT, SVE, SME, I8MM.
- Follow AAPCS64 calling conventions, stack alignment, and register preservation rules.
- Single-threaded inference first; multicore only after correctness/performance baselines
  are established.
- C, Python, QEMU, and other dev tools are permitted **only** for testing, reference
  implementations, offline model prep, and benchmarking — never in the shipped binary.

## Build/test environment

- Host is Windows 11; there is no native AArch64 toolchain or assembler on the Windows
  side. **WSL2 Ubuntu 24.04 is the build and test environment** for all cross-compilation,
  assembly, and QEMU user-mode emulation. Run `make` targets from a WSL shell inside this
  project directory (a Windows-side checkout is reachable from WSL under `/mnt/c/...`).
- Assemble/link the production code with direct GNU binutils
  (`aarch64-linux-gnu-as -mcpu=cortex-a53`, `aarch64-linux-gnu-ld -static`), not the `gcc`
  driver.
- QEMU user-mode emulation (`qemu-aarch64`) validates **functional** correctness only —
  syscalls, control flow, ELF shape. It does not validate Cortex-A53 timing/performance.
  Native Raspberry Pi 3 Model A+ hardware validation is a separate, explicitly tracked
  status (see PROGRESS.md) and must never be conflated with QEMU results.
- Installing privileged packages (apt) in WSL requires a sudo password Claude does not
  have; the user runs those commands themselves.

## Reference implementation

- Numerical/behavioral reference is `karpathy/llama2.c`, vendored as a git submodule at
  `reference/llama2.c`, pinned to a specific commit (see PROGRESS.md for the SHA). Pin
  changes are deliberate, not automatic `git submodule update --remote`.
- `stories15M.bin` is downloaded from a pinned Hugging Face revision (see
  `tools/fetch_stories15m.sh`) and its SHA-256 is verified against a recorded known-good
  value before use; a mismatch is a hard failure, not a warning.
- `tokenizer.bin` comes from inside the pinned llama2.c submodule — never downloaded
  separately.
- Reference generations for differential testing use greedy decoding (temperature 0), a
  fixed prompt, and an explicit generation length — never relying on an implicit default.

## Git

- Local repo-only identity: `75972787+nelvin-labs@users.noreply.github.com`. Never modify
  global git config. Never push.
- No Claude or Codex attribution in commit messages or PR descriptions.

## Working style

- Work in small, verifiable milestones (see PLAN.md). Compile, test, fix, document, then
  commit — never skip a failing test to mark a milestone complete.
- Do not start implementing a milestone's follow-on work before its own gate
  (e.g. `make smoke`, a differential test suite) passes.

## Milestone review workflow (Codex is the independent engineering reviewer)

Every milestone follows these steps in order:

1. **Plan.** Write the milestone's implementation plan in PLAN.md: scope, design
   decisions, acceptance criteria, and the tests that will prove them.
2. **Implement and test.** All of the milestone's tests must pass locally.
3. **Candidate commit.** Create a local commit marked as a review candidate. **Do not
   push it.**
4. **Request review.** Write the request to `reviews/milestone-NN-review-request.md`,
   then tell the user. **The user runs the review in their own Codex session.** Claude
   does not invoke Codex for milestone reviews. Codex reviews the exact candidate SHA
   following `AGENTS.md`:
   - it runs the tests independently
   - it writes or updates its report as `reviews/milestone-NN.md` (two-digit N)
   - the verdict is **APPROVED**, **REVISE** or **BLOCKED**, and findings are graded
     critical/high/medium/low with file/line and reproduction steps

   The request names the candidate SHA, the plan, the acceptance criteria, the test
   commands and their actual results, and the responses file. A review that did not
   complete, or a report that does not name the candidate SHA, does not count.
5. **Read the report** in `reviews/`.
6. **Resolve findings.** Investigate every finding and fix each valid blocking one.
   **Never dismiss a Codex finding automatically.** Answer every finding, valid or
   not, in `reviews/milestone-NN-responses.md`: what changed, where, and which test
   proves it. If you disagree, record your technical reasoning and supporting evidence
   (a test, a measurement, a spec reference) there.
7. **Re-test.** Re-run every test the fixes affected; when unsure, run the full suite.
8. **Re-review.** Request another review of the corrected candidate. Include the previous
   report and the responses file so Codex can check how each finding was handled.
9. **Publish only after approval.** Finalise the docs (PROGRESS.md, PLAN.md, README.md,
   ARCHITECTURE.md), commit, check that `origin` is still the public repository
   `github.com/nelvin-labs/arm-llm.s` (`gh repo view --json visibility` shows
   **PUBLIC**), then push `master` only. Everything pushed is public, so re-check
   new review logs for personal paths and host names before committing them. The
   local `private-history` branch holds the pre-publication history: never push it.

Rules:

- Never push, and never start the next milestone, while the current milestone lacks an
  APPROVED verdict at its exact candidate SHA.
- Keep the review/fix loop bounded: **at most 3 review rounds per milestone.** If round 3
  still has unresolved blocking findings, or Codex and Claude still disagree on a
  material point, stop and escalate to the user with both positions and the evidence.
- Escalate real blockers (missing hardware, privileged installs, an ambiguous
  requirement) to the user rather than working around them.
- Review reports and responses are committed with the milestone. They are the audit
  trail.
