// String utilities for command-line handling.

.include "defs.inc"

.text

// llm_strlen(s) -> length in bytes, excluding the terminator.
FUNC llm_strlen
    mov     x1, x0
1:  ldrb    w2, [x1], #1
    cbnz    w2, 1b
    sub     x0, x1, x0
    sub     x0, x0, #1
    ret
ENDFUNC llm_strlen

// llm_streq(a, b) -> 1 if the C strings are identical, else 0.
FUNC llm_streq
1:  ldrb    w2, [x0], #1
    ldrb    w3, [x1], #1
    cmp     w2, w3
    b.ne    2f
    cbnz    w2, 1b
    mov     x0, #1
    ret
2:  mov     x0, #0
    ret
ENDFUNC llm_streq

// llm_parse_u64(s) -> x0 = value, x1 = 0 on success / 1 on failure.
// Accepts only a non-empty run of ASCII digits; rejects signs, whitespace, and any
// value that does not fit in 64 bits.
FUNC llm_parse_u64
    mov     x2, x0
    mov     x0, #0
    mov     x4, #10
    ldrb    w3, [x2]
    cbz     w3, 9f
1:  ldrb    w3, [x2], #1
    cbz     w3, 8f
    sub     w3, w3, #'0'
    cmp     w3, #9
    b.hi    9f
    CKMUL   x0, x0, x4, x5, 9f
    CKADD   x0, x0, x3, 9f
    b       1b
8:  mov     x1, #0
    ret
9:  mov     x0, #0
    mov     x1, #1
    ret
ENDFUNC llm_parse_u64

// llm_parse_f32(s, float *out) -> 0 on success, 1 on failure.
// Accepts digits[.digits] or .digits with at most 15 significant digits and at most
// 22 fractional digits: no sign, no exponent, no spaces. The digits m are exact in a
// double, as is 10^k (k <= 22), so one correctly rounded division gives the same
// double as strtod; the cast to float then matches run.c's `(float) atof(s)`.
FUNC llm_parse_f32
    mov     x2, #0                  // m
    mov     x3, #0                  // significant digits
    mov     x4, #0                  // fractional digits
    mov     x5, #0                  // seen '.'
    mov     x7, #0                  // seen any digit
    mov     x8, #10
1:  ldrb    w6, [x0], #1
    cbz     w6, 4f
    cmp     w6, #'.'
    b.ne    2f
    cbnz    x5, 9f
    mov     x5, #1
    b       1b
2:  sub     w6, w6, #'0'
    cmp     w6, #9
    b.hi    9f
    mov     x7, #1
    add     x4, x4, x5
    orr     x9, x2, x6
    cbz     x9, 1b                  // a leading zero is not significant (m stays 0)
    add     x3, x3, #1
    cmp     x3, #15
    b.hi    9f
    madd    x2, x2, x8, x6
    b       1b
4:  cbz     x7, 9f
    cmp     x4, #22
    b.hi    9f
    ucvtf   d0, x2
    LA      x9, pow10_table
    ldr     d1, [x9, x4, lsl #3]
    fdiv    d0, d0, d1
    fcvt    s0, d0
    str     s0, [x1]
    mov     x0, #0
    ret
9:  mov     x0, #1
    ret
ENDFUNC llm_parse_f32

.section .rodata
.p2align 3
pow10_table:
    .double 1e0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7
    .double 1e8, 1e9, 1e10, 1e11, 1e12, 1e13, 1e14, 1e15
    .double 1e16, 1e17, 1e18, 1e19, 1e20, 1e21, 1e22
