#!/usr/bin/env python3
"""Mutation test for the Milestone 1 test suite (dev-only).

Each mutant is one deliberate bug in the production assembly. For each mutant, the
tree is copied into a scratch directory, the bug is applied, and the unit,
fault-injection and CLI suites are run there. A mutant is "killed" if any suite fails
(including a hang caught by the timeout); a surviving mutant means a test gap.

usage: mutation_test.py <repo_root> <generated_models_dir> <scratch_dir>
"""
import concurrent.futures
import os
import shutil
import subprocess
import sys
from pathlib import Path

MUTANTS = [
    ("model.s", "    b.hi    .Lp_trailing\n", "", "accept trailing data"),
    ("model.s", "    cbnz    x9, .Lp_heads\n", "", "accept dim % n_heads != 0"),
    ("model.s", "    tbnz    x12, #0, .Lp_head_odd\n", "", "accept odd head_size"),
    ("model.s", "    SKIP    x10                                     // freq_cis_imag\n", "",
     "forget one legacy RoPE table"),
    ("model.s", "    PLACE   M_W2, x10\n    PLACE   M_W3, x10\n",
     "    PLACE   M_W3, x10\n    PLACE   M_W2, x10\n", "swap w2/w3 offsets"),
    ("model.s", "    str     x9, [x21, #\\field]\n    CKADD   x14, x14, x15, .Lp_overflow\n.endm",
     "    str     x9, [x21, #\\field]\n    add     x14, x14, x15\n.endm",
     "unchecked cumulative offset add"),
    ("mapfile.s", "    bl      sys_fstat\n    cmn     x0, #EINTR\n    b.eq    2b\n",
     "    bl      sys_fstat\n", "no fstat EINTR retry"),
    ("model.s", "    cmp     x20, #HEADER_BYTES\n    b.lo    .Lp_too_small",
     "    cmp     x20, #0\n    b.lo    .Lp_too_small", "read header before size check"),
    ("model.s", "    mov     x9, #INT32_MAX\n    cmp     x27, x9", "    mov     x9, #-1\n    cmp     x27, x9",
     "accept |INT32_MIN| vocab"),
    ("mapfile.s", "    bl      sys_close\n", "", "leak the fd"),
    ("model.s", "    bl      sys_munmap\n    str     xzr, [x20, #M_MAP_BASE]\n.Lo_done:",
     "    str     xzr, [x20, #M_MAP_BASE]\n.Lo_done:", "leak the mapping on parse failure"),
    ("model.s", "    ldp     x27, x28, [sp, #80]\n    ldp     x25, x26, [sp, #64]",
     "    ldp     x25, x26, [sp, #64]", "clobber x27/x28 (AAPCS64)"),
    ("mapfile.s", "O_CLOEXEC | O_NONBLOCK | O_NOCTTY) & 0xffff", "O_CLOEXEC | O_NOCTTY) & 0xffff",
     "drop O_NONBLOCK (FIFO hang)"),
    ("include/defs.inc", ".equ BUF_ALIGN,         64", ".equ BUF_ALIGN,         16",
     "16-byte buffer alignment"),
    ("state.s", "    ldr     x3, [x0, #M_SEQ_LEN]\n    cmp     x1, x3\n    b.hi    .Lsb_ctx\n",
     "    ldr     x3, [x0, #M_SEQ_LEN]\n", "accept ctx > seq_len"),
    ("io.s", "    b.eq    2f\n", "", "spin on zero-progress write"),
    ("io.s", "    add     x20, x20, x0\n", "", "resume partial write at wrong offset"),
    ("str.s", "    CKMUL   x0, x0, x4, x5, 9f\n", "    mul     x0, x0, x4\n",
     "unchecked overflow in parse_u64"),
    ("arena.s", "    cmp     x5, x7\n    b.hi    1f\n", "", "arena alloc past its end"),
    ("arena.s", "    add     x3, x6, x3              // current address; base+used lies inside the mapping\n",
     "", "align the offset, not the address"),
    ("arena.s", "    tst     x2, x4\n    b.ne    1f                      // not a power of two\n", "",
     "accept non-power-of-two alignment"),
    ("model.s", "    ZERO_BYTES x20, MODEL_BYTES, x9\n    str     x10, [x20, #M_FILE_SIZE]",
     "    str     x10, [x20, #M_FILE_SIZE]", "stale model fields after failed open"),
    ("state.s", "    cbz     x0, 9f                  // on failure the whole state is zero: no stale pointers\n    ZERO_BYTES x21, STATE_BYTES, x9\n",
     "", "stale state fields after failed alloc"),
    ("main.s", ".Lprint_summary:\n    stp     x29, x30, [sp, #-32]!\n    mov     x29, sp\n    stp     x19, x20, [sp, #16]\n    LA      x19, summary_table\n1:  ldr     x1, [x19]\n    cbz     x1, 4f\n    mov     x0, #STDERR",
     ".Lprint_summary:\n    stp     x29, x30, [sp, #-32]!\n    mov     x29, sp\n    stp     x19, x20, [sp, #16]\n    LA      x19, summary_table\n1:  ldr     x1, [x19]\n    cbz     x1, 4f\n    mov     x0, #STDOUT",
     "summary label on stdout"),
    # ---- Milestone 2: kernels, math, attention, forward ----
    # (re-targeted in Milestone 5 at the AdvSIMD matmul's fmla)
    ("kernels.s", "    fmla    v\\acc\\().4s, v\\w\\().4s, v\\x\\().4s\n",
     "    fmul    v\\w\\().4s, v\\w\\().4s, v\\x\\().4s\n    fadd    v\\acc\\().4s, v\\acc\\().4s, v\\w\\().4s\n",
     "matmul unfused multiply-add"),
    ("kernels.s", "movk    w9, #0x3727, lsl #16", "movk    w9, #0x3827, lsl #16", "rmsnorm epsilon 1e-5 -> 1e-5 * 2^2"),
    ("kernels.s", "    fsub    s0, s0, s8\n", "", "softmax without max subtraction"),
    ("kernels.s", "    fneg    s0, s8\n", "    fmov    s0, s8\n", "SiLU uses exp(+x)"),
    ("kernels.s", "    ldr     s4, [x2, x9, lsl #2]    // fcr\n    ldr     s5, [x3, x9, lsl #2]    // fci\n",
     "    ldr     s5, [x2, x9, lsl #2]    // fcr\n    ldr     s4, [x3, x9, lsl #2]    // fci\n", "RoPE cos/sin swapped"),
    ("kernels.s", "    cmp     x7, x5\n    b.hs    2f\n", "", "RoPE rotates k beyond kv_dim"),
    ("attention.s", "    ldr     x9, [sp, #AT_KVMUL]\n    udiv    x9, x19, x9\n    ldr     x10, [sp, #AT_HSB]\n    mul     x24, x9, x10",
     "    mov     x9, x19\n    ldr     x10, [sp, #AT_HSB]\n    mul     x24, x9, x10", "GQA: key head = query head"),
    ("attention.s", "    add     x21, x3, #1                 // positions 0..pos\n", "    mov     x21, x3\n",
     "attention excludes the current position"),
    ("attention.s", "    fdiv    s0, s0, s8\n", "", "attention scores not scaled"),
    ("forward.s", "    ldr     x2, [sp, #FW_DIM]\n    bl      llm_add\n    // xb = rmsnorm(x, rms_ffn[l])",
     "    ldr     x2, [sp, #FW_DIM]\n    // xb = rmsnorm(x, rms_ffn[l])", "attention residual skipped"),
    ("forward.s", "    mul     x9, x9, x21\n    lsl     x9, x9, #2\n", "    mov     x9, #0\n", "RoPE row ignores pos"),
    ("forward.s", "    cmp     x3, x9\n    b.hs    .Lfw_bad_pos\n", "", "forward accepts pos >= ctx"),
    ("mathf.s", "    fmsub   d5, d2, d4, d5          // r -= n*ln2_lo\n", "", "exp drops ln2_lo"),
    ("mathf.s", "    ldr     d3, [x10, #PIO2_3]\n    fmsub   d4, d2, d3, d4\n", "", "sincos drops pi/2 part 3"),
    ("mathf.s", "    cmp     x9, #1\n    b.eq    .Lq1\n", "", "sincos quadrant 1 wrong"),
    ("rope.s", "    fdiv    d0, d0, d9                  // 2j / head_size\n", "    fmul    d0, d0, d9\n", "RoPE exponent wrong"),
    ("rope.s", "    fmul    d0, d0, d8                  // angle = pos * theta_j\n",
     "    fcvt    s0, d0\n    fcvt    s1, d8\n    fmul    s0, s0, s1\n    fcvt    d0, s0\n",
     "RoPE angle rounded to float"),
    ("state.s", "    mov     x0, x19\n    mov     x1, x21\n    bl      llm_rope_tables\n", "", "RoPE tables never built"),
    ("forward.s", "    ldr     x2, [x19, #M_WCLS]\n", "    ldr     x2, [x19, #M_TOK_EMB]\n",
     "classifier always uses shared weights"),
    # ---- Milestone 3: tokenizer, sampler, generation, CLI ----
    ("tokenizer.s", "2:  cmp     x1, x3\n3:  cset", "2:  cmp     x3, x1\n3:  cset", "string compare: length order reversed"),
    ("tokenizer.s", "    add     w10, w10, #3\n", "    add     w10, w10, #4\n", "byte fallback uses byte + 4"),
    ("tokenizer.s", "    b.le    7f                      // strictly greater only (NaN never wins)",
     "    b.lt    7f", "merge picks the last of equal scores"),
    ("tokenizer.s", "    str     w9, [x23, x24, lsl #2]\n    add     x24, x24, #1\n2:  ldr     x21, [x19, #TK_BUF]",
     "2:  ldr     x21, [x19, #TK_BUF]", "no dummy-prefix token"),
    ("tokenizer.s", "    cmp     x26, #4\n", "    cmp     x26, #3\n", "UTF-8 groups capped at 3 bytes"),
    ("tokenizer.s", "    cmp     x11, x10\n    b.hs    .Lte_bad_token\n", "",
     "encode skips the vocabulary range check"),
    ("tokenizer.s", "    cmp     x10, #2\n    b.ls    .Lte_bad_token", "    cmp     x10, #1\n    b.ls    .Lte_bad_token",
     "EOS accepted in a 2-token vocabulary"),
    ("tokenizer.s", "FUNC llm_tok_decode\n    TOKSTR  x0, x2, x4, x5, x6\n    cmp     x1, #1\n    b.ne    1f\n",
     "FUNC llm_tok_decode\n    TOKSTR  x0, x2, x4, x5, x6\n    b       1f\n", "no leading-space strip after BOS"),
    ("tokenizer.s", "    add     w7, w9, w7, lsl #4\n", "", "<0xHH> second hex digit ignored"),
    ("tokenizer.s", "    cmp     w3, #(0x0D - 0x09)\n    b.ls    9f", "    b       8f", "isspace bytes filtered out"),
    ("tokenizer.s", "    cbz     w12, .Ltl_fail\n", "", "NUL bytes in tokens accepted"),
    ("tokenizer.s", "    cbz     x0, .Ltl_fail\n    add     x26, x26, #1\n    b       8b",
     "    add     x26, x26, #1\n    b       8b", "duplicate token strings accepted"),
    ("tokenizer.s", "    cmp     x25, x23\n    b.ne    .Ltl_fail\n", "", "tokenizer trailing data accepted"),
    ("sampler.s", "eor     x1, x1, x1, lsl #25", "eor     x1, x1, x1, lsl #24", "xorshift shift 25 -> 24"),
    ("sampler.s", "    b.mi    3f                          // coin < cdf", "    b.ls    3f", "sample_mult uses coin <= cdf"),
    ("sampler.s", "    fdiv    s2, s2, s3                  // cutoff = (1 - topp) / (n - 1)\n", "",
     "top-p cutoff not divided by n-1"),
    ("sampler.s", "    fcmp    s2, s0\n    b.gt    4f", "    fcmp    s2, s0\n    b.ge    4f", "top-p truncates at >= topp"),
    ("sampler.s", "    cmp     w11, w12\n    b.lo    \\yes", "    cmp     w11, w12\n    b.hi    \\yes",
     "probability ties ordered by higher index"),
    ("sampler.s", "3:  ldr     s1, [x20, x9, lsl #2]\n    fdiv    s1, s1, s0\n",
     "3:  ldr     s1, [x20, x9, lsl #2]\n", "temperature not applied"),
    ("generate.s", "    add     x9, x27, #1             // forced prompt token", "    mov     x9, x27",
     "forced prompt token off by one"),
    ("generate.s", "    cmp     x23, #1\n    b.eq    .Lgn_end", "", "BOS does not end generation"),
    ("generate.s", "    bl      llm_piece_printable\n    cbz     x0, 3f\n", "    mov     x0, #1\n",
     "unprintable pieces printed"),
    ("generate.s", "    cmp     x26, x9\n    b.hi    .Lgn_free\n", "", "prompt longer than ctx accepted"),
    ("str.s", "    mov     x7, #1\n    add     x4, x4, x5\n", "    mov     x7, #1\n",
     "parse_f32 ignores the decimal point"),
    ("main.s", "    cmp     x9, x22\n    b.ls    4f\n", "    b       4f\n", "steps not clamped to ctx"),
    ("main.s", "movk    w10, #0x3F66, lsl #16   // 0.9f", "movk    w10, #0x3F4C, lsl #16", "default top-p not 0.9"),
    # Review M03-01: clock failures
    ("generate.s", "    mov     x9, #1\n    tbz     x0, #63, 4f\n", "    mov     x9, #1\n    b       4f\n",
     "failed start clock read used"),
    ("generate.s", "    tbz     x0, #63, 7f\n", "    b       7f\n", "failed end clock read used"),
    ("generate.s", "    mov     x9, #2                  // start read failed: no timing for this run\n",
     "    mov     x9, #0\n", "failed start read retried every step"),
    ("sampler.s", "    bl      sys_clock_gettime\n    tbnz    x0, #63, 1f\n", "    bl      sys_clock_gettime\n",
     "failed seed clock read used"),
    # Milestone 4: signal policy, EAGAIN, ownership (review M03-04)
    ("signal.s", "    mov     x9, #SIG_IGN\n", "    mov     x9, #0\n", "SIGPIPE left at its default"),
    ("signal.s", "    LA      x9, llm_sigbus_handler\n", "    mov     x9, #0\n", "SIGBUS handler not installed"),
    ("signal.s", "1:  mov     x0, #1\n", "1:  mov     x0, #0\n", "SIGBUS handler exits 0"),
    ("main.s", "    bl      llm_signals_init        // SIGPIPE ignored, SIGBUS reported (signal.s)\n"
               "    cbnz    x0, .Lplain_error\n", "", "signal policy never installed"),
    ("io.s", "    cmn     x0, #EAGAIN\n    b.eq    5f\n", "", "EAGAIN treated as a write error"),
    ("io.s", "    cmn     x0, #EINTR\n    b.eq    5b\n", "", "ppoll EINTR not retried"),
    ("io.s", "    tbnz    x0, #63, 4f             // ppoll failed: return its -errno\n", "",
     "ppoll error ignored"),
    ("generate.s", "    add     x0, sp, #GN_ARENA\n    bl      llm_arena_free\n", "    add     x0, sp, #GN_ARENA\n",
     "generation leaks its prompt arena (M03-04)"),
    ("tokenizer.s", "    bl      sys_munmap\n1:  ZERO_BYTES x19, TOK_BYTES, x9", "1:  ZERO_BYTES x19, TOK_BYTES, x9",
     "tok_free leaks the tokenizer mapping"),
    ("tokenizer.s", "    ldp     x0, x1, [x19, #TK_MAP_BASE]\n    bl      sys_munmap\n", "",
     "failed tok_load leaks the mapping"),
    ("model.s", "    ldr     x1, [x19, #M_FILE_SIZE]\n    bl      sys_munmap\n", "    ldr     x1, [x19, #M_FILE_SIZE]\n",
     "model_close leaks the mapping"),
    ("sampler.s", "    add     x0, x0, #SP_ARENA\n    b       llm_arena_free\n", "    ret\n",
     "sampler_free leaks its arena"),
    ("arena.s", "    ldr     x1, [x19, #A_SIZE]\n    bl      sys_munmap", "    ldr     x1, [x19, #A_USED]\n    bl      sys_munmap",
     "arena unmapped with the used length"),
    # Review M04-01: an inherited blocked SIGBUS must be unblocked
    ("signal.s", "    bl      sys_rt_sigprocmask\n    tbnz    x0, #63, 1f\n", "",
     "inherited SIGBUS block not cleared"),
    ("signal.s", "    mov     x0, #SIG_UNBLOCK\n", "    mov     x0, #2\n",
     "SIG_SETMASK replaces the whole inherited mask"),
    ("signal.s", "    mov     x9, #(1 << (SIGBUS - 1))", "    mov     x9, #(1 << SIGBUS)",
     "wrong sigset bit unblocked"),
    ("signal.s", "    bl      sys_rt_sigprocmask\n    tbnz    x0, #63, 1f\n", "    bl      sys_rt_sigprocmask\n",
     "rt_sigprocmask failure ignored"),
    ("signal.s", "    bl      sys_rt_sigaction\n    tbnz    x0, #63, 1f\n    LA", "    bl      sys_rt_sigaction\n    LA",
     "first rt_sigaction failure ignored"),
    # Milestone 5: the AdvSIMD matmul (production configuration A=2, U=2, R=1, no prefetch)
    ("kernels.s", "    and     x6, x3, #3              // leftover floats per row\n",
     "    and     x6, x3, #1              // leftover floats per row\n", "matmul wrong tail length"),
    ("kernels.s", "        MM_FADD %(16 + sr_ * 2), %(16 + sr_ * 2), %(17 + sr_ * 2)\n", "",
     "matmul accumulator dropped from combine"),
    ("kernels.s", "        MM_FMLA %(16 + sr_ * \\A + (su_ - (su_ / \\A) * \\A)), %(cb_ + su_), %(su_)\n",
     "        MM_FMLA %(16 + sr_ * \\A + (\\A - 1) - (su_ - (su_ / \\A) * \\A)), %(cb_ + su_), %(su_)\n",
     "matmul vectors in the wrong accumulators"),
    ("kernels.s", "    b.hs    .Lmm_main\\@\n", "    b.hi    .Lmm_main\\@\n", "matmul main loop off by one"),
    ("kernels.s", "    ldp     d8, d9, [sp], #64\n", "    add     sp, sp, #64\n", "matmul d8/d9 not restored"),
    ("kernels.s", "3:  MM_ROWBLOCK 1, MM_ACC, MM_UNROLL, MM_PF\n    add     x2, x2, x7\n",
     "3:  MM_ROWBLOCK 1, MM_ACC, MM_UNROLL, MM_PF\n    add     x2, x2, x3\n", "matmul row stride in elements"),
    ("kernels.s", "    lsr     x5, x3, #2              // full vectors per row\n",
     "    lsr     x5, x3, #2              // full vectors per row\n    add     x5, x5, #1\n",
     "matmul reads one vector too many"),
    ("kernels.s", "    cbz     x10, .Lmm_comb\\@\n", "", "matmul last vector without a count check"),
]


def run(cmd, cwd, timeout, env=None):
    try:
        return subprocess.run(cmd, cwd=cwd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                              timeout=timeout, env=env).returncode
    except subprocess.TimeoutExpired:
        return "timeout"


def one(i, rel, old, new, desc, root, models, scratch):
    """Builds and tests one mutant; returns (killed, line). rel=None runs the unmutated
    tree (the healthy control)."""
    model = root / "reference" / "stories15M.bin"
    work = scratch / f"mutant{i:02d}"
    shutil.rmtree(work, ignore_errors=True)
    for part in ("src", "tests", "tools"):
        shutil.copytree(root / part, work / part)
    shutil.copy(root / "Makefile", work / "Makefile")
    (work / "reference").symlink_to(root / "reference")
    if rel is not None:
        target = work / "src" / "asm" / rel
        text = target.read_text()
        if text.count(old) != 1:
            shutil.rmtree(work, ignore_errors=True)
            return False, f"[{i:02d}] SETUP ERROR: pattern for '{desc}' found {text.count(old)} times"
        target.write_text(text.replace(old, new))

    q = ["qemu-aarch64", "-cpu", "cortex-a53"]
    build = run(["make", "-s", "build/arm-llm", "build/test/harness", "build/test/fault_test",
                 "build/test/kernel_test", "build/test/tok_test", "build/test/gen_test",
                 "build/test/own_test", "build/test/run_ref_a64"], work, 900)
    if build != 0:
        verdict, killed = f"killed (does not build: {build})", True
    else:
        quick = dict(os.environ, KTEST_QUICK="1")
        results = {
            "unit": run(q + ["build/test/harness", str(model), str(models)], work, 300),
            "fault": run(q + ["build/test/fault_test", str(model), str(models)], work, 120),
            "cli": run(["bash", "tests/cli/run_cli_tests.sh", "build/arm-llm", str(model),
                        str(models)], work, 600),
            "kernels": run(q + ["build/test/kernel_test", str(model), str(models),
                                "reference/llama2.c/tokenizer.bin",
                                "tests/fixtures/reference/greedy_stdout.txt"], work, 900, quick),
            "tokens": run(q + ["build/test/tok_test", "reference/llama2.c/tokenizer.bin", str(models)],
                          work, 900),
            "gen": run(q + ["build/test/gen_test", str(models)], work, 300),
            "own": run(q + ["build/test/own_test", str(model), "reference/llama2.c/tokenizer.bin", str(models)],
                       work, 600),
        }
        failed = [k + ("(timeout)" if v == "timeout" else "") for k, v in results.items() if v != 0]
        verdict = f"killed by {', '.join(failed)}" if failed else "SURVIVED"
        killed = bool(failed)
    shutil.rmtree(work, ignore_errors=True)
    return killed, f"[{i:02d}] {desc:<40} {verdict}"


def main():
    root, models, scratch = (Path(a).resolve() for a in sys.argv[1:4])
    workers = int(os.environ.get("MUTATION_JOBS", min(8, os.cpu_count() or 1)))
    # Healthy control (Milestone 5 round 2): the unmutated tree must pass every suite in
    # this exact environment first. Otherwise a broken setup (a missing models
    # directory, say) makes every suite fail and every mutant look "killed".
    if not (models / ".stamp").exists() and not any(models.glob("*.bin")):
        print(f"SETUP ERROR: no generated models in {models}")
        sys.exit(2)
    killed, line = one(0, None, None, None, "healthy control (no mutation)", root, models, scratch)
    if killed:
        print(line.replace("killed", "FAILED") + "\nSETUP ERROR: the unmutated tree fails; no mutant result is valid")
        sys.exit(2)
    print("[00] healthy control (no mutation): every suite passes", flush=True)
    # MUTANTS_ONLY=3,17,44 reruns a subset (numbers as printed); the default is all.
    only = {int(x) for x in os.environ.get("MUTANTS_ONLY", "").split(",") if x.strip()}
    chosen = [(i, m) for i, m in enumerate(MUTANTS, 1) if not only or i in only]
    with concurrent.futures.ThreadPoolExecutor(max_workers=workers) as pool:
        futures = [pool.submit(one, i, *m, root, models, scratch) for i, m in chosen]
        results = [f.result() for f in futures]
    for _, line in results:
        print(line, flush=True)
    killed = sum(k for k, _ in results)
    print(f"mutation test: {killed}/{len(chosen)} mutants killed" + (" (subset)" if only else ""))
    sys.exit(0 if killed == len(chosen) else 1)


if __name__ == "__main__":
    main()
