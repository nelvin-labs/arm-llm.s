// Transformer forward pass for one token at one position (run.c forward()).
//
// llm_forward(model, state, token, pos) -> status
//   LLM_E_TOKEN if token >= vocab_size, LLM_E_POS if pos >= state->ctx; in both cases
//   the state is untouched. On success state->logits holds vocab_size logits, and the
//   key/value cache rows at pos are written for every layer.

.include "defs.inc"

.equ FW_FRAME,   208
.equ FW_DIM,     96
.equ FW_HID,     104
.equ FW_KVD,     112
.equ FW_L,       120
.equ FW_COS,     128
.equ FW_SIN,     136
.equ FW_HS,      144
.equ FW_SDD,     152      // dim*dim*4
.equ FW_SDK,     160      // dim*kv_dim*4
.equ FW_SDH,     168      // dim*hidden*4
.equ FW_DIMB,    176      // dim*4
.equ FW_KVLB,    184      // ctx*kv_dim*4
.equ FW_KPOS,    192      // pos*kv_dim*4

.text

// x0 <- key/value cache row for (layer x22, pos) given the cache base field offset
.macro KV_ROW field
    ldr     x0, [x20, #\field]
    ldr     x9, [sp, #FW_KVLB]
    madd    x0, x22, x9, x0
    ldr     x9, [sp, #FW_KPOS]
    add     x0, x0, x9
.endm

// \dst <- model->\field + layer * stride(local \stride)
.macro LAYER_W dst, field, stride
    ldr     \dst, [x19, #\field]
    ldr     x9, [sp, #\stride]
    madd    \dst, x22, x9, \dst
.endm

FUNC llm_forward
    ldr     x9, [x0, #M_VOCAB]
    cmp     x2, x9
    b.hs    .Lfw_bad_token
    ldr     x9, [x1, #S_CTX]
    cmp     x3, x9
    b.hs    .Lfw_bad_pos

    stp     x29, x30, [sp, #-FW_FRAME]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    stp     x23, x24, [sp, #48]
    stp     x25, x26, [sp, #64]
    stp     x27, x28, [sp, #80]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x3

    ldr     x10, [x19, #M_DIM]
    str     x10, [sp, #FW_DIM]
    ldr     x11, [x19, #M_HIDDEN]
    str     x11, [sp, #FW_HID]
    ldr     x12, [x19, #M_KV_DIM]
    str     x12, [sp, #FW_KVD]
    ldr     x13, [x19, #M_LAYERS]
    str     x13, [sp, #FW_L]
    ldr     x14, [x19, #M_HEAD_SIZE]
    str     x14, [sp, #FW_HS]
    lsl     x15, x10, #2
    str     x15, [sp, #FW_DIMB]
    mul     x9, x15, x10
    str     x9, [sp, #FW_SDD]
    mul     x9, x15, x12
    str     x9, [sp, #FW_SDK]
    mul     x9, x15, x11
    str     x9, [sp, #FW_SDH]
    ldr     x9, [x20, #S_CTX]
    lsl     x16, x12, #2                // kv row bytes
    mul     x9, x9, x16
    str     x9, [sp, #FW_KVLB]
    mul     x9, x21, x16
    str     x9, [sp, #FW_KPOS]
    lsr     x9, x14, #1                 // head_size / 2
    mul     x9, x9, x21
    lsl     x9, x9, #2
    ldr     x16, [x20, #S_ROPE_COS]
    add     x16, x16, x9
    str     x16, [sp, #FW_COS]
    ldr     x16, [x20, #S_ROPE_SIN]
    add     x16, x16, x9
    str     x16, [sp, #FW_SIN]

    ldr     x23, [x20, #S_X]
    ldr     x24, [x20, #S_XB]
    ldr     x25, [x20, #S_Q]
    ldr     x26, [x20, #S_HB]
    ldr     x27, [x20, #S_HB2]
    ldr     x28, [x20, #S_XB2]

    // x = token_embedding[token]
    ldr     x9, [x19, #M_TOK_EMB]
    madd    x9, x2, x15, x9
    mov     x11, x23
    mov     x12, x10
1:  ldr     w13, [x9], #4
    str     w13, [x11], #4
    subs    x12, x12, #1
    b.ne    1b

    mov     x22, #0                     // layer
.Lfw_layer:
    ldr     x9, [sp, #FW_L]
    cmp     x22, x9
    b.hs    .Lfw_final

    // xb = rmsnorm(x, rms_att[l])
    mov     x0, x24
    mov     x1, x23
    LAYER_W x2, M_RMS_ATT, FW_DIMB
    ldr     x3, [sp, #FW_DIM]
    bl      llm_rmsnorm
    // q = wq[l] @ xb
    mov     x0, x25
    mov     x1, x24
    LAYER_W x2, M_WQ, FW_SDD
    ldr     x3, [sp, #FW_DIM]
    ldr     x4, [sp, #FW_DIM]
    bl      llm_matmul
    // k = wk[l] @ xb, written straight into the key cache at pos
    KV_ROW  S_KEY_CACHE
    mov     x1, x24
    LAYER_W x2, M_WK, FW_SDK
    ldr     x3, [sp, #FW_DIM]
    ldr     x4, [sp, #FW_KVD]
    bl      llm_matmul
    // v = wv[l] @ xb, into the value cache at pos
    KV_ROW  S_VALUE_CACHE
    mov     x1, x24
    LAYER_W x2, M_WV, FW_SDK
    ldr     x3, [sp, #FW_DIM]
    ldr     x4, [sp, #FW_KVD]
    bl      llm_matmul
    // RoPE on q and k
    KV_ROW  S_KEY_CACHE
    mov     x1, x0
    mov     x0, x25
    ldr     x2, [sp, #FW_COS]
    ldr     x3, [sp, #FW_SIN]
    ldr     x4, [sp, #FW_DIM]
    ldr     x5, [sp, #FW_KVD]
    ldr     x6, [sp, #FW_HS]
    bl      llm_rope
    // attention -> xb
    mov     x0, x19
    mov     x1, x20
    mov     x2, x22
    mov     x3, x21
    bl      llm_attention
    // xb2 = wo[l] @ xb; x += xb2
    mov     x0, x28
    mov     x1, x24
    LAYER_W x2, M_WO, FW_SDD
    ldr     x3, [sp, #FW_DIM]
    ldr     x4, [sp, #FW_DIM]
    bl      llm_matmul
    mov     x0, x23
    mov     x1, x28
    ldr     x2, [sp, #FW_DIM]
    bl      llm_add
    // xb = rmsnorm(x, rms_ffn[l])
    mov     x0, x24
    mov     x1, x23
    LAYER_W x2, M_RMS_FFN, FW_DIMB
    ldr     x3, [sp, #FW_DIM]
    bl      llm_rmsnorm
    // hb = w1[l] @ xb; hb2 = w3[l] @ xb
    mov     x0, x26
    mov     x1, x24
    LAYER_W x2, M_W1, FW_SDH
    ldr     x3, [sp, #FW_DIM]
    ldr     x4, [sp, #FW_HID]
    bl      llm_matmul
    mov     x0, x27
    mov     x1, x24
    LAYER_W x2, M_W3, FW_SDH
    ldr     x3, [sp, #FW_DIM]
    ldr     x4, [sp, #FW_HID]
    bl      llm_matmul
    // hb = silu(hb) * hb2
    mov     x0, x26
    mov     x1, x27
    ldr     x2, [sp, #FW_HID]
    bl      llm_swiglu
    // xb = w2[l] @ hb; x += xb
    mov     x0, x24
    mov     x1, x26
    LAYER_W x2, M_W2, FW_SDH
    ldr     x3, [sp, #FW_HID]
    ldr     x4, [sp, #FW_DIM]
    bl      llm_matmul
    mov     x0, x23
    mov     x1, x24
    ldr     x2, [sp, #FW_DIM]
    bl      llm_add

    add     x22, x22, #1
    b       .Lfw_layer

.Lfw_final:
    mov     x0, x23
    mov     x1, x23
    ldr     x2, [x19, #M_RMS_FINAL]
    ldr     x3, [sp, #FW_DIM]
    bl      llm_rmsnorm
    ldr     x0, [x20, #S_LOGITS]
    mov     x1, x23
    ldr     x2, [x19, #M_WCLS]
    ldr     x3, [sp, #FW_DIM]
    ldr     x4, [x19, #M_VOCAB]
    bl      llm_matmul

    mov     x0, #LLM_OK
    ldp     x27, x28, [sp, #80]
    ldp     x25, x26, [sp, #64]
    ldp     x23, x24, [sp, #48]
    ldp     x21, x22, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #FW_FRAME
    ret
.Lfw_bad_token:
    mov     x0, #LLM_E_TOKEN
    ret
.Lfw_bad_pos:
    mov     x0, #LLM_E_POS
    ret
ENDFUNC llm_forward
