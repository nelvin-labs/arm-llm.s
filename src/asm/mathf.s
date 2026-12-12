// Elementary functions without libm.
//
// llm_exp(x)        double exp. Reduction n = round(x/ln2), r = x - n*ln2_hi - n*ln2_lo
//                   (fdlibm's split ln2, so n*ln2_hi is exact); degree-13 Taylor
//                   polynomial on |r| <= ~ln2/2 (truncation < 5e-18 relative); scale by
//                   2^n in two power-of-two steps so every intermediate stays normal and
//                   only the final product rounds (correct subnormal results).
// llm_expf(x)       (float) llm_exp((double) x): one final rounding to float.
// llm_sincos(x,s,c) double sin and cos for |x| < 2^20. 3-part Cody-Waite reduction by
//                   pi/2 (fdlibm constants; k*P1, k*P2, k*P3 exact for |k| < 2^20), then
//                   Taylor polynomials to r^17 (sin) and r^18 (cos) on |r| <= pi/4
//                   (truncation < 1e-19).
// Accuracy is measured against glibc in tests/harness/kernel_test.c.

.include "defs.inc"

.text

// double llm_exp(double x)   [d0 -> d0]; leaf, uses d0-d7, x9-x12
FUNC llm_exp
    fcmp    d0, d0
    b.vs    .Lexp_nan
    LA      x10, exp_consts
    ldr     d1, [x10, #EXP_HI]
    fcmp    d0, d1
    b.gt    .Lexp_inf
    ldr     d1, [x10, #EXP_LO]
    fcmp    d0, d1
    b.lt    .Lexp_zero

    ldr     d1, [x10, #INV_LN2]
    fmul    d2, d0, d1
    frintn  d2, d2                  // n (as double)
    fcvtzs  x9, d2                  // n
    ldr     d3, [x10, #LN2_HI]
    ldr     d4, [x10, #LN2_LO]
    fmsub   d5, d2, d3, d0          // r = x - n*ln2_hi   (exact)
    fmsub   d5, d2, d4, d5          // r -= n*ln2_lo

    add     x11, x10, #EXP_POLY     // c13 .. c0
    ldr     d6, [x11], #8           // p = c13
    mov     x12, #13
1:  ldr     d7, [x11], #8
    fmadd   d6, d6, d5, d7          // p = p*r + c_k
    subs    x12, x12, #1
    b.ne    1b

    // p * 2^n1 * 2^n2, n1 = n >> 1, n2 = n - n1: both in [-538, 512]
    asr     x11, x9, #1
    sub     x12, x9, x11
    add     x11, x11, #1023
    lsl     x11, x11, #52
    fmov    d1, x11
    fmul    d6, d6, d1
    add     x12, x12, #1023
    lsl     x12, x12, #52
    fmov    d1, x12
    fmul    d0, d6, d1
    ret
.Lexp_nan:
    fadd    d0, d0, d0              // quiet the NaN
    ret
.Lexp_inf:
    mov     x9, #0x7ff0000000000000
    fmov    d0, x9
    ret
.Lexp_zero:
    movi    d0, #0
    ret
ENDFUNC llm_exp

// float llm_expf(float x)   [s0 -> s0]
FUNC llm_expf
    stp     x29, x30, [sp, #-16]!
    mov     x29, sp
    fcvt    d0, s0
    bl      llm_exp
    fcvt    s0, d0
    ldp     x29, x30, [sp], #16
    ret
ENDFUNC llm_expf

// void llm_sincos(double x, double *sin_out, double *cos_out)   [d0, x0, x1]; leaf
// Precondition |x| < 2^20 (callers guarantee it; see ARCHITECTURE.md). NaN/inf -> NaN.
FUNC llm_sincos
    fabs    d1, d0
    LA      x10, trig_consts
    ldr     d2, [x10, #TRIG_LIMIT]
    fcmp    d1, d2
    b.vs    .Lsc_nan                // NaN (unordered)
    b.ge    .Lsc_nan                // |x| >= 2^20, including inf

    ldr     d1, [x10, #INV_PIO2]
    fmul    d2, d0, d1
    frintn  d2, d2                  // k
    fcvtzs  x9, d2
    ldr     d3, [x10, #PIO2_1]
    fmsub   d4, d2, d3, d0          // r = x - k*P1
    ldr     d3, [x10, #PIO2_2]
    fmsub   d4, d2, d3, d4
    ldr     d3, [x10, #PIO2_3]
    fmsub   d4, d2, d3, d4
    fmul    d5, d4, d4              // z = r^2

    add     x11, x10, #SIN_POLY     // S8 .. S1
    ldr     d6, [x11], #8
    mov     x12, #7
1:  ldr     d7, [x11], #8
    fmadd   d6, d6, d5, d7
    subs    x12, x12, #1
    b.ne    1b
    fmul    d7, d4, d5              // r*z
    fmadd   d6, d7, d6, d4          // sin r = r + r*z*S(z)

    add     x11, x10, #COS_POLY     // C9 .. C1
    ldr     d7, [x11], #8
    mov     x12, #8
2:  ldr     d1, [x11], #8
    fmadd   d7, d7, d5, d1
    subs    x12, x12, #1
    b.ne    2b
    fmov    d1, #1.0
    fmadd   d7, d5, d7, d1          // cos r = 1 + z*C(z)

    // quadrant q = k & 3: (sin, cos) = (s,c) (c,-s) (-s,-c) (-c,s)
    and     x9, x9, #3
    cmp     x9, #1
    b.eq    .Lq1
    cmp     x9, #2
    b.eq    .Lq2
    cmp     x9, #3
    b.eq    .Lq3
    str     d6, [x0]
    str     d7, [x1]
    ret
.Lq1:
    str     d7, [x0]
    fneg    d6, d6
    str     d6, [x1]
    ret
.Lq2:
    fneg    d6, d6
    str     d6, [x0]
    fneg    d7, d7
    str     d7, [x1]
    ret
.Lq3:
    fneg    d7, d7
    str     d7, [x0]
    str     d6, [x1]
    ret
.Lsc_nan:
    mov     x9, #0x7ff8000000000000
    fmov    d1, x9
    str     d1, [x0]
    str     d1, [x1]
    ret
ENDFUNC llm_sincos

.section .rodata
.p2align 3
.equ EXP_HI,   0
.equ EXP_LO,   8
.equ INV_LN2,  16
.equ LN2_HI,   24
.equ LN2_LO,   32
.equ EXP_POLY, 40
exp_consts:
    .quad   0x40862E42FEFA39EF      // 709.782712893384 = ln(DBL_MAX)
    .quad   0xC0874910D52D3051      // -745.133219101941: below this exp rounds to 0
    .quad   0x3FF71547652B82FE      // 1/ln2
    .quad   0x3FE62E42FEE00000      // ln2_hi (32 significant bits)
    .quad   0x3DEA39EF35793C76      // ln2_lo
    // 1/k!, k = 13 .. 0
    .double 1.6059043836821614599e-10
    .double 2.0876756987868098979e-9
    .double 2.5052108385441718775e-8
    .double 2.7557319223985890653e-7
    .double 2.7557319223985890653e-6
    .double 2.4801587301587301587e-5
    .double 1.9841269841269841270e-4
    .double 1.3888888888888888889e-3
    .double 8.3333333333333333333e-3
    .double 4.1666666666666666667e-2
    .double 1.6666666666666666667e-1
    .double 0.5
    .double 1.0
    .double 1.0

.p2align 3
.equ TRIG_LIMIT, 0
.equ INV_PIO2,   8
.equ PIO2_1,     16
.equ PIO2_2,     24
.equ PIO2_3,     32
.equ SIN_POLY,   40
.equ COS_POLY,   40 + 8 * 8
trig_consts:
    .quad   0x4130000000000000      // 2^20
    .quad   0x3FE45F306DC9C883      // 2/pi
    .quad   0x3FF921FB54400000      // pi/2, first 33 bits
    .quad   0x3DD0B4611A600000      // next 33 bits
    .quad   0x3BA3198A2E000000      // next 33 bits
    // sin: (-1)^k/(2k+1)!, k = 8 .. 1
    .double 2.8114572543455207632e-15
    .double -7.6471637318198164759e-13
    .double 1.6059043836821614599e-10
    .double -2.5052108385441718775e-8
    .double 2.7557319223985890653e-6
    .double -1.9841269841269841270e-4
    .double 8.3333333333333333333e-3
    .double -1.6666666666666666667e-1
    // cos: (-1)^k/(2k)!, k = 9 .. 1
    .double -1.5619206968586225271e-16
    .double 4.7794773323873852974e-14
    .double -1.1470745597729724714e-11
    .double 2.0876756987868098979e-9
    .double -2.7557319223985890653e-7
    .double 2.4801587301587301587e-5
    .double -1.3888888888888888889e-3
    .double 4.1666666666666666667e-2
    .double -0.5
