// Checked 64-bit unsigned arithmetic, exported for reuse and unit testing.
// Each returns x0 = result (wrapped on overflow) and x1 = 1 on overflow, else 0.

.include "defs.inc"

.text

FUNC llm_ck_mul
    umulh   x2, x0, x1
    mul     x0, x0, x1
    cmp     x2, #0
    cset    x1, ne
    ret
ENDFUNC llm_ck_mul

FUNC llm_ck_add
    adds    x0, x0, x1
    cset    x1, cs
    ret
ENDFUNC llm_ck_add

// llm_align_up(value, align) -> x0 = value rounded up to a power-of-two align,
// x1 = 1 on overflow.
FUNC llm_align_up
    sub     x2, x1, #1
    adds    x0, x0, x2
    b.cs    1f
    bic     x0, x0, x2
    mov     x1, #0
    ret
1:  mov     x0, #0
    mov     x1, #1
    ret
ENDFUNC llm_align_up
