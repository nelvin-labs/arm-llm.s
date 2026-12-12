// Text generation loop (run.c generate() at the pinned commit).
//
// llm_generate(model, state, tok, sampler, prompt, steps) -> status
//   Encodes prompt with BOS and no EOS. prompt tokens beyond the first are forced, then
//   tokens are sampled. Stops after `steps` positions or when BOS is produced. Each
//   printable piece goes to stdout as it is produced, followed by a final "\n". When
//   more than one position ran, writes "achieved tok/s: N" to stderr, timed (as run.c
//   does) from the end of the first step. steps must be 1..state->ctx (the CLI clamps
//   it). Fails with LLM_E_PROMPT if the prompt has more tokens than the context.
//
//   Timing is diagnostic only. Every clock_gettime result is checked. If the start or
//   end read fails, no rate is computed. stderr instead gets "arm-llm: warning: cannot
//   read the monotonic clock (errno=E); tok/s not reported", generation is unaffected
//   and the status stays LLM_OK. After a failed start read the clock is not retried.

.include "defs.inc"

.equ GN_FRAME,  208
.equ GN_ARENA,  96      // 24 bytes
.equ GN_N,      120
.equ GN_PIECE,  128     // {ptr, len}
.equ GN_T0,     144     // timespec
.equ GN_T1,     160     // timespec
.equ GN_STARTED, 176    // 0 not yet, 1 started, 2 clock failed (timing off)
.equ GN_CLKERR,  184    // errno of the failed clock read

.text

FUNC llm_generate
    stp     x29, x30, [sp, #-GN_FRAME]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    stp     x23, x24, [sp, #48]
    stp     x25, x26, [sp, #64]
    stp     x27, x28, [sp, #80]
    mov     x19, x0                 // model
    mov     x20, x1                 // state
    mov     x21, x2                 // tokenizer
    mov     x22, x3                 // sampler
    mov     x23, x4                 // prompt
    mov     x24, x5                 // steps
    str     xzr, [sp, #GN_STARTED]
    str     xzr, [sp, #GN_CLKERR]
    add     x9, sp, #GN_T0
    stp     xzr, xzr, [x9]
    stp     xzr, xzr, [x9, #16]     // GN_T1
    add     x9, sp, #GN_ARENA
    stp     xzr, xzr, [x9]
    str     xzr, [x9, #16]

    // tokens buffer: (strlen(prompt) + 3) u32
    mov     x0, x23
    bl      llm_strlen
    add     x1, x0, #3
    lsl     x1, x1, #2
    add     x0, sp, #GN_ARENA
    bl      llm_arena_init
    cbnz    x0, .Lgn_out
    ldr     x25, [sp, #(GN_ARENA + A_BASE)]
    mov     x0, x21
    mov     x1, x23
    mov     x2, #1                  // BOS
    mov     x3, #0                  // no EOS
    mov     x4, x25
    add     x5, sp, #GN_N
    bl      llm_tok_encode
    cbnz    x0, .Lgn_free
    ldr     x26, [sp, #GN_N]        // number of prompt tokens (>= 1: BOS)
    ldr     x9, [x20, #S_CTX]
    mov     x0, #LLM_E_PROMPT
    cmp     x26, x9
    b.hi    .Lgn_free

    ldr     w28, [x25]              // token = prompt[0]
    mov     x27, #0                 // pos
.Lgn_loop:
    cmp     x27, x24
    b.hs    .Lgn_end
    mov     x0, x19
    mov     x1, x20
    mov     x2, x28
    mov     x3, x27
    bl      llm_forward
    cbnz    x0, .Lgn_free
    sub     x9, x26, #1
    cmp     x27, x9
    b.hs    1f
    add     x9, x27, #1             // forced prompt token
    ldr     w23, [x25, x9, lsl #2]
    b       2f
1:  mov     x0, x22
    ldr     x1, [x20, #S_LOGITS]
    bl      llm_sample
    mov     x23, x0
2:  add     x27, x27, #1
    cmp     x23, #1
    b.eq    .Lgn_end                // BOS ends the sequence

    mov     x0, x21
    mov     x1, x28
    mov     x2, x23
    add     x3, sp, #GN_PIECE
    bl      llm_tok_decode
    ldp     x0, x1, [sp, #GN_PIECE]
    bl      llm_piece_printable
    cbz     x0, 3f
    mov     x0, #STDOUT
    ldp     x1, x2, [sp, #GN_PIECE]
    bl      llm_write_all
    tbnz    x0, #63, .Lgn_write_fail
3:  mov     x28, x23
    ldr     x9, [sp, #GN_STARTED]
    cbnz    x9, .Lgn_loop           // started, or timing already off
    mov     x0, #CLOCK_MONOTONIC
    add     x1, sp, #GN_T0
    bl      sys_clock_gettime
    mov     x9, #1
    tbz     x0, #63, 4f
    neg     x0, x0
    str     x0, [sp, #GN_CLKERR]
    mov     x9, #2                  // start read failed: no timing for this run
4:  str     x9, [sp, #GN_STARTED]
    b       .Lgn_loop

.Lgn_end:
    mov     x0, #STDOUT
    LA      x1, gn_newline
    mov     x2, #1
    bl      llm_write_all
    tbnz    x0, #63, .Lgn_write_fail
    cmp     x27, #1
    b.ls    5f
    ldr     x9, [sp, #GN_STARTED]
    cmp     x9, #1
    b.ne    6f                      // the start read failed
    mov     x0, #CLOCK_MONOTONIC
    add     x1, sp, #GN_T1
    bl      sys_clock_gettime
    tbz     x0, #63, 7f
    neg     x0, x0
    str     x0, [sp, #GN_CLKERR]
    b       6f
7:  ldp     x9, x10, [sp, #GN_T0]
    ldp     x11, x12, [sp, #GN_T1]
    sub     x11, x11, x9
    sub     x12, x12, x10
    mov     x13, #0xCA00
    movk    x13, #0x3B9A, lsl #16   // 1e9
    madd    x11, x11, x13, x12      // elapsed ns
    cmp     x11, #0
    b.le    5f
    sub     x9, x27, #1
    ucvtf   d0, x9
    ucvtf   d1, x13
    fmul    d0, d0, d1
    scvtf   d1, x11
    fdiv    d0, d0, d1              // (pos - 1) / seconds
    str     d0, [sp, #GN_T1]
    mov     x0, #STDERR
    LA      x1, gn_toks
    bl      llm_puts
    ldr     d0, [sp, #GN_T1]
    mov     x0, #STDERR
    bl      llm_put_fixed6
    mov     x0, #STDERR
    LA      x1, gn_newline
    bl      llm_puts
    b       5f
6:  mov     x0, #STDERR             // a clock read failed: say so, report no rate
    LA      x1, gn_clkwarn
    bl      llm_puts
    mov     x0, #STDERR
    ldr     x1, [sp, #GN_CLKERR]
    bl      llm_put_u64
    mov     x0, #STDERR
    LA      x1, gn_clkwarn_end
    bl      llm_puts
5:  mov     x0, #LLM_OK
    b       .Lgn_free
.Lgn_write_fail:
    neg     x0, x0
    LA      x9, llm_last_errno
    str     x0, [x9]
    mov     x0, #LLM_E_WRITE
.Lgn_free:
    mov     x19, x0
    add     x0, sp, #GN_ARENA
    bl      llm_arena_free
    mov     x0, x19
.Lgn_out:
    ldp     x27, x28, [sp, #80]
    ldp     x25, x26, [sp, #64]
    ldp     x23, x24, [sp, #48]
    ldp     x21, x22, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #GN_FRAME
    ret
ENDFUNC llm_generate

.section .rodata
gn_newline: .asciz "\n"
gn_toks:    .asciz "achieved tok/s: "
gn_clkwarn: .asciz "arm-llm: warning: cannot read the monotonic clock (errno="
gn_clkwarn_end: .asciz "); tok/s not reported\n"
