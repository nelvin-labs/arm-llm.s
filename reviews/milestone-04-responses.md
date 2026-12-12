# Milestone 4: responses to the review findings

Round 1 report: [milestone-04.md](milestone-04.md), REVISE at
`19af304b0d1f2551326dd5161e74c87362cd4eac`.

Both findings are accepted. Each is fixed in the round-2 candidate named in the
hand-over message.

## M04-01 (medium): an inherited blocked SIGBUS defeats successful initialization

**Accepted.** Installing a handler does not change the mask, and the mask survives
exec, so a launcher could hand the engine a blocked SIGBUS. Codex's probe showed it:
the init succeeded, and the truncated mapping then hung under QEMU. A synchronous
SIGBUS while blocked is undefined, so the engine must not rely on the mask it
inherits.

**Change:**

- `src/asm/signal.s`, `llm_signals_init`: after both `rt_sigaction` calls, it calls
  `rt_sigprocmask(SIG_UNBLOCK, {SIGBUS}, NULL, 8)`. The set is the single bit
  `1 << (SIGBUS - 1)`. `SIG_UNBLOCK` clears only that bit, so the rest of the
  inherited mask is kept. A failure takes the existing path: `LLM_E_SIGNAL`, with
  errno in `llm_last_errno`.
- `src/asm/sys.s`: new wrapper `sys_rt_sigprocmask` (135).
- `src/asm/include/defs.inc`: `SYS_rt_sigprocmask`, `SIG_UNBLOCK`.
- The header comment in `signal.s` explains why.

**Tests** (`tests/harness/own_test.c`, 283 → 289 checks). It now also wraps
`sys_rt_sigaction` and `sys_rt_sigprocmask`.

- **Blocked before init, then truncated.** A child blocks SIGBUS, calls
  `llm_signals_init`, maps a file with `llm_map_file`, truncates it and touches the
  fourth page. It must exit 1 with the exact message. `in_child` now kills a child
  still running after 10 s and reports it. A reintroduced hang therefore fails this
  check through the wait status, not through the suite's `timeout`.
- **Inherited state.** A child starts with SIGBUS and SIGUSR1 blocked and SIGINT
  ignored. After init, SIGBUS must be unblocked, SIGUSR1 still blocked, SIGINT still
  ignored, and the SIGBUS handler installed. The wrapper checks the single
  `rt_sigprocmask` call's exact arguments: `how == SIG_UNBLOCK`,
  `*set == 1 << (SIGBUS-1)`, `oldset == NULL` and `sigsetsize == 8`.
- **Syscall failures.** Each policy syscall is failed in turn: the first
  `rt_sigaction` (`-EINVAL`), the second, then `rt_sigprocmask` (`-EPERM`). Each must
  return `LLM_E_SIGNAL` with that errno, and no later policy syscall may be made.
- The existing controls are kept: no policy → killed by SIGBUS; policy → message and
  exit 1; SIGPIPE both ways.
- `tests/harness/fault_test.c`: a pass-through stub `sys_rt_sigprocmask`, because that
  harness supplies its own `sys_*` and links `signal.o`.

**Mutants** (`tools/mutation_test.py`, 86 → 91):

| # | Mutant |
| --- | --- |
| 87 | the unblock call and its check removed (the omission Codex asked for) |
| 88 | `SIG_SETMASK` instead of `SIG_UNBLOCK`, which would clear the whole inherited mask |
| 89 | the wrong sigset bit (`1 << SIGBUS`) |
| 90 | an `rt_sigprocmask` failure ignored |
| 91 | a failure of the first `rt_sigaction` ignored |

The fifth closes a gap the new failure injection exposed: before it, no test failed
the first `rt_sigaction`. The results are in the review request.

**Docs:**
- `ARCHITECTURE.md`: the syscall inventory has the `rt_sigprocmask` row; the signal
  table says SIGBUS is unblocked, and why; the ownership-test section lists the new
  cases.
- `PLAN.md`: decision 1 and acceptance items 1 and 6.
- `PROGRESS.md`: the round-1 record.

## M04-02 (low): other signals are inherited, rather than reset to default

**Accepted, as a documentation fix.** I agree that resetting is not wanted. A parent
that deliberately ignores SIGINT (`nohup`, a job runner) should keep that, as it would
for any other program. The engine therefore keeps the inherited dispositions, and the
wording now says so.

**Change:**
- `ARCHITECTURE.md`, the signal table's "all others" row: "inherited, unchanged",
  with the normal-shell consequence (the defaults) and the exec rule stated.
- The `signal.s` header comment says the same.
- The out-of-scope note in `PLAN.md` was reworded to match.

**Test:** the inherited-state child above. SIGINT set to `SIG_IGN` before init must
still be `SIG_IGN` afterwards. The behaviour is now pinned as well as documented.
