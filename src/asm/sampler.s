// Token sampling (run.c random_u32 / random_f32 / sample_argmax / sample_mult /
// sample_topp / sample at the pinned commit), plus top-k as an extension.
//
// Float comparisons use the condition codes that give C's semantics for NaN:
// a < b -> b.mi, a > b -> b.gt, a >= b -> b.ge, a <= b -> b.ls (all false if unordered).
//
// llm_rng_u32(u64 *state) -> u32            xorshift*, run.c constants
// llm_rng_f32(u64 *state) -> float          (u32 >> 8) / 16777216.0f
// llm_argmax(p, n) -> index                 first maximum (strict >)
// llm_sample_mult(p, n, coin) -> index
// llm_sample_topp(p, n, topp, probindex, coin) -> index
// llm_sample_topk(p, n, k, topp, probindex, coin) -> index    (extension, 0 < k < n)
// llm_sampler_init(s, vocab, temperature, topp, topk, seed) -> status
// llm_sampler_free(s)
// llm_sample(s, logits) -> token            run.c sample(); logits are overwritten

.include "defs.inc"

.text

FUNC llm_rng_u32
    ldr     x1, [x0]
    eor     x1, x1, x1, lsr #12
    eor     x1, x1, x1, lsl #25
    eor     x1, x1, x1, lsr #27
    str     x1, [x0]
    movz    x2, #0xDD1D
    movk    x2, #0x4F6C, lsl #16
    movk    x2, #0xF491, lsl #32
    movk    x2, #0x2545, lsl #48
    mul     x1, x1, x2
    lsr     x0, x1, #32
    ret
ENDFUNC llm_rng_u32

FUNC llm_rng_f32
    stp     x29, x30, [sp, #-16]!
    mov     x29, sp
    bl      llm_rng_u32
    lsr     w0, w0, #8
    ucvtf   s0, w0
    mov     w1, #0x4B800000             // 16777216.0f
    fmov    s1, w1
    fdiv    s0, s0, s1
    ldp     x29, x30, [sp], #16
    ret
ENDFUNC llm_rng_f32

FUNC llm_argmax
    mov     x2, #0                      // max_i
    ldr     s0, [x0]                    // max_p
    mov     x3, #1
1:  cmp     x3, x1
    b.hs    2f
    ldr     s1, [x0, x3, lsl #2]
    fcmp    s1, s0
    b.le    3f                          // not greater (or NaN)
    fmov    s0, s1
    mov     x2, x3
3:  add     x3, x3, #1
    b       1b
2:  mov     x0, x2
    ret
ENDFUNC llm_argmax

// llm_sample_mult(p, n, coin s0)
FUNC llm_sample_mult
    fmov    s1, wzr                     // cdf
    mov     x2, #0
1:  cmp     x2, x1
    b.hs    2f
    ldr     s2, [x0, x2, lsl #2]
    fadd    s1, s1, s2
    fcmp    s0, s1
    b.mi    3f                          // coin < cdf
    add     x2, x2, #1
    b       1b
2:  sub     x2, x1, #1                  // rounding fallback
3:  mov     x0, x2
    ret
ENDFUNC llm_sample_mult

// Heapsort of n {f32 prob, u32 index} records (x0 = array, x1 = n) into "before"
// order: higher prob first, ties by lower index. Leaf; clobbers x2-x12, s0-s3.
// before(a, b) = a.prob > b.prob || (a.prob == b.prob && a.index < b.index)
.macro BEFORE ra, rb, yes
    add     x10, x0, \ra, lsl #3
    add     x12, x0, \rb, lsl #3
    ldr     s2, [x10]
    ldr     s3, [x12]
    fcmp    s2, s3
    b.gt    \yes
    b.ne    102f                        // less, or unordered
    ldr     w11, [x10, #4]
    ldr     w12, [x12, #4]
    cmp     w11, w12
    b.lo    \yes
102:
.endm
.macro SWAPREC ra, rb
    ldr     x11, [x0, \ra, lsl #3]
    ldr     x12, [x0, \rb, lsl #3]
    str     x12, [x0, \ra, lsl #3]
    str     x11, [x0, \rb, lsl #3]
.endm
// Sift-down for an ascending heapsort under less = before. The heap root is the
// element that comes LAST in before-order, so repeated extraction to the end leaves
// the array in before-order (most probable first). root x4, end x5; uses x6, x7.
.macro SIFT
103:lsl     x6, x4, #1
    add     x6, x6, #1                  // child
    cmp     x6, x5
    b.hs    106f
    add     x7, x6, #1
    cmp     x7, x5
    b.hs    104f
    BEFORE  x6, x7, 105f                // child before child+1: child+1 is "larger"
    b       104f
105:mov     x6, x7
104:BEFORE  x4, x6, 107f                // root before child: child must move up
    b       106f
107:SWAPREC x4, x6
    mov     x4, x6
    b       103b
106:
.endm
.Lpi_sort:
    lsr     x2, x1, #1                  // heapify
1:  cbz     x2, 2f
    sub     x2, x2, #1
    mov     x4, x2
    mov     x5, x1
    SIFT
    b       1b
2:  mov     x3, x1                      // extract
3:  cmp     x3, #1
    b.ls    4f
    sub     x3, x3, #1
    mov     x4, #0
    SWAPREC x4, x3
    mov     x5, x3
    SIFT
    b       3b
4:  ret

// llm_sample_topp(p x0, n x1, topp s0, probindex x2, coin s1)
.equ TP_FRAME, 64
FUNC llm_sample_topp
    stp     x29, x30, [sp, #-TP_FRAME]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    stp     d8, d9, [sp, #48]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    fmov    s8, s0                      // topp
    fmov    s9, s1                      // coin
    fmov    s2, #1.0
    fsub    s2, s2, s0                  // 1.0f - topp
    sub     x9, x20, #1
    ucvtf   s3, x9
    fdiv    s2, s2, s3                  // cutoff = (1 - topp) / (n - 1)
    mov     x22, #0                     // n0
    mov     x9, #0
1:  cmp     x9, x20
    b.hs    2f
    ldr     s3, [x19, x9, lsl #2]
    fcmp    s3, s2
    b.lt    3f                          // keep only p >= cutoff (NaN dropped)
    b.vs    3f
    add     x10, x21, x22, lsl #3
    str     s3, [x10]
    str     w9, [x10, #4]
    add     x22, x22, #1
3:  add     x9, x9, #1
    b       1b
2:  cbz     x22, .Ltp_empty
    mov     x0, x21
    mov     x1, x22
    bl      .Lpi_sort
    mov     x0, x21
    mov     x1, x22
    fmov    s0, s8
    fmov    s1, s9
    mov     x2, #1                      // apply topp truncation
    bl      .Lpick
    b       .Ltp_out
.Ltp_empty:                             // run.c would read probindex[-1]
    mov     x0, x19
    mov     x1, x20
    bl      llm_argmax
.Ltp_out:
    ldp     d8, d9, [sp, #48]
    ldp     x21, x22, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #TP_FRAME
    ret
ENDFUNC llm_sample_topp

// .Lpick(probindex x0, count x1, topp s0, coin s1, truncate x2) -> index
// run.c's tail of sample_topp: cumulative over the sorted records, cut where it first
// exceeds topp (if truncate), r = coin * cumulative, then the cdf walk. Leaf.
.Lpick:
    fmov    s2, wzr                     // cumulative
    sub     x3, x1, #1                  // last_idx
    mov     x4, #0
1:  cmp     x4, x1
    b.hs    2f
    add     x5, x0, x4, lsl #3
    ldr     s3, [x5]
    fadd    s2, s2, s3
    cbz     x2, 3f
    fcmp    s2, s0
    b.gt    4f
3:  add     x4, x4, #1
    b       1b
4:  mov     x3, x4
2:  fmul    s1, s1, s2                  // r = coin * cumulative
    fmov    s2, wzr                     // cdf
    mov     x4, #0
5:  cmp     x4, x3
    b.hi    6f
    add     x5, x0, x4, lsl #3
    ldr     s3, [x5]
    fadd    s2, s2, s3
    fcmp    s1, s2
    b.mi    7f                          // r < cdf
    add     x4, x4, #1
    b       5b
6:  mov     x4, x3
7:  add     x5, x0, x4, lsl #3
    ldr     w0, [x5, #4]
    ret

// llm_sample_topk(p x0, n x1, k x2, topp s0, probindex x3, coin s1)   0 < k < n
// Keep the k most probable tokens (before-order), apply top-p within them when
// 0 < topp < 1, then sample over what is kept.
FUNC llm_sample_topk
    stp     x29, x30, [sp, #-64]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    stp     d8, d9, [sp, #48]
    mov     x19, x0
    mov     x20, x1
    mov     x22, x2
    mov     x21, x3
    fmov    s8, s0
    fmov    s9, s1
    mov     x9, #0
1:  cmp     x9, x20
    b.hs    2f
    ldr     s2, [x19, x9, lsl #2]
    add     x10, x21, x9, lsl #3
    str     s2, [x10]
    str     w9, [x10, #4]
    add     x9, x9, #1
    b       1b
2:  mov     x0, x21
    mov     x1, x20
    bl      .Lpi_sort
    mov     x2, #0                      // truncate only for 0 < topp < 1
    fcmp    s8, #0.0
    b.ls    3f
    fmov    s2, #1.0
    fcmp    s8, s2
    b.ge    3f
    mov     x2, #1
3:  mov     x0, x21
    mov     x1, x22
    fmov    s0, s8
    fmov    s1, s9
    bl      .Lpick
    ldp     d8, d9, [sp, #48]
    ldp     x21, x22, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #64
    ret
ENDFUNC llm_sample_topk

// llm_sampler_init(s x0, vocab x1, temperature s0, topp s1, topk x2, seed x3) -> status
FUNC llm_sampler_init
    stp     x29, x30, [sp, #-32]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    mov     x19, x0
    ZERO_BYTES x19, SAMPLER_BYTES, x9
    str     x1, [x19, #SP_VOCAB]
    str     s0, [x19, #SP_TEMP]
    str     s1, [x19, #SP_TOPP]
    str     x2, [x19, #SP_TOPK]
    str     x3, [x19, #SP_RNG]
    lsl     x20, x1, #3
    add     x0, x19, #SP_ARENA
    mov     x1, x20
    bl      llm_arena_init
    cbnz    x0, 1f
    ldr     x9, [x19, #(SP_ARENA + A_BASE)]
    str     x9, [x19, #SP_PROBIDX]
1:  ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #32
    ret
ENDFUNC llm_sampler_init

FUNC llm_sampler_free
    add     x0, x0, #SP_ARENA
    b       llm_arena_free
ENDFUNC llm_sampler_free

// llm_clock_seed(u64 *seed) -> status
// run.c's default seed, (unsigned int) time(NULL), from CLOCK_REALTIME seconds, with 0
// mapped to 1 (xorshift has no non-zero orbit from 0). If the clock read fails, returns
// LLM_E_CLOCK with errno in llm_last_errno and leaves *seed untouched: no seed is ever
// derived from an unread timespec.
FUNC llm_clock_seed
    stp     x29, x30, [sp, #-48]!
    mov     x29, sp
    str     x19, [sp, #16]
    mov     x19, x0
    stp     xzr, xzr, [sp, #32]     // timespec
    mov     x0, #CLOCK_REALTIME
    add     x1, sp, #32
    bl      sys_clock_gettime
    tbnz    x0, #63, 1f
    ldr     w9, [sp, #32]           // (unsigned int) tv_sec
    cmp     w9, #0
    mov     w10, #1
    csel    w9, w10, w9, eq
    str     x9, [x19]
    mov     x0, #LLM_OK
    b       2f
1:  neg     x0, x0
    LA      x9, llm_last_errno
    str     x0, [x9]
    mov     x0, #LLM_E_CLOCK
2:  ldr     x19, [sp, #16]
    ldp     x29, x30, [sp], #48
    ret
ENDFUNC llm_clock_seed

// llm_sample(s, logits) -> token
FUNC llm_sample
    stp     x29, x30, [sp, #-48]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    ldr     x21, [x19, #SP_VOCAB]
    ldr     s0, [x19, #SP_TEMP]
    fcmp    s0, #0.0
    b.ne    1f
    mov     x0, x20                     // greedy
    mov     x1, x21
    bl      llm_argmax
    b       9f
1:  cmp     x21, #1
    b.ne    2f
    mov     x0, #0                      // a one-token vocabulary has nothing to sample
    b       9f
2:  mov     x9, #0                      // logits[q] /= temperature
3:  ldr     s1, [x20, x9, lsl #2]
    fdiv    s1, s1, s0
    str     s1, [x20, x9, lsl #2]
    add     x9, x9, #1
    cmp     x9, x21
    b.lo    3b
    mov     x0, x20
    mov     x1, x21
    bl      llm_softmax
    add     x0, x19, #SP_RNG
    bl      llm_rng_f32
    fmov    s1, s0                      // coin
    ldr     s0, [x19, #SP_TOPP]
    ldr     x22, [x19, #SP_TOPK]
    cbz     x22, 4f
    cmp     x22, x21
    b.hs    4f
    mov     x0, x20
    mov     x1, x21
    mov     x2, x22
    ldr     x3, [x19, #SP_PROBIDX]
    bl      llm_sample_topk
    b       9f
4:  fcmp    s0, #0.0
    b.ls    5f
    fmov    s2, #1.0
    fcmp    s0, s2
    b.ge    5f
    mov     x0, x20
    mov     x1, x21
    ldr     x2, [x19, #SP_PROBIDX]
    bl      llm_sample_topp
    b       9f
5:  fmov    s0, s1
    mov     x0, x20
    mov     x1, x21
    bl      llm_sample_mult
9:  ldp     x21, x22, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #48
    ret
ENDFUNC llm_sample
