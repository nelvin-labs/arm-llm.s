// llama2.c BPE tokenizer (run.c build_tokenizer / str_lookup / encode / decode /
// safe_printf at the pinned commit).
//
// tokenizer.bin: int32 max_token_length, then vocab_size records of
//   { f32 score, int32 len, len bytes }.
// Token strings are (pointer, length) pairs into the read-only mapping. Because the
// loader rejects NUL bytes, they compare exactly as run.c's C strings do (strcmp
// order = unsigned-byte lexicographic order).
//
// llm_tok_load(path, vocab_size, tok)                  -> status
// llm_tok_free(tok)
// llm_tok_lookup(tok, bytes, len)                      -> id, or -1
// llm_tok_encode(tok, text, bos, eos, u32 *out, u64 *n) -> status
// llm_tok_decode(tok, prev, token, out[2] = {ptr, len})
// llm_piece_printable(ptr, len)                        -> 1 if run.c would print it

.include "defs.inc"

.text

// \ptr, \len <- string of token \id (64-bit register) of tokenizer \T. Clobbers \tmp.
.macro TOKSTR T, id, ptr, len, tmp
    ldr     \tmp, [\T, #TK_ENT]
    ldr     \tmp, [\tmp, \id, lsl #3]
    lsr     \len, \tmp, #TK_LEN_SHIFT
    and     \tmp, \tmp, #0x0000FFFFFFFFFFFF
    ldr     \ptr, [\T, #TK_MAP_BASE]
    add     \ptr, \ptr, \tmp
.endm

// .Ltok_cmp(a, alen, b, blen) -> x0 = -1 / 0 / 1 (unsigned bytes, then length).
// Local helper: clobbers only x0 and x4-x7.
.Ltok_cmp:
    cmp     x1, x3
    csel    x4, x1, x3, lo
    mov     x5, #0
1:  cmp     x5, x4
    b.hs    2f
    ldrb    w6, [x0, x5]
    ldrb    w7, [x2, x5]
    cmp     w6, w7
    b.ne    3f
    add     x5, x5, #1
    b       1b
2:  cmp     x1, x3
3:  cset    x0, hi
    csinv   x0, x0, xzr, hs
    ret

// llm_tok_lookup(tok, bytes, len) -> id or -1   (run.c str_lookup, binary search)
FUNC llm_tok_lookup
    stp     x29, x30, [sp, #-64]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    stp     x23, x24, [sp, #48]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    mov     x22, #0                 // lo
    ldr     x23, [x19, #TK_VOCAB]   // hi
1:  cmp     x22, x23
    b.hs    3f
    add     x24, x22, x23
    lsr     x24, x24, #1            // mid
    ldr     x9, [x19, #TK_SORTED]
    ldr     w9, [x9, x24, lsl #2]   // id
    TOKSTR  x19, x9, x2, x3, x8
    mov     x0, x20
    mov     x1, x21
    bl      .Ltok_cmp               // key vs token (x9 survives)
    cbz     x0, 4f
    tbnz    x0, #63, 2f
    add     x22, x24, #1
    b       1b
2:  mov     x23, x24
    b       1b
3:  mov     x0, #-1
    b       5f
4:  mov     x0, x9
5:  ldp     x23, x24, [sp, #48]
    ldp     x21, x22, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #64
    ret
ENDFUNC llm_tok_lookup

// Heapsort of tok->sorted (u32 ids) by token string. x0 = tok.
.equ HS_FRAME, 96
.Ltok_sort:
    stp     x29, x30, [sp, #-HS_FRAME]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    stp     x23, x24, [sp, #48]
    stp     x25, x26, [sp, #64]
    mov     x19, x0
    ldr     x20, [x19, #TK_SORTED]
    ldr     x21, [x19, #TK_VOCAB]   // n
    // heapify: start = n/2 - 1 .. 0
    lsr     x22, x21, #1
1:  cbz     x22, 2f
    sub     x22, x22, #1
    mov     x23, x22                // root
    mov     x25, x21                // end (exclusive)
    bl      .Lhs_sift
    b       1b
    // extract: end = n-1 .. 1
2:  mov     x22, x21
3:  cmp     x22, #1
    b.ls    4f
    sub     x22, x22, #1
    ldr     w9, [x20]
    ldr     w10, [x20, x22, lsl #2]
    str     w10, [x20]
    str     w9, [x20, x22, lsl #2]
    mov     x23, #0
    mov     x25, x22
    bl      .Lhs_sift
    b       3b
4:  ldp     x25, x26, [sp, #64]
    ldp     x23, x24, [sp, #48]
    ldp     x21, x22, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #HS_FRAME
    ret

// Sift-down for .Ltok_sort: root x23, end x25, array x20, tok x19. Uses x24, x26.
.Lhs_sift:
    stp     x29, x30, [sp, #-16]!
    mov     x29, sp
1:  lsl     x24, x23, #1
    add     x24, x24, #1            // child
    cmp     x24, x25
    b.hs    9f
    add     x26, x24, #1
    cmp     x26, x25
    b.hs    2f
    ldr     w9, [x20, x24, lsl #2]
    ldr     w10, [x20, x26, lsl #2]
    TOKSTR  x19, x9, x0, x1, x8
    TOKSTR  x19, x10, x2, x3, x8
    bl      .Ltok_cmp               // child < child+1 ?
    tbz     x0, #63, 2f
    mov     x24, x26
2:  ldr     w9, [x20, x23, lsl #2]
    ldr     w10, [x20, x24, lsl #2]
    TOKSTR  x19, x9, x0, x1, x8
    TOKSTR  x19, x10, x2, x3, x8
    bl      .Ltok_cmp               // root < child ?
    tbz     x0, #63, 9f
    ldr     w9, [x20, x23, lsl #2]
    ldr     w10, [x20, x24, lsl #2]
    str     w10, [x20, x23, lsl #2]
    str     w9, [x20, x24, lsl #2]
    mov     x23, x24
    b       1b
9:  ldp     x29, x30, [sp], #16
    ret

// llm_tok_load(path, vocab_size, tok) -> status
// On failure nothing stays mapped or allocated and tok is all zero except
// tok->space_id = -1.
.equ TL_FRAME, 112
.equ TL_MF,    96
FUNC llm_tok_load
    stp     x29, x30, [sp, #-TL_FRAME]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    stp     x23, x24, [sp, #48]
    stp     x25, x26, [sp, #64]
    stp     x27, x28, [sp, #80]
    mov     x21, x0                 // path
    mov     x20, x1                 // vocab
    mov     x19, x2                 // tok
    ZERO_BYTES x19, TOK_BYTES, x9
    mov     x9, #-1
    str     x9, [x19, #TK_SPACE_ID]
    mov     x9, #INT32_MAX
    mov     x28, #LLM_E_TOK_HEADER
    cbz     x20, .Ltl_fail_early
    cmp     x20, x9
    b.hi    .Ltl_fail_early

    mov     x0, x21
    mov     x1, #4
    add     x2, sp, #TL_MF
    bl      llm_map_file
    mov     x28, x0
    cbnz    x28, .Ltl_fail_early
    ldp     x22, x23, [sp, #TL_MF]  // base, size
    stp     x22, x23, [x19, #TK_MAP_BASE]
    str     x20, [x19, #TK_VOCAB]

    ldrsw   x24, [x22]              // max_token_length
    mov     x28, #LLM_E_TOK_HEADER
    cmp     x24, #1
    b.lt    .Ltl_fail
    mov     x9, #TK_MAXLEN_LIMIT
    cmp     x24, x9
    b.gt    .Ltl_fail
    str     x24, [x19, #TK_MAXLEN]

    // arena: ent V*8, scores V*4, sorted V*4, buf 2*maxlen+8, bytes 256; each 64-aligned
    lsl     x9, x20, #3
    add     x9, x9, #63
    lsl     x10, x20, #2
    add     x10, x10, #63
    and     x10, x10, #~63
    add     x9, x9, x10
    add     x9, x9, x10
    lsl     x10, x24, #1
    add     x10, x10, #(8 + 63)
    add     x9, x9, x10
    add     x9, x9, #(256 + 64 + 64)
    and     x9, x9, #~63            // all terms < 2^36: no overflow
    add     x0, x19, #TK_ARENA
    mov     x1, x9
    bl      llm_arena_init
    mov     x28, x0
    cbnz    x28, .Ltl_fail
    .macro TL_ALLOC field, bytes_reg
        add     x0, x19, #TK_ARENA
        mov     x1, \bytes_reg
        mov     x2, #BUF_ALIGN
        bl      llm_arena_alloc
        mov     x28, #LLM_E_NOMEM
        cbz     x0, .Ltl_fail
        str     x0, [x19, #\field]
    .endm
    lsl     x25, x20, #3
    TL_ALLOC TK_ENT, x25
    lsl     x25, x20, #2
    TL_ALLOC TK_SCORES, x25
    TL_ALLOC TK_SORTED, x25
    lsl     x25, x24, #1
    add     x25, x25, #8
    TL_ALLOC TK_BUF, x25
    mov     x25, #256
    TL_ALLOC TK_BYTES, x25

    // records
    mov     x25, #4                 // offset
    mov     x26, #0                 // i
    ldr     x27, [x19, #TK_ENT]
1:  cmp     x26, x20
    b.hs    5f
    sub     x9, x23, x25            // bytes left (offset <= size always)
    mov     x28, #LLM_E_TRUNCATED
    cmp     x9, #8
    b.lo    .Ltl_fail
    ldr     w10, [x22, x25]         // score bits (unaligned load)
    ldr     x11, [x19, #TK_SCORES]
    str     w10, [x11, x26, lsl #2]
    add     x9, x25, #4
    ldrsw   x10, [x22, x9]          // len
    add     x25, x25, #8
    mov     x28, #LLM_E_TOK_LEN
    tbnz    x10, #63, .Ltl_fail
    cmp     x10, x24
    b.gt    .Ltl_fail
    sub     x9, x23, x25
    mov     x28, #LLM_E_TRUNCATED
    cmp     x10, x9
    b.hi    .Ltl_fail
    mov     x28, #LLM_E_TOK_NUL
    mov     x11, #0
2:  cmp     x11, x10
    b.hs    3f
    add     x12, x25, x11
    ldrb    w12, [x22, x12]
    cbz     w12, .Ltl_fail
    add     x11, x11, #1
    b       2b
3:  orr     x12, x25, x10, lsl #TK_LEN_SHIFT
    str     x12, [x27, x26, lsl #3]
    add     x25, x25, x10
    add     x26, x26, #1
    b       1b
5:  mov     x28, #LLM_E_TRAILING
    cmp     x25, x23
    b.ne    .Ltl_fail

    // raw-byte pieces and the identity permutation
    ldr     x9, [x19, #TK_BYTES]
    mov     x10, #0
6:  strb    w10, [x9, x10]
    add     x10, x10, #1
    cmp     x10, #256
    b.lo    6b
    ldr     x9, [x19, #TK_SORTED]
    mov     x10, #0
7:  str     w10, [x9, x10, lsl #2]
    add     x10, x10, #1
    cmp     x10, x20
    b.lo    7b
    mov     x0, x19
    bl      .Ltok_sort

    // duplicates are adjacent after sorting
    mov     x28, #LLM_E_TOK_DUP
    mov     x26, #1
8:  cmp     x26, x20
    b.hs    9f
    ldr     x9, [x19, #TK_SORTED]
    sub     x10, x26, #1
    ldr     w10, [x9, x10, lsl #2]
    ldr     w11, [x9, x26, lsl #2]
    TOKSTR  x19, x10, x0, x1, x8
    TOKSTR  x19, x11, x2, x3, x8
    bl      .Ltok_cmp
    cbz     x0, .Ltl_fail
    add     x26, x26, #1
    b       8b
9:  LA      x1, tl_space
    mov     x0, x19
    mov     x2, #1
    bl      llm_tok_lookup
    str     x0, [x19, #TK_SPACE_ID]
    mov     x0, #LLM_OK
    b       .Ltl_out

.Ltl_fail:
    add     x0, x19, #TK_ARENA
    bl      llm_arena_free
    ldp     x0, x1, [x19, #TK_MAP_BASE]
    bl      sys_munmap
    ZERO_BYTES x19, TOK_BYTES, x9
    mov     x9, #-1
    str     x9, [x19, #TK_SPACE_ID]
.Ltl_fail_early:
    mov     x0, x28
.Ltl_out:
    ldp     x27, x28, [sp, #80]
    ldp     x25, x26, [sp, #64]
    ldp     x23, x24, [sp, #48]
    ldp     x21, x22, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #TL_FRAME
    ret
ENDFUNC llm_tok_load

// llm_tok_free(tok): releases the arena and the mapping. Safe to call twice.
FUNC llm_tok_free
    stp     x29, x30, [sp, #-32]!
    mov     x29, sp
    str     x19, [sp, #16]
    mov     x19, x0
    add     x0, x19, #TK_ARENA
    bl      llm_arena_free
    ldr     x0, [x19, #TK_MAP_BASE]
    cbz     x0, 1f
    ldr     x1, [x19, #TK_MAP_SIZE]
    bl      sys_munmap
1:  ZERO_BYTES x19, TOK_BYTES, x9
    mov     x9, #-1
    str     x9, [x19, #TK_SPACE_ID]
    ldr     x19, [sp, #16]
    ldp     x29, x30, [sp], #32
    ret
ENDFUNC llm_tok_free

// llm_tok_encode(tok, text, bos, eos, u32 *tokens, u64 *n_out) -> status
// run.c encode(): BOS, dummy " " prefix (non-empty text), UTF-8 grouping with byte
// fallback (byte + 3), then best-score pair merges (strict >, first index wins, start
// at -1e10f), then EOS. tokens must hold strlen(text) + 3 entries. A non-empty text
// with no " " token gives LLM_E_TOK_SPACE (run.c would store -1). An id outside the
// vocabulary (fallback byte + 3, BOS or EOS in a tiny vocabulary) gives LLM_E_TOKEN.
.equ TE_FRAME, 112
FUNC llm_tok_encode
    stp     x29, x30, [sp, #-TE_FRAME]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    stp     x23, x24, [sp, #48]
    stp     x25, x26, [sp, #64]
    stp     x27, x28, [sp, #80]
    str     d8, [sp, #96]
    str     x5, [sp, #104]          // n_out
    mov     x19, x0
    mov     x20, x1
    mov     x22, x3                 // eos
    mov     x23, x4                 // tokens
    mov     x24, #0                 // n
    cbz     x2, 1f
    mov     w9, #1
    str     w9, [x23, x24, lsl #2]
    add     x24, x24, #1
1:  ldrb    w9, [x20]
    cbz     w9, 2f
    ldr     x9, [x19, #TK_SPACE_ID]
    tbnz    x9, #63, .Lte_no_space
    str     w9, [x23, x24, lsl #2]
    add     x24, x24, #1
2:  ldr     x21, [x19, #TK_BUF]
    mov     x25, x20                // c
    mov     x26, #0                 // str_len
.Lte_utf8:
    ldrb    w9, [x25]
    cbz     w9, .Lte_check
    and     w10, w9, #0xC0
    cmp     w10, #0x80
    csel    x26, xzr, x26, ne       // a leading or ASCII byte starts a new group
    strb    w9, [x21, x26]
    add     x26, x26, #1
    ldrb    w10, [x25, #1]
    and     w10, w10, #0xC0
    cmp     w10, #0x80
    b.ne    3f
    cmp     x26, #4
    b.lo    .Lte_next               // keep appending continuation bytes
3:  mov     x0, x19
    mov     x1, x21
    mov     x2, x26
    bl      llm_tok_lookup
    tbnz    x0, #63, 4f
    str     w0, [x23, x24, lsl #2]
    add     x24, x24, #1
    b       6f
4:  mov     x9, #0                  // byte fallback
5:  cmp     x9, x26
    b.hs    6f
    ldrb    w10, [x21, x9]
    add     w10, w10, #3
    str     w10, [x23, x24, lsl #2]
    add     x24, x24, #1
    add     x9, x9, #1
    b       5b
6:  mov     x26, #0
.Lte_next:
    add     x25, x25, #1
    b       .Lte_utf8

    // Every id so far (BOS, a byte fallback byte + 3) must name a vocabulary entry
    // before the merges read vocab[id]: a vocabulary under 259 tokens may not cover the
    // fallback range. run.c reads past its arrays here; we fail with LLM_E_TOKEN.
.Lte_check:
    ldr     x10, [x19, #TK_VOCAB]
    mov     x9, #0
1:  cmp     x9, x24
    b.hs    .Lte_merge
    ldr     w11, [x23, x9, lsl #2]
    cmp     x11, x10
    b.hs    .Lte_bad_token
    add     x9, x9, #1
    b       1b

.Lte_merge:
    movz    w9, #0x02F9
    movk    w9, #0xD015, lsl #16    // -1e10f
    fmov    s8, w9                  // best_score
    mov     x27, #-1                // best_id
    mov     x28, #-1                // best_idx
    mov     x25, #0                 // i
1:  add     x9, x25, #1
    cmp     x9, x24
    b.hs    5f
    // buf = vocab[tokens[i]] ++ vocab[tokens[i+1]]
    ldr     w10, [x23, x25, lsl #2]
    TOKSTR  x19, x10, x11, x12, x8
    mov     x13, #0
2:  cbz     x12, 3f
    ldrb    w14, [x11], #1
    strb    w14, [x21, x13]
    add     x13, x13, #1
    sub     x12, x12, #1
    b       2b
3:  add     x9, x25, #1
    ldr     w10, [x23, x9, lsl #2]
    TOKSTR  x19, x10, x11, x12, x8
4:  cbz     x12, 6f
    ldrb    w14, [x11], #1
    strb    w14, [x21, x13]
    add     x13, x13, #1
    sub     x12, x12, #1
    b       4b
6:  mov     x0, x19
    mov     x1, x21
    mov     x2, x13
    bl      llm_tok_lookup
    tbnz    x0, #63, 7f
    ldr     x9, [x19, #TK_SCORES]
    ldr     s0, [x9, x0, lsl #2]
    fcmp    s0, s8
    b.le    7f                      // strictly greater only (NaN never wins)
    fmov    s8, s0
    mov     x27, x0
    mov     x28, x25
7:  add     x25, x25, #1
    b       1b
5:  tbnz    x28, #63, .Lte_done
    str     w27, [x23, x28, lsl #2]
    add     x9, x28, #1             // shift tokens[best_idx+2..] left by one
8:  add     x10, x9, #1
    cmp     x10, x24
    b.hs    9f
    ldr     w11, [x23, x10, lsl #2]
    str     w11, [x23, x9, lsl #2]
    mov     x9, x10
    b       8b
9:  sub     x24, x24, #1
    b       .Lte_merge

.Lte_done:
    cbz     x22, 1f
    ldr     x10, [x19, #TK_VOCAB]
    cmp     x10, #2
    b.ls    .Lte_bad_token          // EOS (id 2) needs a vocabulary of 3 or more
    mov     w9, #2
    str     w9, [x23, x24, lsl #2]
    add     x24, x24, #1
1:  ldr     x9, [sp, #104]
    str     x24, [x9]
    mov     x0, #LLM_OK
    b       .Lte_out
.Lte_bad_token:
    ldr     x9, [sp, #104]
    str     x24, [x9]
    mov     x0, #LLM_E_TOKEN
    b       .Lte_out
.Lte_no_space:
    ldr     x9, [sp, #104]
    str     x24, [x9]
    mov     x0, #LLM_E_TOK_SPACE
.Lte_out:
    ldr     d8, [sp, #96]
    ldp     x27, x28, [sp, #80]
    ldp     x25, x26, [sp, #64]
    ldp     x23, x24, [sp, #48]
    ldp     x21, x22, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #TE_FRAME
    ret
ENDFUNC llm_tok_encode

// hex digit value of \c (w-register) into \v, branching to \bad if not hex. Clobbers \t.
.macro HEXVAL c, v, t, bad
    sub     \t, \c, #'0'
    cmp     \t, #9
    b.ls    101f
    orr     \t, \c, #0x20           // fold to lower case
    sub     \t, \t, #'a'
    cmp     \t, #5
    b.hi    \bad
    add     \t, \t, #10
101:mov     \v, \t
.endm

// llm_tok_decode(tok, prev, token, out[2]): run.c decode(). After BOS (prev == 1) a
// leading space is dropped. A piece starting "<0x" plus one or two hex digits is the
// raw byte with that value (sscanf "<0x%02hhX>"; only hex digits are accepted). Leaf.
FUNC llm_tok_decode
    TOKSTR  x0, x2, x4, x5, x6
    cmp     x1, #1
    b.ne    1f
    cbz     x5, 1f
    ldrb    w6, [x4]
    cmp     w6, #' '
    b.ne    1f
    add     x4, x4, #1
    sub     x5, x5, #1
1:  cmp     x5, #4
    b.lo    9f
    ldrb    w6, [x4]
    cmp     w6, #'<'
    b.ne    9f
    ldrb    w6, [x4, #1]
    cmp     w6, #'0'
    b.ne    9f
    ldrb    w6, [x4, #2]
    cmp     w6, #'x'
    b.ne    9f
    ldrb    w6, [x4, #3]
    HEXVAL  w6, w7, w8, 9f
    cmp     x5, #5
    b.lo    2f
    ldrb    w6, [x4, #4]
    HEXVAL  w6, w9, w8, 2f
    add     w7, w9, w7, lsl #4
2:  ldr     x4, [x0, #TK_BYTES]
    add     x4, x4, x7
    mov     x5, #1
9:  stp     x4, x5, [x3]
    ret
ENDFUNC llm_tok_decode

// llm_piece_printable(ptr, len) -> 1 / 0: run.c safe_printf skips empty pieces and
// single bytes that are neither isprint nor isspace in the C locale. Leaf.
FUNC llm_piece_printable
    cbz     x1, 8f
    cmp     x1, #1
    b.ne    9f
    ldrb    w2, [x0]
    sub     w3, w2, #0x20
    cmp     w3, #(0x7E - 0x20)
    b.ls    9f                      // isprint: 0x20..0x7E
    sub     w3, w2, #0x09
    cmp     w3, #(0x0D - 0x09)
    b.ls    9f                      // isspace: \t \n \v \f \r (space is printable)
8:  mov     x0, #0
    ret
9:  mov     x0, #1
    ret
ENDFUNC llm_piece_printable

.section .rodata
tl_space:
    .ascii  " "
