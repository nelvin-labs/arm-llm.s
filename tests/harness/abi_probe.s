// Test-only AAPCS64 probe: abi_call(fn, a0, a1, a2) -> fn's (x0, x1).
// Loads distinct canaries into every callee-saved register, calls fn, and ORs a bit for
// each register fn failed to preserve into abi_violations:
//   bits 0-9 = x19-x28, bits 10-17 = d8-d15, bit 18 = sp/x29 mismatch.

.text
.global abi_call
.type   abi_call, %function
.p2align 2
abi_call:
    stp     x29, x30, [sp, #-160]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    stp     x23, x24, [sp, #48]
    stp     x25, x26, [sp, #64]
    stp     x27, x28, [sp, #80]
    stp     d8,  d9,  [sp, #96]
    stp     d10, d11, [sp, #112]
    stp     d12, d13, [sp, #128]
    stp     d14, d15, [sp, #144]

    mov     x9, x0
    mov     x0, x1
    mov     x1, x2
    mov     x2, x3
    adrp    x10, canaries
    add     x10, x10, :lo12:canaries
    ldp     x19, x20, [x10, #0]
    ldp     x21, x22, [x10, #16]
    ldp     x23, x24, [x10, #32]
    ldp     x25, x26, [x10, #48]
    ldp     x27, x28, [x10, #64]
    ldp     d8,  d9,  [x10, #80]
    ldp     d10, d11, [x10, #96]
    ldp     d12, d13, [x10, #112]
    ldp     d14, d15, [x10, #128]
    blr     x9

    adrp    x10, canaries
    add     x10, x10, :lo12:canaries
    mov     x12, #0
.macro CHKX reg, off, bit
    ldr     x13, [x10, #\off]
    cmp     \reg, x13
    cset    x14, ne
    orr     x12, x12, x14, lsl #\bit
.endm
.macro CHKD reg, off, bit
    fmov    x15, \reg
    ldr     x13, [x10, #\off]
    cmp     x15, x13
    cset    x14, ne
    orr     x12, x12, x14, lsl #\bit
.endm
    CHKX    x19, 0, 0
    CHKX    x20, 8, 1
    CHKX    x21, 16, 2
    CHKX    x22, 24, 3
    CHKX    x23, 32, 4
    CHKX    x24, 40, 5
    CHKX    x25, 48, 6
    CHKX    x26, 56, 7
    CHKX    x27, 64, 8
    CHKX    x28, 72, 9
    CHKD    d8,  80, 10
    CHKD    d9,  88, 11
    CHKD    d10, 96, 12
    CHKD    d11, 104, 13
    CHKD    d12, 112, 14
    CHKD    d13, 120, 15
    CHKD    d14, 128, 16
    CHKD    d15, 136, 17
    mov     x13, sp
    cmp     x13, x29
    cset    x14, ne
    orr     x12, x12, x14, lsl #18
    // An sp/fp mismatch makes the frame unusable; report it and stop rather than
    // restore registers from a bogus frame.
    cbnz    x14, .Lcorrupt

    adrp    x13, abi_violations
    ldr     x14, [x13, :lo12:abi_violations]
    orr     x14, x14, x12
    str     x14, [x13, :lo12:abi_violations]

    ldp     d14, d15, [sp, #144]
    ldp     d12, d13, [sp, #128]
    ldp     d10, d11, [sp, #112]
    ldp     d8,  d9,  [sp, #96]
    ldp     x27, x28, [sp, #80]
    ldp     x25, x26, [sp, #64]
    ldp     x23, x24, [sp, #48]
    ldp     x21, x22, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #160
    ret
.Lcorrupt:
    mov     x0, #99
    mov     x8, #94                 // exit_group(99)
    svc     #0
.size abi_call, . - abi_call

// abi_call_regs(fn, const uint64_t xin[8], const double din[8], uint64_t out[4])
// Like abi_call, but loads x0-x7 and d0-d7 from arrays and stores x0, x1, d0, d1 after
// the call into out[0..3], so functions with up to 8 integer and 8 FP arguments (or FP
// results) can be checked.
.global abi_call_regs
.type   abi_call_regs, %function
.p2align 2
abi_call_regs:
    stp     x29, x30, [sp, #-176]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    stp     x23, x24, [sp, #48]
    stp     x25, x26, [sp, #64]
    stp     x27, x28, [sp, #80]
    stp     d8,  d9,  [sp, #96]
    stp     d10, d11, [sp, #112]
    stp     d12, d13, [sp, #128]
    stp     d14, d15, [sp, #144]
    str     x3, [sp, #160]

    mov     x9, x0
    mov     x10, x1
    adrp    x11, canaries
    add     x11, x11, :lo12:canaries
    ldp     x19, x20, [x11, #0]
    ldp     x21, x22, [x11, #16]
    ldp     x23, x24, [x11, #32]
    ldp     x25, x26, [x11, #48]
    ldp     x27, x28, [x11, #64]
    ldp     d8,  d9,  [x11, #80]
    ldp     d10, d11, [x11, #96]
    ldp     d12, d13, [x11, #112]
    ldp     d14, d15, [x11, #128]
    ldp     d0, d1, [x2, #0]
    ldp     d2, d3, [x2, #16]
    ldp     d4, d5, [x2, #32]
    ldp     d6, d7, [x2, #48]
    ldp     x0, x1, [x10, #0]
    ldp     x2, x3, [x10, #16]
    ldp     x4, x5, [x10, #32]
    ldp     x6, x7, [x10, #48]
    blr     x9

    adrp    x10, canaries
    add     x10, x10, :lo12:canaries
    mov     x12, #0
    CHKX    x19, 0, 0
    CHKX    x20, 8, 1
    CHKX    x21, 16, 2
    CHKX    x22, 24, 3
    CHKX    x23, 32, 4
    CHKX    x24, 40, 5
    CHKX    x25, 48, 6
    CHKX    x26, 56, 7
    CHKX    x27, 64, 8
    CHKX    x28, 72, 9
    CHKD    d8,  80, 10
    CHKD    d9,  88, 11
    CHKD    d10, 96, 12
    CHKD    d11, 104, 13
    CHKD    d12, 112, 14
    CHKD    d13, 120, 15
    CHKD    d14, 128, 16
    CHKD    d15, 136, 17
    mov     x13, sp
    cmp     x13, x29
    cset    x14, ne
    orr     x12, x12, x14, lsl #18
    cbnz    x14, .Lcorrupt

    ldr     x13, [sp, #160]
    stp     x0, x1, [x13]
    stp     d0, d1, [x13, #16]
    adrp    x13, abi_violations
    ldr     x14, [x13, :lo12:abi_violations]
    orr     x14, x14, x12
    str     x14, [x13, :lo12:abi_violations]

    ldp     d14, d15, [sp, #144]
    ldp     d12, d13, [sp, #128]
    ldp     d10, d11, [sp, #112]
    ldp     d8,  d9,  [sp, #96]
    ldp     x27, x28, [sp, #80]
    ldp     x25, x26, [sp, #64]
    ldp     x23, x24, [sp, #48]
    ldp     x21, x22, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #176
    ret
.size abi_call_regs, . - abi_call_regs

// Deliberately non-compliant functions, used to prove the probe detects violations.
.global abi_bad_clobber_x23
.type   abi_bad_clobber_x23, %function
abi_bad_clobber_x23:
    mov     x23, #0
    ret
.size abi_bad_clobber_x23, . - abi_bad_clobber_x23

.global abi_bad_clobber_d12
.type   abi_bad_clobber_d12, %function
abi_bad_clobber_d12:
    movi    d12, #0
    ret
.size abi_bad_clobber_d12, . - abi_bad_clobber_d12

.section .rodata
.p2align 3
canaries:
    .quad   0x1919191919191919, 0x2020202020202020, 0x2121212121212121, 0x2222222222222222
    .quad   0x2323232323232323, 0x2424242424242424, 0x2525252525252525, 0x2626262626262626
    .quad   0x2727272727272727, 0x2828282828282828
    .quad   0x0808080808080808, 0x0909090909090909, 0x1010101010101010, 0x1111111111111111
    .quad   0x1212121212121212, 0x1313131313131313, 0x1414141414141414, 0x1515151515151515

.bss
.p2align 3
.global abi_violations
abi_violations:
    .skip   8
