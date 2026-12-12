# Project constraints: arm-llm.s

A from-scratch LLM inference engine (llama2.c / stories15M architecture), targeting
ARMv8-A specifically on the Cortex-A53 (Raspberry Pi 3 Model B).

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
  project directory (reachable from WSL at `/mnt/c/.../arm-llm.s`).
- Assemble/link the production code with direct GNU binutils
  (`aarch64-linux-gnu-as -mcpu=cortex-a53`, `aarch64-linux-gnu-ld -static`), not the `gcc`
  driver.
- QEMU user-mode emulation (`qemu-aarch64`) validates **functional** correctness only —
  syscalls, control flow, ELF shape. It does not validate Cortex-A53 timing/performance.
  Native Raspberry Pi 3B hardware validation is a separate, explicitly tracked status (see
  PROGRESS.md) and must never be conflated with QEMU results.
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
4. **Request review.** Run Codex read-only from the repo root and save its full report as
   `reviews/milestone-<N>-round-<R>.md`:
   `codex exec --sandbox read-only --ephemeral - < request > reviews/milestone-<N>-round-<R>.md`
   The request names the candidate commit, the milestone plan, the acceptance criteria,
   the test commands and their actual results. It asks for a verdict
   (APPROVED / CHANGES REQUESTED) and findings ranked by severity, each with a file,
   line and concrete failure scenario. Check the exit status. An empty or truncated
   report does not count as a review.
5. **Read the report** in `reviews/`.
6. **Resolve findings.** Investigate every finding and fix each valid blocking one.
   **Never dismiss a Codex finding automatically.** If you disagree, record your
   technical reasoning and supporting evidence (a test, a measurement, a spec reference)
   in `reviews/milestone-<N>-responses.md`, next to the finding it answers.
7. **Re-test.** Re-run every test the fixes affected; when unsure, run the full suite.
8. **Re-review.** Request another review of the corrected candidate. Include the previous
   report and the responses file so Codex can check how each finding was handled.
9. **Publish only after approval.** Finalise the docs (PROGRESS.md, PLAN.md, README.md,
   ARCHITECTURE.md), commit, check that `origin` is still
   `github.com/nelvin-labs/arm-llm.s` and still **PRIVATE**
   (`gh repo view --json visibility`), then push.

Rules:

- Never push, and never start the next milestone, while the current milestone lacks an
  approving review.
- Keep the review/fix loop bounded: **at most 3 review rounds per milestone.** If round 3
  still has unresolved blocking findings, or Codex and Claude still disagree on a
  material point, stop and escalate to the user with both positions and the evidence.
- Escalate real blockers (missing hardware, privileged installs, an ambiguous
  requirement) to the user rather than working around them.
- Review reports and responses are committed with the milestone. They are the audit
  trail.
