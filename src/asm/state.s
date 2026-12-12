// RunState allocation: the activation buffers and FP32 KV-cache from llama2.c's
// malloc_run_state, sized for a context length ctx <= seq_len, each 64-byte aligned.
//
//   x, xb, xb2, q          dim floats each
//   hb, hb2                hidden_dim floats each
//   key_cache, value_cache n_layers * ctx * kv_dim floats each
//   att                    n_heads * ctx floats
//   logits                 vocab_size floats
//   rope_cos, rope_sin     ctx * head_size/2 floats each (filled by llm_rope_tables)

.include "defs.inc"

.text

// Per-buffer element counts, filled by .Lstate_counts into the 12-slot table at x1
// in the field order above. x0 = model, x2 = ctx. Returns x0 = 0, or 1 on overflow.
// Leaf; clobbers x3-x7.
.Lstate_counts:
    ldr     x3, [x0, #M_DIM]
    str     x3, [x1, #0]
    str     x3, [x1, #8]
    str     x3, [x1, #16]
    str     x3, [x1, #24]
    ldr     x3, [x0, #M_HIDDEN]
    str     x3, [x1, #32]
    str     x3, [x1, #40]
    ldr     x3, [x0, #M_LAYERS]
    ldr     x4, [x0, #M_KV_DIM]
    CKMUL   x5, x3, x2, x6, 1f
    CKMUL   x5, x5, x4, x6, 1f
    str     x5, [x1, #48]
    str     x5, [x1, #56]
    ldr     x3, [x0, #M_HEADS]
    CKMUL   x5, x3, x2, x6, 1f
    str     x5, [x1, #64]
    ldr     x3, [x0, #M_VOCAB]
    str     x3, [x1, #72]
    ldr     x3, [x0, #M_HEAD_SIZE]
    lsr     x3, x3, #1
    CKMUL   x5, x3, x2, x6, 1f
    str     x5, [x1, #80]
    str     x5, [x1, #88]
    mov     x0, #0
    ret
1:  mov     x0, #1
    ret

// Field offsets in RunState matching the count table order.
.section .rodata
.p2align 3
.Lstate_fields:
    .quad   S_X, S_XB, S_XB2, S_Q, S_HB, S_HB2, S_KEY_CACHE, S_VALUE_CACHE, S_ATT, S_LOGITS
    .quad   S_ROPE_COS, S_ROPE_SIN
.equ STATE_NBUF, 12
.text

// llm_state_bytes(model, ctx, out_bytes) -> status
// Total arena bytes for ctx, including alignment padding. ctx must be 1..seq_len and
// at most MAX_CTX.
.equ SB_FRAME, 32 + 8 * STATE_NBUF
.equ SB_TABLE, 32
FUNC llm_state_bytes
    stp     x29, x30, [sp, #-SB_FRAME]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    mov     x19, x2
    cbz     x1, .Lsb_ctx
    ldr     x3, [x0, #M_SEQ_LEN]
    cmp     x1, x3
    b.hi    .Lsb_ctx
    mov     x3, #MAX_CTX
    cmp     x1, x3
    b.hi    .Lsb_ctx
    mov     x2, x1
    add     x1, sp, #SB_TABLE
    bl      .Lstate_counts
    cbnz    x0, .Lsb_overflow
    mov     x20, #0                 // running total
    mov     x7, #0                  // index
    mov     x8, #4
1:  add     x9, sp, #SB_TABLE
    ldr     x3, [x9, x7, lsl #3]
    CKMUL   x3, x3, x8, x6, .Lsb_overflow
    mov     x4, #(BUF_ALIGN - 1)
    CKADD   x3, x3, x4, .Lsb_overflow
    bic     x3, x3, x4
    CKADD   x20, x20, x3, .Lsb_overflow
    add     x7, x7, #1
    cmp     x7, #STATE_NBUF
    b.lo    1b
    str     x20, [x19]
    mov     x0, #LLM_OK
    b       .Lsb_out
.Lsb_ctx:
    mov     x0, #LLM_E_CTX
    b       .Lsb_out
.Lsb_overflow:
    mov     x0, #LLM_E_OVERFLOW
.Lsb_out:
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #SB_FRAME
    ret
ENDFUNC llm_state_bytes

// llm_state_alloc(model, ctx, state) -> status
// Maps one zero-filled arena and carves every RunState buffer from it. On failure the
// whole state struct is zero.
.equ SA_FRAME, 64 + 8 * STATE_NBUF
.equ SA_TABLE, 64
FUNC llm_state_alloc
    stp     x29, x30, [sp, #-SA_FRAME]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    stp     x23, x24, [sp, #48]
    mov     x19, x0                 // model
    mov     x20, x1                 // ctx
    mov     x21, x2                 // state
    LA      x9, llm_last_errno
    str     xzr, [x9]
    ZERO_BYTES x21, STATE_BYTES, x9     // x0/x1 (model, ctx) untouched

    add     x2, x21, #S_TOTAL_BYTES
    bl      llm_state_bytes
    cbnz    x0, .Lsa_out

    add     x0, x21, #S_ARENA
    ldr     x1, [x21, #S_TOTAL_BYTES]
    bl      llm_arena_init
    cbnz    x0, .Lsa_out

    mov     x0, x19
    add     x1, sp, #SA_TABLE
    mov     x2, x20
    bl      .Lstate_counts          // cannot overflow: llm_state_bytes already checked

    mov     x22, #0                 // index
    LA      x23, .Lstate_fields
1:  add     x9, sp, #SA_TABLE
    ldr     x1, [x9, x22, lsl #3]
    lsl     x1, x1, #2
    add     x0, x21, #S_ARENA
    mov     x2, #BUF_ALIGN
    bl      llm_arena_alloc
    cbz     x0, .Lsa_nomem
    ldr     x9, [x23, x22, lsl #3]
    str     x0, [x21, x9]
    add     x22, x22, #1
    cmp     x22, #STATE_NBUF
    b.lo    1b

    str     x20, [x21, #S_CTX]
    ldr     x3, [x19, #M_LAYERS]
    ldr     x4, [x19, #M_KV_DIM]
    mul     x5, x3, x20
    mul     x5, x5, x4
    lsl     x5, x5, #3              // 2 caches x 4 bytes; bounded by the checked total
    str     x5, [x21, #S_KV_BYTES]
    mov     x0, x19
    mov     x1, x21
    bl      llm_rope_tables
    mov     x0, #LLM_OK
    b       .Lsa_out
.Lsa_nomem:
    add     x0, x21, #S_ARENA
    bl      llm_arena_free
    mov     x0, #LLM_E_NOMEM
.Lsa_out:
    cbz     x0, 9f                  // on failure the whole state is zero: no stale pointers
    ZERO_BYTES x21, STATE_BYTES, x9
9:
    ldp     x23, x24, [sp, #48]
    ldp     x21, x22, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #SA_FRAME
    ret
ENDFUNC llm_state_alloc

// llm_state_free(state)
FUNC llm_state_free
    add     x0, x0, #S_ARENA
    b       llm_arena_free
ENDFUNC llm_state_free

.section .rodata
.p2align 3
.global llm_state_struct_bytes
llm_state_struct_bytes:
    .quad   STATE_BYTES
