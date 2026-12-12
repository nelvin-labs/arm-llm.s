// Legacy FP32 llama2.c checkpoint loading.
//
// File layout (llama2.c export.py legacy_export, mirrored by run.c memory_map_weights):
//   int32 dim, hidden_dim, n_layers, n_heads, n_kv_heads, vocab_size, seq_len
//   float token_embedding[vocab*dim]
//   float rms_att[L*dim], wq[L*dim*dim], wk[L*dim*kv_dim], wv[L*dim*kv_dim],
//         wo[L*dim*dim], rms_ffn[L*dim], w1[L*dim*hidden], w2[L*hidden*dim],
//         w3[L*dim*hidden], rms_final[dim]
//   float freq_cis_real[seq_len*head_size/2], freq_cis_imag[same]   (legacy, unused)
//   float wcls[vocab*dim]       only when vocab_size < 0 (unshared classifier)
// The file must be exactly as long as its config implies.

.include "defs.inc"

.text

// Records the next tensor: field <- base + cursor; cursor += count * 4 (checked).
// Uses x19 base, x21 model, x14 cursor, x16 = 4; clobbers x9, x15.
.macro PLACE field, count
    CKMUL   x15, \count, x16, x9, .Lp_overflow
    add     x9, x19, x14
    str     x9, [x21, #\field]
    CKADD   x14, x14, x15, .Lp_overflow
.endm

.macro SKIP count
    CKMUL   x15, \count, x16, x9, .Lp_overflow
    CKADD   x14, x14, x15, .Lp_overflow
.endm

// llm_model_parse(base, file_size, model) -> status
// Validates the header at base and fills model with the config, derived sizes and
// tensor pointers (base + offset). Only the 28 header bytes are ever dereferenced,
// and only after file_size has been checked to cover them.
FUNC llm_model_parse
    stp     x29, x30, [sp, #-96]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    stp     x23, x24, [sp, #48]
    stp     x25, x26, [sp, #64]
    stp     x27, x28, [sp, #80]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    str     x19, [x21, #M_MAP_BASE]
    str     x20, [x21, #M_FILE_SIZE]
    str     xzr, [x21, #M_EXPECTED_SIZE]

    cmp     x20, #HEADER_BYTES
    b.lo    .Lp_too_small

    ldr     w9, [x19]
    movz    w10, #(CKPT_MAGIC_V1 & 0xffff)
    movk    w10, #(CKPT_MAGIC_V1 >> 16), lsl #16
    cmp     w9, w10
    b.eq    .Lp_format

    ldrsw   x22, [x19, #0]          // dim
    ldrsw   x23, [x19, #4]          // hidden_dim
    ldrsw   x24, [x19, #8]          // n_layers
    ldrsw   x25, [x19, #12]         // n_heads
    ldrsw   x26, [x19, #16]         // n_kv_heads
    ldrsw   x27, [x19, #20]         // vocab_size (negative = unshared classifier)
    ldrsw   x28, [x19, #24]         // seq_len

    cmp     x22, #0
    b.le    .Lp_bad_value
    cmp     x23, #0
    b.le    .Lp_bad_value
    cmp     x24, #0
    b.le    .Lp_bad_value
    cmp     x25, #0
    b.le    .Lp_bad_value
    cmp     x26, #0
    b.le    .Lp_bad_value
    cmp     x28, #0
    b.le    .Lp_bad_value

    mov     x11, #1                 // shared classifier
    cmp     x27, #0
    b.eq    .Lp_bad_value
    b.gt    1f
    mov     x11, #0
    neg     x27, x27
    mov     x9, #INT32_MAX
    cmp     x27, x9                 // |INT32_MIN| is not a valid vocab size
    b.hi    .Lp_bad_value
1:
    udiv    x12, x22, x25           // head_size
    msub    x9, x12, x25, x22
    cbnz    x9, .Lp_heads
    cmp     x26, x25
    b.hi    .Lp_kv_heads
    udiv    x9, x25, x26
    msub    x9, x9, x26, x25
    cbnz    x9, .Lp_kv_heads
    tbnz    x12, #0, .Lp_head_odd
    mul     x13, x26, x12           // kv_dim; both factors < 2^31

    str     x22, [x21, #M_DIM]
    str     x23, [x21, #M_HIDDEN]
    str     x24, [x21, #M_LAYERS]
    str     x25, [x21, #M_HEADS]
    str     x26, [x21, #M_KV_HEADS]
    str     x27, [x21, #M_VOCAB]
    str     x28, [x21, #M_SEQ_LEN]
    str     x11, [x21, #M_SHARED]
    str     x12, [x21, #M_HEAD_SIZE]
    str     x13, [x21, #M_KV_DIM]

    mov     x14, #HEADER_BYTES
    mov     x16, #4

    CKMUL   x10, x27, x22, x9, .Lp_overflow         // vocab * dim
    PLACE   M_TOK_EMB, x10
    CKMUL   x17, x24, x22, x9, .Lp_overflow         // x17 = L * dim (reused)
    PLACE   M_RMS_ATT, x17
    CKMUL   x10, x17, x22, x9, .Lp_overflow         // L * dim * dim
    PLACE   M_WQ, x10
    CKMUL   x10, x17, x13, x9, .Lp_overflow         // L * dim * kv_dim
    PLACE   M_WK, x10
    PLACE   M_WV, x10
    CKMUL   x10, x17, x22, x9, .Lp_overflow
    PLACE   M_WO, x10
    PLACE   M_RMS_FFN, x17
    CKMUL   x10, x17, x23, x9, .Lp_overflow         // L * dim * hidden
    PLACE   M_W1, x10
    PLACE   M_W2, x10
    PLACE   M_W3, x10
    PLACE   M_RMS_FINAL, x22
    lsr     x10, x12, #1
    CKMUL   x10, x28, x10, x9, .Lp_overflow         // seq_len * head_size / 2
    SKIP    x10                                     // freq_cis_real
    SKIP    x10                                     // freq_cis_imag

    cbz     x11, 2f
    ldr     x9, [x21, #M_TOK_EMB]
    str     x9, [x21, #M_WCLS]
    b       3f
2:  CKMUL   x10, x27, x22, x9, .Lp_overflow
    PLACE   M_WCLS, x10
3:
    str     x14, [x21, #M_EXPECTED_SIZE]
    cmp     x20, x14
    b.lo    .Lp_truncated
    b.hi    .Lp_trailing
    mov     x0, #LLM_OK
    b       .Lp_out

.Lp_too_small:  mov x0, #LLM_E_TOO_SMALL
                b   .Lp_out
.Lp_format:     mov x0, #LLM_E_FORMAT
                b   .Lp_out
.Lp_bad_value:  mov x0, #LLM_E_BAD_VALUE
                b   .Lp_out
.Lp_heads:      mov x0, #LLM_E_HEADS
                b   .Lp_out
.Lp_kv_heads:   mov x0, #LLM_E_KV_HEADS
                b   .Lp_out
.Lp_head_odd:   mov x0, #LLM_E_HEAD_ODD
                b   .Lp_out
.Lp_overflow:   mov x0, #LLM_E_OVERFLOW
                b   .Lp_out
.Lp_truncated:  mov x0, #LLM_E_TRUNCATED
                b   .Lp_out
.Lp_trailing:   mov x0, #LLM_E_TRAILING
.Lp_out:
    ldp     x27, x28, [sp, #80]
    ldp     x25, x26, [sp, #64]
    ldp     x23, x24, [sp, #48]
    ldp     x21, x22, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #96
    ret
ENDFUNC llm_model_parse

// llm_model_open(path, model) -> status
// Opens path read-only, checks it is a regular file, maps it PROT_READ/MAP_PRIVATE
// and parses it. The fd is closed before returning; on failure nothing stays mapped
// and model->map_base is 0. Syscall failures record errno in llm_last_errno.
.equ OPEN_FRAME, 48 + STAT_BYTES
.equ OPEN_STAT,  48
FUNC llm_model_open
    stp     x29, x30, [sp, #-OPEN_FRAME]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    mov     x19, x0                 // path, later the status
    mov     x20, x1                 // model
    LA      x9, llm_last_errno
    str     xzr, [x9]
    str     xzr, [x20, #M_MAP_BASE]
    str     xzr, [x20, #M_FILE_SIZE]

1:  mov     x0, #AT_FDCWD
    mov     x1, x19
    mov     x2, #(O_RDONLY | O_CLOEXEC)
    mov     x3, #0
    bl      sys_openat
    cmn     x0, #EINTR
    b.eq    1b
    tbnz    x0, #63, .Lo_open_fail
    mov     x21, x0                 // fd

    mov     x0, x21
    add     x1, sp, #OPEN_STAT
    bl      sys_fstat
    tbnz    x0, #63, .Lo_fstat_fail
    ldr     w9, [sp, #(OPEN_STAT + STAT_MODE)]
    and     w9, w9, #S_IFMT
    cmp     w9, #S_IFREG
    b.ne    .Lo_not_regular
    ldr     x22, [sp, #(OPEN_STAT + STAT_SIZE)]
    cmp     x22, #HEADER_BYTES
    b.lt    .Lo_too_small

    mov     x0, #0
    mov     x1, x22
    mov     x2, #PROT_READ
    mov     x3, #MAP_PRIVATE
    mov     x4, x21
    mov     x5, #0
    bl      sys_mmap
    cmn     x0, #4095
    b.hs    .Lo_mmap_fail

    mov     x1, x22
    mov     x2, x20
    bl      llm_model_parse
    mov     x19, x0
    cbz     x19, .Lo_close
    ldr     x0, [x20, #M_MAP_BASE]
    mov     x1, x22
    bl      sys_munmap
    str     xzr, [x20, #M_MAP_BASE]
    b       .Lo_close

.Lo_open_fail:
    neg     x0, x0
    LA      x9, llm_last_errno
    str     x0, [x9]
    mov     x0, #LLM_E_OPEN
    b       .Lo_out
.Lo_fstat_fail:
    neg     x0, x0
    LA      x9, llm_last_errno
    str     x0, [x9]
    mov     x19, #LLM_E_FSTAT
    b       .Lo_close
.Lo_not_regular:
    mov     x19, #LLM_E_NOT_REGULAR
    b       .Lo_close
.Lo_too_small:
    mov     x19, #LLM_E_TOO_SMALL
    b       .Lo_close
.Lo_mmap_fail:
    neg     x0, x0
    LA      x9, llm_last_errno
    str     x0, [x9]
    mov     x19, #LLM_E_MMAP
.Lo_close:
    mov     x0, x21                 // close(2) is never retried on Linux: the fd is gone
    bl      sys_close
    mov     x0, x19
.Lo_out:
    ldp     x21, x22, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #OPEN_FRAME
    ret
ENDFUNC llm_model_open

// llm_model_close(model): unmaps the checkpoint. Safe to call twice.
FUNC llm_model_close
    stp     x29, x30, [sp, #-32]!
    mov     x29, sp
    str     x19, [sp, #16]
    mov     x19, x0
    ldr     x0, [x19, #M_MAP_BASE]
    cbz     x0, 1f
    ldr     x1, [x19, #M_FILE_SIZE]
    bl      sys_munmap
    str     xzr, [x19, #M_MAP_BASE]
1:  ldr     x19, [sp, #16]
    ldp     x29, x30, [sp], #32
    ret
ENDFUNC llm_model_close

.section .rodata
.p2align 3
.global llm_model_struct_bytes
llm_model_struct_bytes:
    .quad   MODEL_BYTES
