// RoPE tables, precomputed once per run state.
//
// llm_rope_tables(model, state): for pos < ctx and j < head_size/2,
//   rope_cos[pos*half + j] = (float) cos(pos * theta_j)
//   rope_sin[pos*half + j] = (float) sin(pos * theta_j)
//   theta_j = 10000^(-2j / head_size)
// Everything up to the final rounding is done in double: theta_j = exp(-(2j/hs)·ln 10000),
// angle = (double)pos · theta_j (pos is exact), then llm_sincos. Each entry is the
// mathematical value with about 1e-9 rad worst-case angle error (pos < 2^20) and one
// float rounding. This is deliberately more accurate than run.c, whose single-precision
// exponent, power, reciprocal and product leave an angle error of up to ~12·2^-24·angle
// (see ARCHITECTURE.md "RoPE tables").
// |angle| < ctx <= MAX_CTX = 2^20 satisfies llm_sincos's domain (theta_j <= 1).

.include "defs.inc"

.equ RT_FRAME, 96
.equ RT_SIN,   80
.equ RT_COS,   88

.text

FUNC llm_rope_tables
    stp     x29, x30, [sp, #-RT_FRAME]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    stp     x23, x24, [sp, #48]
    stp     d8, d9, [sp, #64]
    ldr     x22, [x0, #M_HEAD_SIZE]     // head_size
    ldr     x21, [x1, #S_CTX]
    ldr     x23, [x1, #S_ROPE_COS]
    ldr     x24, [x1, #S_ROPE_SIN]
    ucvtf   d9, x22                     // (double)head_size
    mov     x19, #0                     // j
.Lrt_j:
    lsr     x9, x22, #1
    cmp     x19, x9
    b.hs    .Lrt_done
    lsl     x9, x19, #1
    ucvtf   d0, x9
    fdiv    d0, d0, d9                  // 2j / head_size
    LA      x9, rope_ln10000
    ldr     d1, [x9]
    fnmul   d0, d0, d1                  // -(2j/hs) * ln 10000
    bl      llm_exp
    fmov    d8, d0                      // theta_j
    mov     x20, #0                     // pos
.Lrt_pos:
    cmp     x20, x21
    b.hs    .Lrt_next_j
    ucvtf   d0, x20
    fmul    d0, d0, d8                  // angle = pos * theta_j
    add     x0, sp, #RT_SIN
    add     x1, sp, #RT_COS
    bl      llm_sincos
    lsr     x9, x22, #1
    madd    x9, x20, x9, x19            // pos*half + j
    ldr     d0, [sp, #RT_COS]
    fcvt    s0, d0
    str     s0, [x23, x9, lsl #2]
    ldr     d0, [sp, #RT_SIN]
    fcvt    s0, d0
    str     s0, [x24, x9, lsl #2]
    add     x20, x20, #1
    b       .Lrt_pos
.Lrt_next_j:
    add     x19, x19, #1
    b       .Lrt_j
.Lrt_done:
    ldp     d8, d9, [sp, #64]
    ldp     x23, x24, [sp, #48]
    ldp     x21, x22, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #RT_FRAME
    ret
ENDFUNC llm_rope_tables

.section .rodata
.p2align 3
rope_ln10000:
    .double 9.2103403719761827360719658187375   // ln(10000)
