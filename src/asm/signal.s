// Process signal policy (Milestone 4).
//
// llm_signals_init() -> status
//   SIGPIPE -> SIG_IGN. A reader that has gone away then shows up as EPIPE from write,
//   which the caller reports, instead of killing the process silently.
//   SIGBUS -> llm_sigbus_handler. Touching a page of a mapped file that has been
//   truncated raises SIGBUS (MAP_PRIVATE does not help for pages not yet copied).
//   The handler reports that and exits 1.
//   SIGBUS is then unblocked (rt_sigprocmask SIG_UNBLOCK): a launcher can pass a
//   blocked SIGBUS through exec, and a fault-generated SIGBUS while blocked is
//   undefined behaviour, so the handler would never run (review M04-01). Only the
//   SIGBUS bit is cleared; the rest of the inherited mask is kept.
//   Every other signal keeps whatever disposition and mask the process inherited
//   through exec (review M04-02): nothing is reset. If rt_sigaction or rt_sigprocmask
//   fails, returns LLM_E_SIGNAL with errno in llm_last_errno.
//
// llm_sigbus_handler(sig, info, ucontext): never returns. Async-signal-safe: raw write
//   of a fixed message to fd 2, then exit_group(1). No restorer is needed because it
//   never returns.

.include "defs.inc"

.text

FUNC llm_signals_init
    stp     x29, x30, [sp, #-48]!
    mov     x29, sp
    mov     x9, #SIG_IGN
    stp     x9, xzr, [sp, #(16 + SA_HANDLER)]       // handler, flags
    stp     xzr, xzr, [sp, #(16 + SA_RESTORER_PTR)] // restorer, mask
    mov     x0, #SIGPIPE
    add     x1, sp, #16
    mov     x2, #0
    mov     x3, #SIGSET_BYTES
    bl      sys_rt_sigaction
    tbnz    x0, #63, 1f
    LA      x9, llm_sigbus_handler
    stp     x9, xzr, [sp, #(16 + SA_HANDLER)]
    stp     xzr, xzr, [sp, #(16 + SA_RESTORER_PTR)]
    mov     x0, #SIGBUS
    add     x1, sp, #16
    mov     x2, #0
    mov     x3, #SIGSET_BYTES
    bl      sys_rt_sigaction
    tbnz    x0, #63, 1f
    mov     x9, #(1 << (SIGBUS - 1))                // kernel sigset bit for SIGBUS
    str     x9, [sp, #16]
    mov     x0, #SIG_UNBLOCK
    add     x1, sp, #16
    mov     x2, #0
    mov     x3, #SIGSET_BYTES
    bl      sys_rt_sigprocmask
    tbnz    x0, #63, 1f
    mov     x0, #LLM_OK
    b       2f
1:  neg     x0, x0
    LA      x9, llm_last_errno
    str     x0, [x9]
    mov     x0, #LLM_E_SIGNAL
2:  ldp     x29, x30, [sp], #48
    ret
ENDFUNC llm_signals_init

FUNC llm_sigbus_handler
    mov     x0, #STDERR
    LA      x1, sigbus_msg
    mov     x2, #SIGBUS_MSG_LEN
    mov     x8, #SYS_write
    svc     #0
1:  mov     x0, #1
    mov     x8, #SYS_exit_group
    svc     #0
    b       1b
ENDFUNC llm_sigbus_handler

.section .rodata
sigbus_msg:
    .ascii  "arm-llm: error: bus error (SIGBUS): a mapped model or tokenizer file was "
    .ascii  "truncated or became unreadable while in use\n"
.equ SIGBUS_MSG_LEN, . - sigbus_msg
