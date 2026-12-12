// ARCHIVED VARIANT, NOT PRODUCTION (Milestone 5, step 3). The AdvSIMD attention that was
// A/B-timed on the Pi 3 A+ and dropped by the keep rule; kept here only so the
// measurement can be audited and repeated (review M05-04). Build it by copying over
// src/asm/attention.s in a scratch tree (tools/pi_m5_rerun.sh does this).
//
// Multi-head causal self-attention for one layer at one position (run.c forward(),
// "multihead attention" block). Supports MHA, GQA and MQA through kv_mul =
// n_heads / n_kv_heads. Only cache rows 0..pos are read, which is the causal mask.
//
// llm_attention(model, state, layer, pos)
//   reads  state->q, the layer's key/value cache rows 0..pos
//   writes state->att[h*ctx + 0..pos] (softmaxed scores) and state->xb (all heads)
// Preconditions (llm_forward checks them): layer < n_layers, pos < state->ctx.

.include "defs.inc"

.equ AT_FRAME,    144
.equ AT_D8,       96
.equ AT_CTXB,     104
.equ AT_KVMUL,    112
.equ AT_KVROWB,   120
.equ AT_HSB,      128

.text

FUNC llm_attention
    stp     x29, x30, [sp, #-AT_FRAME]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    stp     x23, x24, [sp, #48]
    stp     x25, x26, [sp, #64]
    stp     x27, x28, [sp, #80]
    str     d8, [sp, #AT_D8]

    ldr     x20, [x0, #M_HEADS]
    ldr     x22, [x0, #M_HEAD_SIZE]
    ldr     x9, [x0, #M_KV_DIM]
    ldr     x10, [x0, #M_KV_HEADS]
    udiv    x10, x20, x10
    str     x10, [sp, #AT_KVMUL]
    lsl     x11, x9, #2                 // kv row bytes
    str     x11, [sp, #AT_KVROWB]
    lsl     x12, x22, #2
    str     x12, [sp, #AT_HSB]
    ldr     x13, [x1, #S_CTX]
    lsl     x14, x13, #2
    str     x14, [sp, #AT_CTXB]
    mul     x13, x13, x11               // layer bytes = ctx * kv_dim * 4
    mul     x13, x13, x2                // loff
    ldr     x28, [x1, #S_KEY_CACHE]
    add     x28, x28, x13
    ldr     x25, [x1, #S_VALUE_CACHE]
    add     x25, x25, x13
    ldr     x23, [x1, #S_Q]
    ldr     x26, [x1, #S_ATT]
    ldr     x27, [x1, #S_XB]
    add     x21, x3, #1                 // positions 0..pos
    ucvtf   s8, x22
    fsqrt   s8, s8                      // sqrtf(head_size)
    mov     x19, #0                     // h

.Lat_head:
    cmp     x19, x20
    b.hs    .Lat_done
    ldr     x9, [sp, #AT_KVMUL]
    udiv    x9, x19, x9
    ldr     x10, [sp, #AT_HSB]
    mul     x24, x9, x10                // kv head offset (bytes)
    add     x24, x28, x24               // key rows for this head, t = 0

    // scores: att[t] = dot(q_h, k_t) / sqrtf(head_size)            (AdvSIMD, Milestone 5)
    // The dot product follows llm_matmul's order with two accumulators: vector k into
    // v16 + (k mod 2) by fmla, then v16 + v17, lanes (l0+l1)+(l2+l3), then the leftover
    // floats (head_size mod 4: 0 or 2, head_size is even) by fmadd.
    ldr     x13, [sp, #AT_KVROWB]
    lsr     x15, x22, #2                // vectors per head
    and     x16, x22, #3                // leftover floats
    mov     x9, #0                      // t
1:  mul     x10, x9, x13
    add     x10, x24, x10               // k_t
    mov     x11, x23                    // q_h
    movi    v16.16b, #0
    movi    v17.16b, #0
    mov     x12, x15
    cmp     x12, #2
    b.lo    21f
20: ldp     q0, q1, [x11], #32
    ldp     q2, q3, [x10], #32
    fmla    v16.4s, v2.4s, v0.4s
    fmla    v17.4s, v3.4s, v1.4s
    sub     x12, x12, #2
    cmp     x12, #2
    b.hs    20b
21: cbz     x12, 22f
    ldr     q0, [x11], #16
    ldr     q2, [x10], #16
    fmla    v16.4s, v2.4s, v0.4s
22: fadd    v16.4s, v16.4s, v17.4s
    faddp   v16.4s, v16.4s, v16.4s
    faddp   s16, v16.2s
    cbz     x16, 24f
    mov     x17, x16
23: ldr     s0, [x11], #4
    ldr     s2, [x10], #4
    fmadd   s16, s2, s0, s16
    subs    x17, x17, #1
    b.ne    23b
24: fdiv    s0, s16, s8
    str     s0, [x26, x9, lsl #2]
    add     x9, x9, #1
    cmp     x9, x21
    b.lo    1b

    mov     x0, x26
    mov     x1, x21
    bl      llm_softmax

    // xb_h = sum_t att[t] * v_t                                     (AdvSIMD, Milestone 5)
    // Vectorised across elements i, a block of 16 (then 4, then 1) floats at a time, the
    // block held in v16-v19 over all t. Each element still accumulates over t = 0..pos in
    // order, one fused multiply-add per step from 0, so the result is bit-identical to
    // the scalar loop (xb[i] = 0; xb[i] = fma(att[t], v_t[i], xb[i])).
    ldr     x9, [sp, #AT_KVMUL]
    udiv    x9, x19, x9
    ldr     x10, [sp, #AT_HSB]
    mul     x9, x9, x10
    add     x14, x25, x9                // value rows for this head, t = 0
    ldr     x13, [sp, #AT_KVROWB]
    mov     x11, x27                    // xb_h, next block
    mov     x12, x22                    // floats left in the head
3:  cmp     x12, #16
    b.lo    5f
    movi    v16.16b, #0
    movi    v17.16b, #0
    movi    v18.16b, #0
    movi    v19.16b, #0
    mov     x10, x14                    // v_t block, t = 0
    mov     x15, x26                    // &att[0]
    mov     x9, x21
4:  ldr     s3, [x15], #4               // a = att[t]
    ldp     q4, q5, [x10]
    ldp     q6, q7, [x10, #32]
    fmla    v16.4s, v4.4s, v3.s[0]
    fmla    v17.4s, v5.4s, v3.s[0]
    fmla    v18.4s, v6.4s, v3.s[0]
    fmla    v19.4s, v7.4s, v3.s[0]
    add     x10, x10, x13
    subs    x9, x9, #1
    b.ne    4b
    stp     q16, q17, [x11], #32
    stp     q18, q19, [x11], #32
    add     x14, x14, #64
    sub     x12, x12, #16
    b       3b
5:  cmp     x12, #4
    b.lo    7f
    movi    v16.16b, #0
    mov     x10, x14
    mov     x15, x26
    mov     x9, x21
6:  ldr     s3, [x15], #4
    ldr     q4, [x10]
    fmla    v16.4s, v4.4s, v3.s[0]
    add     x10, x10, x13
    subs    x9, x9, #1
    b.ne    6b
    str     q16, [x11], #16
    add     x14, x14, #16
    sub     x12, x12, #4
    b       5b
7:  cbz     x12, 9f
    fmov    s16, wzr
    mov     x10, x14
    mov     x15, x26
    mov     x9, x21
8:  ldr     s3, [x15], #4
    ldr     s4, [x10]
    fmadd   s16, s3, s4, s16            // xb[i] += a * v[i]
    add     x10, x10, x13
    subs    x9, x9, #1
    b.ne    8b
    str     s16, [x11], #4
    add     x14, x14, #4
    subs    x12, x12, #1
    b       7b
9:

    ldr     x10, [sp, #AT_HSB]
    add     x23, x23, x10
    add     x27, x27, x10
    ldr     x10, [sp, #AT_CTXB]
    add     x26, x26, x10
    add     x19, x19, #1
    b       .Lat_head

.Lat_done:
    ldr     d8, [sp, #AT_D8]
    ldp     x27, x28, [sp, #80]
    ldp     x25, x26, [sp, #64]
    ldp     x23, x24, [sp, #48]
    ldp     x21, x22, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #AT_FRAME
    ret
ENDFUNC llm_attention
