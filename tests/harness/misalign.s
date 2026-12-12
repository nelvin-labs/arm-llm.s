// Test-only: call_with_misaligned_sp(fn, a0, a1, a2) calls fn with sp 8 bytes off
// 16-byte alignment, to prove the fault harness's alignment detector works.

.text
.global call_with_misaligned_sp
.type   call_with_misaligned_sp, %function
.p2align 2
call_with_misaligned_sp:
    stp     x29, x30, [sp, #-16]!
    mov     x29, sp
    mov     x9, x0
    mov     x0, x1
    mov     x1, x2
    mov     x2, x3
    sub     sp, sp, #8
    blr     x9
    add     sp, sp, #8
    ldp     x29, x30, [sp], #16
    ret
.size call_with_misaligned_sp, . - call_with_misaligned_sp
