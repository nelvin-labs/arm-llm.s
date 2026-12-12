// Test-only (review M05-10): count the engine's own forward calls. NOT production.
//
// Linked with the unchanged production objects and
//   ld --wrap=llm_forward --wrap=sys_exit_group
// (Makefile: build/test/arm-llm-count). Every llm_forward call increments a counter and
// tail-calls the real one with its arguments untouched. Every exit path of main.s goes
// through sys_exit_group; the wrapper writes "engine forward calls: N" to fd 2 first,
// then exits with the original status. Generation, sampling and output are unchanged,
// so stdout is byte-identical to build/arm-llm's. The one exception is the SIGBUS
// handler (signal.s), which exits by a raw svc: that fatal run prints no count, and
// tools/count_engine_calls.sh rejects it (no count, exit status 1).

.include "defs.inc"

.text

FUNC __wrap_llm_forward
    LA      x9, fwd_calls
    ldr     x10, [x9]
    add     x10, x10, #1
    str     x10, [x9]
    b       __real_llm_forward
ENDFUNC __wrap_llm_forward

FUNC __wrap_sys_exit_group
    stp     x29, x30, [sp, #-32]!
    mov     x29, sp
    str     x0, [sp, #16]                   // the exit status
    mov     x0, #STDERR
    LA      x1, msg
    mov     x2, #MSG_LEN
    bl      llm_write_all
    mov     x0, #STDERR
    LA      x9, fwd_calls
    ldr     x1, [x9]
    bl      llm_put_u64
    mov     x0, #STDERR
    LA      x1, newline
    mov     x2, #1
    bl      llm_write_all
    ldr     x0, [sp, #16]
    ldp     x29, x30, [sp], #32
    b       __real_sys_exit_group
ENDFUNC __wrap_sys_exit_group

.section .rodata
msg:
    .ascii  "engine forward calls: "
.equ MSG_LEN, . - msg
newline:
    .ascii  "\n"

.bss
.p2align 3
fwd_calls:
    .skip   8
