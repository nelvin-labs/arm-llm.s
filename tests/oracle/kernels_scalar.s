// Scalar FP32 kernels of the llama2.c forward pass. Each mirrors the corresponding
// run.c code at the pinned commit operation for operation: same accumulation order,
// same expression structure, every multiply-add a fused fmadd. Sizes are element
// counts (64-bit); pointers need only 4-byte alignment.

.include "defs.inc"

.text

// llm_matmul(xout, x, w, n, d): xout[i] = sum_j w[i*n + j] * x[j], i < d   (run.c matmul)
FUNC llm_matmul
    cbz     x4, 9f
1:  fmov    s0, wzr
    mov     x5, x1
    mov     x6, x3
    cbz     x6, 3f
2:  ldr     s1, [x2], #4
    ldr     s2, [x5], #4
    fmadd   s0, s1, s2, s0
    subs    x6, x6, #1
    b.ne    2b
3:  str     s0, [x0], #4
    subs    x4, x4, #1
    b.ne    1b
9:  ret
ENDFUNC llm_matmul

// llm_rmsnorm(o, x, weight, size): o may alias x   (run.c rmsnorm)
FUNC llm_rmsnorm
    fmov    s0, wzr
    mov     x4, x1
    mov     x5, x3
    cbz     x5, 2f
1:  ldr     s1, [x4], #4
    fmadd   s0, s1, s1, s0          // ss += x*x
    subs    x5, x5, #1
    b.ne    1b
2:  ucvtf   s1, x3
    fdiv    s0, s0, s1              // ss /= size
    movz    w9, #0xC5AC
    movk    w9, #0x3727, lsl #16    // 1e-5f
    fmov    s1, w9
    fadd    s0, s0, s1
    fsqrt   s0, s0
    fmov    s1, #1.0
    fdiv    s0, s1, s0              // ss = 1/sqrtf(ss)
    cbz     x3, 4f
3:  ldr     s1, [x1], #4
    fmul    s1, s0, s1              // ss * x[j]
    ldr     s2, [x2], #4
    fmul    s1, s2, s1              // weight[j] * (...)
    str     s1, [x0], #4
    subs    x3, x3, #1
    b.ne    3b
4:  ret
ENDFUNC llm_rmsnorm

// llm_softmax(x, size): in place; size 0 is a no-op   (run.c softmax)
FUNC llm_softmax
    stp     x29, x30, [sp, #-64]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    str     x21, [sp, #32]
    stp     d8, d9, [sp, #48]
    mov     x19, x0
    mov     x20, x1
    cbz     x20, 5f
    ldr     s8, [x19]               // max_val = x[0]
    mov     x9, #1
1:  cmp     x9, x20
    b.hs    2f
    ldr     s1, [x19, x9, lsl #2]
    fcmp    s1, s8
    fcsel   s8, s1, s8, gt          // if (x[i] > max_val): NaN never compares greater
    add     x9, x9, #1
    b       1b
2:  fmov    s9, wzr                 // sum
    mov     x21, #0
3:  ldr     s0, [x19, x21, lsl #2]
    fsub    s0, s0, s8
    bl      llm_expf
    str     s0, [x19, x21, lsl #2]
    fadd    s9, s9, s0
    add     x21, x21, #1
    cmp     x21, x20
    b.lo    3b
    mov     x21, #0
4:  ldr     s0, [x19, x21, lsl #2]
    fdiv    s0, s0, s9
    str     s0, [x19, x21, lsl #2]
    add     x21, x21, #1
    cmp     x21, x20
    b.lo    4b
5:  ldp     d8, d9, [sp, #48]
    ldr     x21, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #64
    ret
ENDFUNC llm_softmax

// llm_swiglu(hb, hb2, n): hb[i] = (hb[i] * (1/(1 + expf(-hb[i])))) * hb2[i]
// (run.c FFN SiLU loop)
FUNC llm_swiglu
    stp     x29, x30, [sp, #-48]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    str     x21, [sp, #32]
    str     d8, [sp, #40]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    cbz     x21, 2f
1:  ldr     s8, [x19]
    fneg    s0, s8
    bl      llm_expf
    fmov    s1, #1.0
    fadd    s0, s1, s0              // 1.0f + expf(-val)
    fdiv    s0, s1, s0              // 1.0f / (...)
    fmul    s8, s8, s0              // val *= ...
    ldr     s1, [x20], #4
    fmul    s8, s8, s1              // val *= hb2[i]
    str     s8, [x19], #4
    subs    x21, x21, #1
    b.ne    1b
2:  ldr     d8, [sp, #40]
    ldr     x21, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #48
    ret
ENDFUNC llm_swiglu

// llm_add(x, y, n): x[i] += y[i]   (run.c residual connections)
FUNC llm_add
    cbz     x2, 2f
1:  ldr     s0, [x0]
    ldr     s1, [x1], #4
    fadd    s0, s0, s1
    str     s0, [x0], #4
    subs    x2, x2, #1
    b.ne    1b
2:  ret
ENDFUNC llm_add

// llm_rope(q, k, cos_row, sin_row, dim, kv_dim, head_size)   (run.c RoPE loop)
// For each pair i (even, i < dim), j = (i % head_size) / 2:
//   v0' = v0*fcr - v1*fci  = fma(v0, fcr, -(v1*fci))
//   v1' = v0*fci + v1*fcr  = fma(v1, fcr,  v0*fci)
// q is rotated for every pair, k only for i < kv_dim. dim, kv_dim, head_size are even.
FUNC llm_rope
    mov     x7, #0                  // i
    mov     x8, #0                  // i % head_size
1:  cmp     x7, x4
    b.hs    9f
    lsr     x9, x8, #1              // j
    ldr     s4, [x2, x9, lsl #2]    // fcr
    ldr     s5, [x3, x9, lsl #2]    // fci
    add     x10, x0, x7, lsl #2
    ldp     s0, s1, [x10]
    fmul    s2, s1, s5              // v1*fci
    fnmsub  s2, s0, s4, s2          // v0*fcr - v1*fci
    fmul    s3, s0, s5              // v0*fci
    fmadd   s3, s1, s4, s3          // v1*fcr + v0*fci
    stp     s2, s3, [x10]
    cmp     x7, x5
    b.hs    2f
    add     x10, x1, x7, lsl #2
    ldp     s0, s1, [x10]
    fmul    s2, s1, s5
    fnmsub  s2, s0, s4, s2
    fmul    s3, s0, s5
    fmadd   s3, s1, s4, s3
    stp     s2, s3, [x10]
2:  add     x7, x7, #2
    add     x8, x8, #2
    cmp     x8, x6
    csel    x8, xzr, x8, hs
    b       1b
9:  ret
ENDFUNC llm_rope
