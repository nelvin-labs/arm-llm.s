// Bump arena over a single anonymous private mapping. All run-time buffers are carved
// out up front, so token generation itself never allocates.

.include "defs.inc"

.text

// llm_arena_init(arena, size) -> status. Memory is zero-filled by the kernel.
FUNC llm_arena_init
    stp     x29, x30, [sp, #-32]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    stp     xzr, xzr, [x19, #A_BASE]
    str     xzr, [x19, #A_USED]
    cbz     x20, 1f
    mov     x0, #0
    mov     x1, x20
    mov     x2, #(PROT_READ | PROT_WRITE)
    mov     x3, #(MAP_PRIVATE | MAP_ANONYMOUS)
    mov     x4, #-1
    mov     x5, #0
    bl      sys_mmap
    cmn     x0, #4095
    b.hs    2f
    str     x0, [x19, #A_BASE]
    str     x20, [x19, #A_SIZE]
    mov     x0, #LLM_OK
    b       3f
1:  mov     x0, #LLM_E_NOMEM
    b       3f
2:  neg     x0, x0
    LA      x9, llm_last_errno
    str     x0, [x9]
    mov     x0, #LLM_E_NOMEM
3:  ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #32
    ret
ENDFUNC llm_arena_init

// llm_arena_alloc(arena, size, align) -> pointer aligned to align, or 0 if align is not a
// nonzero power of two, the arena is unmapped, or the request does not fit.
// The absolute address is aligned, not the offset: the base is only page-aligned.
FUNC llm_arena_alloc
    cbz     x2, 1f
    sub     x4, x2, #1
    tst     x2, x4
    b.ne    1f                      // not a power of two
    ldr     x6, [x0, #A_BASE]
    cbz     x6, 1f
    ldr     x3, [x0, #A_USED]
    add     x3, x6, x3              // current address; base+used lies inside the mapping
    CKADD   x3, x3, x4, 1f
    bic     x3, x3, x4              // aligned address
    sub     x3, x3, x6              // aligned offset
    CKADD   x5, x3, x1, 1f          // end offset
    ldr     x7, [x0, #A_SIZE]
    cmp     x5, x7
    b.hi    1f
    str     x5, [x0, #A_USED]
    add     x0, x6, x3
    ret
1:  mov     x0, #0
    ret
ENDFUNC llm_arena_alloc

// llm_arena_free(arena): unmaps the arena. Safe to call twice.
FUNC llm_arena_free
    stp     x29, x30, [sp, #-32]!
    mov     x29, sp
    str     x19, [sp, #16]
    mov     x19, x0
    ldr     x0, [x19, #A_BASE]
    cbz     x0, 1f
    ldr     x1, [x19, #A_SIZE]
    bl      sys_munmap
    stp     xzr, xzr, [x19, #A_BASE]
    str     xzr, [x19, #A_USED]
1:  ldr     x19, [sp, #16]
    ldp     x29, x30, [sp], #32
    ret
ENDFUNC llm_arena_free
