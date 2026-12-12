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

    // scores: att[t] = dot(q_h, k_t) / sqrtf(head_size)
    ldr     x13, [sp, #AT_KVROWB]
    mov     x9, #0                      // t
1:  mul     x10, x9, x13
    add     x10, x24, x10               // k_t
    mov     x11, x23                    // q_h
    mov     x12, x22
    fmov    s0, wzr
2:  ldr     s1, [x11], #4
    ldr     s2, [x10], #4
    fmadd   s0, s1, s2, s0
    subs    x12, x12, #1
    b.ne    2b
    fdiv    s0, s0, s8
    str     s0, [x26, x9, lsl #2]
    add     x9, x9, #1
    cmp     x9, x21
    b.lo    1b

    mov     x0, x26
    mov     x1, x21
    bl      llm_softmax

    // xb_h = sum_t att[t] * v_t
    mov     x9, x27
    mov     x10, x22
3:  str     wzr, [x9], #4
    subs    x10, x10, #1
    b.ne    3b
    ldr     x9, [sp, #AT_KVMUL]
    udiv    x9, x19, x9
    ldr     x10, [sp, #AT_HSB]
    mul     x9, x9, x10
    add     x14, x25, x9                // value rows for this head, t = 0
    ldr     x13, [sp, #AT_KVROWB]
    mov     x9, #0                      // t
4:  ldr     s3, [x26, x9, lsl #2]       // a = att[t]
    mul     x10, x9, x13
    add     x10, x14, x10               // v_t
    mov     x11, x27                    // xb_h
    mov     x12, x22
5:  ldr     s1, [x10], #4
    ldr     s0, [x11]
    fmadd   s0, s3, s1, s0              // xb[i] += a * v[i]
    str     s0, [x11], #4
    subs    x12, x12, #1
    b.ne    5b
    add     x9, x9, #1
    cmp     x9, x21
    b.lo    4b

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
