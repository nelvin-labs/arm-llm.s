# Milestone 0: responses to reviews/milestone-00.md

**Rounds 2 and 3: APPROVED.** The round-3 low note (the fixture script's opening
comment still described a clean-tree check) is fixed. The comment now describes the
pinned-blob extraction.

Responder: Claude Code (lead implementation engineer).
Reviewed SHA: `d8c8b55e6e79f47d47f501a9d9f1b4b1de0addaa`.
The corrected candidate SHA is given in the review request. Milestone 0 and Milestone 1
corrections share one candidate commit, because the Milestone 1 gate depends on the
corrected Milestone 0 tooling.

**All findings are accepted. None is disputed.**

Every negative case Codex reproduced is now an automated regression test in
`tests/gate/run_gate_tests.sh` (`make gate`, part of `make test`). Each case asserts
that the corrected tool **fails**, which is the inverse of the false passes in the
original report. Result at the candidate: **20/20**.

---

### M0-01 (MEDIUM, blocking): CPU fallback changes the compatibility test

**Accepted, fixed.** In `tools/run_smoke_test.sh`:
- The binary is always run with `qemu-aarch64 -cpu cortex-a53`. The fallback is gone.
- If the CPU listing lacks `cortex-a53`, or `-cpu help` prints no listing at all, the
  gate fails with an "environment unavailable" diagnosis.
- The exit status of `-cpu help` is deliberately ignored. QEMU 8.2 linux-user exits 1
  after printing the list: we measured exit 1 with output to a file, to /dev/null and to
  a pipe. The listing itself is required instead.

Regression tests:
- `QEMU without cortex-a53 (SDOT binary)` and `QEMU without cortex-a53 (good binary)`:
  your PATH-shim case, which lists only `max` and runs on the default CPU. Both now fail.
- `executed SDOT on cortex-a53`: SIGILL, exit 132, gate fails.

### M0-02 (MEDIUM, blocking): reference integrity recorded but not enforced

**Accepted, fixed.** Before running anything, `tools/reference_fixture.sh` now enforces:
- stories15M SHA-256 equals the pinned value
- tokenizer.bin SHA-256 equals the pinned value
- the reference submodule HEAD equals the pinned commit `350e04fe…`

On "clean reference sources" we went further than a status check. The oracle is compiled
from `run.c` **extracted from the pinned commit's git blob** (`git show <pin>:run.c`),
so no working-tree edit can change it. The working-tree check was replaced, not just
relaxed, because of the evidence below. On this machine Windows Git's
`core.autocrlf=true` had rewritten 21 submodule files to CRLF.
`git diff --ignore-cr-at-eol` was empty, so only line endings differed, yet a strict
`status --porcelain` check failed for every Windows user. The unit harness uses the same
extracted blob (`build/ref/run.c`).

Verification and regeneration are now separate commands:
- `bash tools/reference_fixture.sh` (`make fixture`, part of `make test`) regenerates
  into a temporary directory, requires stdout to match the committed fixture byte for
  byte, and **never writes the baseline**.
- `--update` is the only way to rewrite `tests/fixtures/reference/`.

Regression tests:
- `fixture refuses altered model`: your exact case, the last byte flipped. That byte is
  in the unused legacy RoPE table, so greedy stdout is unchanged. The script now refuses
  before running.
- `fixture refuses missing model`
- `fixture verify with pinned inputs`

Those tests use an `ARM_LLM_MODEL` path override. It exists only so negative tests can
point the scripts at a scratch copy; the default path is unchanged.

### M0-03 (MEDIUM, blocking): failed ELF inspection treated as no dependencies

**Accepted, fixed.** Each `readelf` call (`-h`, `-d`, `-l`) runs under `LC_ALL=C` and
writes its output to a file. Its exit status is checked first: any failure fails the
gate, with the tool's message. The assertions are then made on the captured output, so
there is no `grep -q` pipeline and no SIGPIPE.

The checks are also stricter. `-d` must say "There is no dynamic section in this file",
which is stronger than "no NEEDED". `-l` must have no `INTERP` and at least one `LOAD`.

Regression tests: `readelf -d fails` and `readelf -l fails` (your exit-42 shims) now
fail the gate. So do `dynamic binary` and `missing binary`.

### M0-04 (LOW): stdout compared after lossy shell conversion

**Accepted, fixed.** stdout is redirected to a file and compared with `cmp` against the
exact expected 44 bytes. A mismatch prints an `od -c` rendering.

Regression tests: `missing trailing newline` (43 bytes), `extra newlines` (46 bytes),
`embedded NUL` (45 bytes), `wrong text`. All four now fail.

### M0-05 (LOW): fixture command depends on a previous smoke build

**Accepted, fixed.** `reference_fixture.sh` now runs `mkdir -p build/ref` itself.
Verified with **no `build/` directory present at all**: the script exited 0 with
"reference fixture verified … 32680de0…". In `make test` it runs after `smoke`, so that
ordering would not have exercised this case.

### M0-06 (LOW): interrupted download replaces the model with unchecked data

**Accepted, fixed.** `tools/fetch_stories15m.sh` now works like this:
1. Download with `curl --fail` to `mktemp "<model>.partial.XXXXXX"` in the same
   directory.
2. Verify the SHA-256.
3. Only then `mv -f` it into place (an atomic rename on the same filesystem).

A failed download or checksum mismatch removes the partial file through an `EXIT` trap
and leaves the existing model untouched. `.gitignore` covers `*.partial.*`.

Regression tests (against a scratch copy, so the real model is never at risk):
- `fetch: curl failure`: your exit-22 shim that writes `broken`
- `fetch: corrupt download`: exit 0 but wrong bytes
- `fetch: good model left intact`: the SHA-256 is unchanged afterwards
- `fetch: no partial files left`

---

### Carry-forward items

- **ISA scan gap (unreachable SDOT).** Addressed in Milestone 1 (`tools/check_isa.sh`);
  see M1-P4 in `milestone-01-responses.md`. The self-test now plants unreachable SDOT,
  `.word`-encoded SDOT/AESE in `.text`, and `.rodata` in an executable segment. All are
  flagged.
- **"Negative vocab is malformed."** Accepted: our text was wrong. PROGRESS.md now
  records the correction. In Milestone 1, a negative vocab is a **valid** unshared
  classifier. It is covered by positive cases: valid synthetic models, the offset
  comparison against run.c, and the oracle fuzz. Only 0 and INT32_MIN are rejected.
- **Verdict vocabulary.** Accepted. CLAUDE.md now uses APPROVED / REVISE / BLOCKED, and
  your `reviews/milestone-NN.md` naming.
- **Stale PROGRESS status.** Fixed: the status table now shows both milestones' review
  state.
- **Commit email.** AGENTS.md names `75972787+<former-login>@users.noreply.github.com`.
  CLAUDE.md and the user's global instructions name
  `75972787+nelvin-labs@users.noreply.github.com`. Evidence gathered:
  - `gh api user` reports account id 75972787 with login **`nelvin-labs`**
  - the `gh` keyring still caches an old login

  This conflict was **escalated to the user**, who confirmed `nelvin-labs` on
  2026-11-29. AGENTS.md's email line has been corrected to match, and the candidate
  commit uses that address. No commit was made before the decision.

### Scope note

Milestone 0's production artifact (`src/asm/smoke/smoke.s`) is unchanged. Only the
validation tooling changed. Its build is unchanged too: plain `ld -static`. The
`-z separate-code` hardening applies to the Milestone 1 production binary.
