// Output helpers built on sys_write: complete writes with EINTR/partial-write handling,
// C-string output and unsigned decimal formatting.

.include "defs.inc"

.text

// llm_write_all(fd, buf, len) -> 0, or -errno. Retries EINTR, resumes partial writes,
// and treats a zero-byte write (no progress) as -EIO so it can never spin forever.
// EAGAIN (a non-blocking fd that is full) waits in ppoll(POLLOUT, no timeout), retried
// on EINTR, then retries the write. A ppoll error is returned; POLLERR/POLLHUP make
// the retried write report its own error (EPIPE, EBADF). It blocks, never spins.
FUNC llm_write_all
    stp     x29, x30, [sp, #-48]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    str     x21, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
1:  cbz     x21, 3f
    mov     x0, x19
    mov     x1, x20
    mov     x2, x21
    bl      sys_write
    cmn     x0, #EINTR
    b.eq    1b
    cmn     x0, #EAGAIN
    b.eq    5f
    cmp     x0, #0
    b.lt    4f
    b.eq    2f
    add     x20, x20, x0
    sub     x21, x21, x0
    b       1b
2:  mov     x0, #-EIO
    b       4f
5:  str     w19, [sp, #40]          // struct pollfd {int fd; short events, revents}
    mov     w9, #POLLOUT
    strh    w9, [sp, #44]
    strh    wzr, [sp, #46]
    add     x0, sp, #40
    mov     x1, #1
    mov     x2, #0                  // no timeout
    mov     x3, #0                  // no signal mask change
    mov     x4, #0
    bl      sys_ppoll
    cmn     x0, #EINTR
    b.eq    5b
    tbnz    x0, #63, 4f             // ppoll failed: return its -errno
    b       1b                      // writable, or an error the write will report
3:  mov     x0, #0
4:  ldr     x21, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #48
    ret
ENDFUNC llm_write_all

// llm_puts(fd, cstr) -> 0, or -errno. No newline is appended.
FUNC llm_puts
    stp     x29, x30, [sp, #-32]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    mov     x0, x1
    bl      llm_strlen
    mov     x2, x0
    mov     x0, x19
    mov     x1, x20
    bl      llm_write_all
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #32
    ret
ENDFUNC llm_puts

// llm_put_fixed6(fd, double v) -> 0, or -errno. Writes a non-negative v as
// "<integer>.<6 digits>", rounded to nearest (like printf "%f" for v < 1e12).
FUNC llm_put_fixed6
    stp     x29, x30, [sp, #-48]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    mov     x19, x0
    movz    x9, #0x8480, lsl #32
    movk    x9, #0x412E, lsl #48    // 1e6 = 0x412E848000000000
    fmov    d1, x9
    fmul    d0, d0, d1
    frintn  d0, d0
    fcvtzu  x9, d0
    mov     x10, #0x4240
    movk    x10, #0xF, lsl #16      // 1000000
    udiv    x1, x9, x10
    msub    x20, x1, x10, x9        // fractional part, 0..999999
    mov     x0, x19
    bl      llm_put_u64
    tbnz    x0, #63, 9f
    mov     w9, #'.'
    strb    w9, [sp, #32]
    mov     x10, #10                // six digits at sp+33..38, least significant first
    add     x11, sp, #38
1:  udiv    x12, x20, x10
    msub    x13, x12, x10, x20
    add     w13, w13, #'0'
    strb    w13, [x11], #-1
    mov     x20, x12
    add     x14, sp, #32
    cmp     x11, x14
    b.hi    1b
    mov     x0, x19
    add     x1, sp, #32
    mov     x2, #7
    bl      llm_write_all
9:  ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #48
    ret
ENDFUNC llm_put_fixed6

// llm_put_u64(fd, value) -> 0, or -errno. Writes value in decimal.
FUNC llm_put_u64
    stp     x29, x30, [sp, #-48]!
    mov     x29, sp
    add     x2, sp, #48             // digits are built backwards into sp+16..sp+47
    mov     x3, x2
    mov     x4, #10
1:  udiv    x5, x1, x4
    msub    x6, x5, x4, x1
    add     w6, w6, #'0'
    strb    w6, [x3, #-1]!
    mov     x1, x5
    cbnz    x1, 1b
    sub     x2, x2, x3
    mov     x1, x3
    bl      llm_write_all
    ldp     x29, x30, [sp], #48
    ret
ENDFUNC llm_put_u64
