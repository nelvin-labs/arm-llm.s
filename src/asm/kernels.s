// Scalar FP32 kernels of the llama2.c forward pass. Each mirrors the corresponding
// run.c code at the pinned commit operation for operation: same accumulation order,
// same expression structure, every multiply-add a fused fmadd. Sizes are element
// counts (64-bit); pointers need only 4-byte alignment.

.include "defs.inc"

.text

// llm_matmul(xout, x, w, n, d): xout[i] = sum_j w[i*n + j] * x[j], i < d   (run.c matmul)
//
// AdvSIMD version (Milestone 5). Unlike the other kernels in this file it does NOT
// follow run.c's summation order; it follows this one, which tests/harness/kernel_test.c
// models exactly (neon_matmul):
//   - vector k of a row (floats 4k..4k+3) goes into accumulator k mod A, lane by lane,
//     with a fused multiply-add (fmla);
//   - the accumulators combine as a0 (A = 1), a0+a1 (A = 2) or (a0+a1)+(a2+a3) (A = 4);
//   - the four lanes combine as (l0+l1)+(l2+l3) (two faddp);
//   - the n mod 4 leftover floats are then added in order with fmadd.
// Unrolling, row blocking and prefetching do not change that order.
//
// Build parameters (Makefile, as --defsym), chosen by measurement on the Pi 3 A+:
//   MM_ACC     A: accumulators per row (1, 2, 4)
//   MM_UNROLL  U: vectors per main-loop iteration (a multiple of A, at most 8)
//   MM_ROWS    R: rows computed together, sharing each x load (1, 2, 4; R*A <= 16)
//   MM_PF      prefetch distance in bytes ahead of each weight row (0 = none)
// Registers: x vectors v0-v7, weight vectors v8-v15 (callee-saved low halves, so d8-d15
// are saved), accumulators v16-v31: row r, accumulator a is v(16 + r*A + a).
// No alignment is required (the mapped weights are only 4-byte aligned) and no byte
// outside x[0..n), w[0..n*d) or xout[0..d) is read or written.

.ifndef MM_ACC
.error "MM_ACC/MM_UNROLL/MM_ROWS/MM_PF must be set (see Makefile)"
.endif
.if (MM_ACC - 1) * (MM_ACC - 2) * (MM_ACC - 4)
.error "MM_ACC must be 1, 2 or 4"
.endif
.if (MM_ROWS - 1) * (MM_ROWS - 2) * (MM_ROWS - 4)
.error "MM_ROWS must be 1, 2 or 4"
.endif
.ifle MM_UNROLL
.error "MM_UNROLL must be a multiple of MM_ACC, from 1 to 8"
.endif
.if (MM_UNROLL - (MM_UNROLL / MM_ACC) * MM_ACC) + (MM_UNROLL / 9)
.error "MM_UNROLL must be a multiple of MM_ACC, from 1 to 8"
.endif
.if (MM_ROWS * MM_ACC) / 17
.error "MM_ROWS * MM_ACC must be at most 16"
.endif
.if MM_PF - (MM_PF / 64) * 64
.error "MM_PF must be a multiple of 64"
.endif

// -- register-numbered helpers (arguments are plain numbers) --
.macro MM_FMLA acc, w, x
    fmla    v\acc\().4s, v\w\().4s, v\x\().4s
.endm
.macro MM_ZERO acc
    movi    v\acc\().16b, #0
.endm
// (parameter names must not equal a register letter: .altmacro substitutes bare names)
.macro MM_LDQ qr, pr
    ldr     q\qr, [x\pr], #16
.endm
.macro MM_LDPQ q1, q2, p
    ldp     q\q1, q\q2, [x\p], #32
.endm
.macro MM_PRFM p, off
    prfm    pldl1strm, [x\p, #\off]
.endm
.macro MM_FADD d, a, b
    fadd    v\d\().4s, v\a\().4s, v\b\().4s
.endm
.macro MM_HSUM acc
    faddp   v\acc\().4s, v\acc\().4s, v\acc\().4s
    faddp   s\acc, v\acc\().2s
.endm
.macro MM_TAIL acc, p
    ldr     s8, [x\p], #4
    fmadd   s\acc, s8, s0, s\acc
.endm
.macro MM_STR acc
    str     s\acc, [x0], #4
.endm

// CNT consecutive vectors from x\p into vBASE.. (ldp pairs, then one ldr if CNT is odd)
.macro MM_LOADV base, cnt, p
    .set lv_, 0
    .rept \cnt / 2
      .altmacro
      MM_LDPQ %(\base + lv_), %(\base + lv_ + 1), \p
      .noaltmacro
      .set lv_, lv_ + 2
    .endr
    .ifne \cnt - (\cnt / 2) * 2
      .altmacro
      MM_LDQ %(\base + lv_), \p
      .noaltmacro
    .endif
.endm

// One step of CNT vectors for R rows. The vector index of the first one is a multiple
// of A, so vector u of the step goes into accumulator u mod A. With CNT <= 4 the weight
// loads of row r+1 (bank v8 or v12) are issued before the multiply-adds of row r.
.macro MM_STEP R, A, CNT, PF
    MM_LOADV 0, \CNT, 9
    .set nb_, 1 - (\CNT / 5)
    MM_LOADV 8, \CNT, 12
    .set sr_, 0
    .rept \R
      .set cb_, 8 + (sr_ - (sr_ / 2) * 2) * 4 * nb_
      .ifne nb_ * (\R - sr_ - 1)
        .altmacro
        MM_LOADV %(8 + ((sr_ + 1) - ((sr_ + 1) / 2) * 2) * 4), \CNT, %(13 + sr_)
        .noaltmacro
      .endif
      .set su_, 0
      .rept \CNT
        .altmacro
        MM_FMLA %(16 + sr_ * \A + (su_ - (su_ / \A) * \A)), %(cb_ + su_), %(su_)
        .noaltmacro
        .set su_, su_ + 1
      .endr
      .ifne \PF
        .set sp_, 0
        .rept (\CNT + 3) / 4
          .altmacro
          MM_PRFM %(12 + sr_), %(\PF + 64 * sp_)
          .noaltmacro
          .set sp_, sp_ + 1
        .endr
      .endif
      .ifeq nb_
        .ifne \R - sr_ - 1
          .altmacro
          MM_LOADV 8, \CNT, %(13 + sr_)
          .noaltmacro
        .endif
      .endif
      .set sr_, sr_ + 1
    .endr
.endm

// R rows starting at x2 (row stride x7 bytes) -> xout[0..R), x0 advanced by R.
// In: x1 = x, x5 = n / 4, x6 = n mod 4. Uses x8-x10, x12-x15, v0-v31.
.macro MM_ROWBLOCK R, A, U, PF
    mov     x12, x2
    .ifge \R - 2
    add     x13, x12, x7
    .endif
    .ifge \R - 4
    add     x14, x13, x7
    add     x15, x14, x7
    .endif
    mov     x9, x1
    mov     x10, x5
    .set zr_, 0
    .rept \R * \A
      .altmacro
      MM_ZERO %(16 + zr_)
      .noaltmacro
      .set zr_, zr_ + 1
    .endr
    cmp     x10, #\U
    b.lo    .Lmm_grp\@
.Lmm_main\@:
    MM_STEP \R, \A, \U, \PF
    sub     x10, x10, #\U
    cmp     x10, #\U
    b.hs    .Lmm_main\@
.Lmm_grp\@:
    .ifgt \U - \A
    cmp     x10, #\A
    b.lo    .Lmm_one\@
.Lmm_grploop\@:
    MM_STEP \R, \A, \A, 0
    sub     x10, x10, #\A
    cmp     x10, #\A
    b.hs    .Lmm_grploop\@
    .endif
.Lmm_one\@:
    // the last 0..A-1 vectors go into accumulators 0, 1, ... in order
    .set so_, 0
    .rept \A - 1
    cbz     x10, .Lmm_comb\@
    MM_LDQ  0, 9
      .set sr_, 0
      .rept \R
        .altmacro
        MM_LDQ  8, %(12 + sr_)
        MM_FMLA %(16 + sr_ * \A + so_), 8, 0
        .noaltmacro
        .set sr_, sr_ + 1
      .endr
    sub     x10, x10, #1
      .set so_, so_ + 1
    .endr
.Lmm_comb\@:
    .set sr_, 0
    .rept \R
      .altmacro
      .ifeq \A - 4
        MM_FADD %(16 + sr_ * 4), %(16 + sr_ * 4), %(17 + sr_ * 4)
        MM_FADD %(18 + sr_ * 4), %(18 + sr_ * 4), %(19 + sr_ * 4)
        MM_FADD %(16 + sr_ * 4), %(16 + sr_ * 4), %(18 + sr_ * 4)
      .endif
      .ifeq \A - 2
        MM_FADD %(16 + sr_ * 2), %(16 + sr_ * 2), %(17 + sr_ * 2)
      .endif
      MM_HSUM %(16 + sr_ * \A)
      .noaltmacro
      .set sr_, sr_ + 1
    .endr
    cbz     x6, .Lmm_store\@
    mov     x8, x6
.Lmm_tail\@:
    ldr     s0, [x9], #4
    .set sr_, 0
    .rept \R
      .altmacro
      MM_TAIL %(16 + sr_ * \A), %(12 + sr_)
      .noaltmacro
      .set sr_, sr_ + 1
    .endr
    subs    x8, x8, #1
    b.ne    .Lmm_tail\@
.Lmm_store\@:
    .set sr_, 0
    .rept \R
      .altmacro
      MM_STR  %(16 + sr_ * \A)
      .noaltmacro
      .set sr_, sr_ + 1
    .endr
.endm

FUNC llm_matmul
    cbz     x4, 9f
    stp     d8, d9, [sp, #-64]!
    stp     d10, d11, [sp, #16]
    stp     d12, d13, [sp, #32]
    stp     d14, d15, [sp, #48]
    lsr     x5, x3, #2              // full vectors per row
    and     x6, x3, #3              // leftover floats per row
    lsl     x7, x3, #2              // row stride in bytes
.ifgt MM_ROWS - 1
    lsl     x11, x7, #(MM_ROWS / 2) // R rows in bytes (R = 2 or 4)
1:  cmp     x4, #MM_ROWS
    b.lo    2f
    MM_ROWBLOCK MM_ROWS, MM_ACC, MM_UNROLL, MM_PF
    add     x2, x2, x11
    sub     x4, x4, #MM_ROWS
    b       1b
2:  cbz     x4, 8f
.endif
3:  MM_ROWBLOCK 1, MM_ACC, MM_UNROLL, MM_PF
    add     x2, x2, x7
    subs    x4, x4, #1
    b.ne    3b
8:  ldp     d10, d11, [sp, #16]
    ldp     d12, d13, [sp, #32]
    ldp     d14, d15, [sp, #48]
    ldp     d8, d9, [sp], #64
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
