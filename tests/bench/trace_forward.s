// Test-only (Milestone 6): time the engine's phases. NOT production.
//
// Linked with the unchanged production (or frozen scalar) objects and
//   ld --wrap=llm_signals_init --wrap=llm_forward --wrap=llm_sample --wrap=sys_exit_group
// (Makefile: build/bench/m6/asm-*-trace). Takes CLOCK_MONOTONIC timestamps
//   - at program entry: the first call in _start is llm_signals_init
//   - before and after every llm_forward call
//   - on return from every llm_sample call, with the number of forward calls so far
// and writes them to fd 2 on exit, after everything the engine prints. Arguments and
// return values pass through untouched; only caller-saved x9-x12 and the wrappers' own
// frames are used, so callee-saved registers (x19-x28, d8-d15) are never touched.
//
// Output (the same format as tests/bench/run_trace.patch, so one parser reads both):
//   trace: entry_ns <ns>
//   trace: fwd <i> <begin_ns> <end_ns>          i = 0 .. min(calls, TR_CAP) - 1
//   trace: sample <j> <ns> <forward calls so far>
//   trace: exit_ns <ns>
//   trace: end fwd=<calls> sample=<calls> overflow=<0|1> clock_err=<0|1>
// overflow=1 means more than TR_CAP calls happened and some were not recorded;
// clock_err=1 means a clock read failed (that timestamp is 0). tools/m6_summary.py
// rejects either. Like count_forward.s, the SIGBUS handler's raw exit prints nothing.

.include "defs.inc"

.equ TR_CAP, 256

.text

// tr_now() -> x0 = CLOCK_MONOTONIC in ns, or 0 with tr_err set. Clobbers x0-x1, x8-x11.
tr_now:
    stp     x29, x30, [sp, #-32]!
    mov     x29, sp
    mov     x0, #CLOCK_MONOTONIC
    add     x1, sp, #16
    bl      sys_clock_gettime
    tbnz    x0, #63, 1f
    ldp     x9, x10, [sp, #16]
    mov     x11, #0xCA00
    movk    x11, #0x3B9A, lsl #16   // 1e9
    madd    x0, x9, x11, x10
    ldp     x29, x30, [sp], #32
    ret
1:  LA      x9, tr_err
    mov     x10, #1
    str     x10, [x9]
    mov     x0, #0
    ldp     x29, x30, [sp], #32
    ret

FUNC __wrap_llm_signals_init
    stp     x29, x30, [sp, #-48]!
    mov     x29, sp
    stp     x0, x1, [sp, #16]
    stp     x2, x3, [sp, #32]
    bl      tr_now
    LA      x9, tr_entry
    str     x0, [x9]
    ldp     x0, x1, [sp, #16]
    ldp     x2, x3, [sp, #32]
    ldp     x29, x30, [sp], #48
    b       __real_llm_signals_init
ENDFUNC __wrap_llm_signals_init

FUNC __wrap_llm_forward
    stp     x29, x30, [sp, #-64]!
    mov     x29, sp
    stp     x0, x1, [sp, #16]
    stp     x2, x3, [sp, #32]
    bl      tr_now
    LA      x9, tr_nf
    ldr     x10, [x9]
    cmp     x10, #TR_CAP
    b.hs    1f
    LA      x11, tr_fb
    str     x0, [x11, x10, lsl #3]
1:  ldp     x0, x1, [sp, #16]
    ldp     x2, x3, [sp, #32]
    bl      __real_llm_forward
    str     x0, [sp, #48]           // the status
    bl      tr_now
    LA      x9, tr_nf
    ldr     x10, [x9]
    cmp     x10, #TR_CAP
    b.hs    2f
    LA      x11, tr_fe
    str     x0, [x11, x10, lsl #3]
2:  add     x10, x10, #1
    str     x10, [x9]
    ldr     x0, [sp, #48]
    ldp     x29, x30, [sp], #64
    ret
ENDFUNC __wrap_llm_forward

FUNC __wrap_llm_sample
    stp     x29, x30, [sp, #-32]!
    mov     x29, sp
    bl      __real_llm_sample
    str     x0, [sp, #16]           // the token
    bl      tr_now
    LA      x9, tr_ns
    ldr     x10, [x9]
    cmp     x10, #TR_CAP
    b.hs    1f
    LA      x11, tr_ts
    str     x0, [x11, x10, lsl #3]
    LA      x12, tr_nf
    ldr     x12, [x12]
    LA      x11, tr_tsf
    str     x12, [x11, x10, lsl #3]
1:  add     x10, x10, #1
    str     x10, [x9]
    ldr     x0, [sp, #16]
    ldp     x29, x30, [sp], #32
    ret
ENDFUNC __wrap_llm_sample

// tr_kv(cstr label x0, value x1): writes label then the value in decimal, to fd 2.
tr_kv:
    stp     x29, x30, [sp, #-32]!
    mov     x29, sp
    str     x1, [sp, #16]
    mov     x1, x0
    mov     x0, #STDERR
    bl      llm_puts
    mov     x0, #STDERR
    ldr     x1, [sp, #16]
    bl      llm_put_u64
    ldp     x29, x30, [sp], #32
    ret

FUNC __wrap_sys_exit_group
    stp     x29, x30, [sp, #-64]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    str     x0, [sp, #48]           // the exit status
    bl      tr_now
    mov     x22, x0                 // exit time
    LA      x0, s_entry
    LA      x9, tr_entry
    ldr     x1, [x9]
    bl      tr_kv
    // forward calls
    LA      x9, tr_nf
    ldr     x20, [x9]
    cmp     x20, #TR_CAP
    mov     x9, #TR_CAP
    csel    x20, x20, x9, ls        // recorded = min(calls, TR_CAP)
    mov     x19, #0
1:  cmp     x19, x20
    b.hs    2f
    LA      x0, s_fwd
    mov     x1, x19
    bl      tr_kv
    LA      x0, s_sp
    LA      x9, tr_fb
    ldr     x1, [x9, x19, lsl #3]
    bl      tr_kv
    LA      x0, s_sp
    LA      x9, tr_fe
    ldr     x1, [x9, x19, lsl #3]
    bl      tr_kv
    add     x19, x19, #1
    b       1b
    // sampling calls
2:  LA      x9, tr_ns
    ldr     x20, [x9]
    cmp     x20, #TR_CAP
    mov     x9, #TR_CAP
    csel    x20, x20, x9, ls
    mov     x19, #0
3:  cmp     x19, x20
    b.hs    4f
    LA      x0, s_sample
    mov     x1, x19
    bl      tr_kv
    LA      x0, s_sp
    LA      x9, tr_ts
    ldr     x1, [x9, x19, lsl #3]
    bl      tr_kv
    LA      x0, s_sp
    LA      x9, tr_tsf
    ldr     x1, [x9, x19, lsl #3]
    bl      tr_kv
    add     x19, x19, #1
    b       3b
4:  LA      x0, s_exit
    mov     x1, x22
    bl      tr_kv
    LA      x0, s_end_fwd
    LA      x9, tr_nf
    ldr     x1, [x9]
    bl      tr_kv
    LA      x0, s_end_sample
    LA      x9, tr_ns
    ldr     x1, [x9]
    bl      tr_kv
    // overflow = (forward calls > TR_CAP) or (sampling calls > TR_CAP)
    LA      x9, tr_nf
    ldr     x10, [x9]
    LA      x9, tr_ns
    ldr     x11, [x9]
    cmp     x10, #TR_CAP
    cset    x1, hi
    cmp     x11, #TR_CAP
    cset    x12, hi
    orr     x1, x1, x12
    LA      x0, s_end_over
    bl      tr_kv
    LA      x0, s_end_clk
    LA      x9, tr_err
    ldr     x1, [x9]
    bl      tr_kv
    mov     x0, #STDERR
    LA      x1, s_nl
    bl      llm_puts
    ldr     x0, [sp, #48]
    ldp     x19, x20, [sp, #16]
    ldp     x21, x22, [sp, #32]
    ldp     x29, x30, [sp], #64
    b       __real_sys_exit_group
ENDFUNC __wrap_sys_exit_group

.section .rodata
s_entry:      .asciz "\ntrace: entry_ns "
s_fwd:        .asciz "\ntrace: fwd "
s_sample:     .asciz "\ntrace: sample "
s_sp:         .asciz " "
s_exit:       .asciz "\ntrace: exit_ns "
s_end_fwd:    .asciz "\ntrace: end fwd="
s_end_sample: .asciz " sample="
s_end_over:   .asciz " overflow="
s_end_clk:    .asciz " clock_err="
s_nl:         .asciz "\n"

.bss
.p2align 3
tr_entry:   .skip 8
tr_nf:      .skip 8
tr_ns:      .skip 8
tr_err:     .skip 8
tr_fb:      .skip TR_CAP * 8
tr_fe:      .skip TR_CAP * 8
tr_ts:      .skip TR_CAP * 8
tr_tsf:     .skip TR_CAP * 8
