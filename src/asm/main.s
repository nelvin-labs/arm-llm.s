// Program entry point and command-line handling.
//
//   arm-llm <model.bin> [-n steps] [-i prompt] [-t temperature] [-p topp] [-k topk]
//                       [-s seed] [-z tokenizer] [-c context] [--info]
//
// Generates text as run.c's generate mode. Defaults follow run.c: -t 1.0, -p 0.9,
// -n 256, -z tokenizer.bin, empty prompt; seed 0 or absent means CLOCK_REALTIME
// seconds. -c sets the context length (default seq_len). --info only loads,
// validates and prints the model summary. Generated text goes to stdout, diagnostics
// to stderr. Exit status: 0 ok, 1 runtime error, 2 usage error.

.include "defs.inc"

.equ EXIT_RUNTIME, 1
.equ EXIT_USAGE,   2

// Option registers in _start:
//   x19 argc, x20 argv, x21 model path, x22 ctx, x23 argv index, x24/x25 scratch,
//   x26 ctx given, x27 info flag; everything else lives in g_opts.
.equ O_STEPS,   0
.equ O_PROMPT,  8
.equ O_TOKPATH, 16
.equ O_TOPK,    24
.equ O_SEED,    32
.equ O_TEMP,    40      // f32
.equ O_TOPP,    44      // f32

.text

FUNC _start
    mov     x29, #0
    mov     x30, #0
    ldr     x19, [sp]               // argc
    add     x20, sp, #8             // argv
    bl      llm_signals_init        // SIGPIPE ignored, SIGBUS reported (signal.s)
    cbnz    x0, .Lplain_error
    LA      x9, g_opts
    mov     x10, #256
    str     x10, [x9, #O_STEPS]
    LA      x10, str_empty
    str     x10, [x9, #O_PROMPT]
    LA      x10, str_default_tok
    str     x10, [x9, #O_TOKPATH]
    str     xzr, [x9, #O_TOPK]
    str     xzr, [x9, #O_SEED]
    fmov    s0, #1.0
    str     s0, [x9, #O_TEMP]
    movz    w10, #0x6666
    movk    w10, #0x3F66, lsl #16   // 0.9f
    str     w10, [x9, #O_TOPP]
    cmp     x19, #2
    b.lo    .Lusage
    ldr     x21, [x20, #8]          // model path
    ldrb    w9, [x21]
    cmp     w9, #'-'
    b.eq    .Lusage_path_first
    mov     x22, #0
    mov     x26, #0
    mov     x27, #0
    mov     x23, #2

.Largs:
    cmp     x23, x19
    b.hs    .Largs_done
    ldr     x24, [x20, x23, lsl #3]
    mov     x0, x24
    LA      x1, str_opt_info
    bl      llm_streq
    cbz     x0, 1f
    mov     x27, #1
    add     x23, x23, #1
    b       .Largs
1:  ldrb    w9, [x24]               // must be exactly "-x"
    cmp     w9, #'-'
    b.ne    .Lusage_unknown
    ldrb    w9, [x24, #2]
    cbnz    w9, .Lusage_unknown
    ldrb    w9, [x24, #1]
    cbz     w9, .Lusage_unknown
    add     x10, x23, #1
    cmp     x10, x19
    b.hs    .Lusage_missing
    ldr     x25, [x20, x10, lsl #3]  // value
    LA      x10, g_opts
    cmp     w9, #'n'
    b.eq    .Lopt_n
    cmp     w9, #'i'
    b.eq    .Lopt_i
    cmp     w9, #'t'
    b.eq    .Lopt_t
    cmp     w9, #'p'
    b.eq    .Lopt_p
    cmp     w9, #'k'
    b.eq    .Lopt_k
    cmp     w9, #'s'
    b.eq    .Lopt_s
    cmp     w9, #'z'
    b.eq    .Lopt_z
    cmp     w9, #'c'
    b.eq    .Lopt_c
    b       .Lusage_unknown
.Lopt_n:
    mov     x0, x25
    bl      llm_parse_u64
    cbnz    x1, .Lusage_bad
    LA      x10, g_opts
    str     x0, [x10, #O_STEPS]
    b       .Lopt_next
.Lopt_i:
    str     x25, [x10, #O_PROMPT]
    b       .Lopt_next
.Lopt_z:
    str     x25, [x10, #O_TOKPATH]
    b       .Lopt_next
.Lopt_t:
    mov     x0, x25
    add     x1, x10, #O_TEMP
    bl      llm_parse_f32
    cbnz    x0, .Lusage_bad
    b       .Lopt_next
.Lopt_p:
    mov     x0, x25
    add     x1, x10, #O_TOPP
    bl      llm_parse_f32
    cbnz    x0, .Lusage_bad
    LA      x10, g_opts
    ldr     s0, [x10, #O_TOPP]
    fmov    s1, #1.0
    fcmp    s0, s1
    b.gt    .Lusage_bad             // top-p must be in [0, 1]
    b       .Lopt_next
.Lopt_k:
    mov     x0, x25
    bl      llm_parse_u64
    cbnz    x1, .Lusage_bad
    LA      x10, g_opts
    str     x0, [x10, #O_TOPK]
    b       .Lopt_next
.Lopt_s:
    mov     x0, x25
    bl      llm_parse_u64
    cbnz    x1, .Lusage_bad
    LA      x10, g_opts
    str     x0, [x10, #O_SEED]
    b       .Lopt_next
.Lopt_c:
    mov     x0, x25
    bl      llm_parse_u64
    cbnz    x1, .Lusage_bad
    mov     x22, x0
    mov     x26, #1
.Lopt_next:
    add     x23, x23, #2
    b       .Largs

.Largs_done:
    mov     x0, x21
    LA      x1, g_model
    bl      llm_model_open
    cbnz    x0, .Lmodel_error
    LA      x0, g_model
    cbnz    x26, 1f
    ldr     x22, [x0, #M_SEQ_LEN]
1:  mov     x1, x22
    LA      x2, g_state
    bl      llm_state_alloc
    cbnz    x0, .Lplain_error
    cbz     x27, 2f
    bl      .Lprint_summary         // --info
    mov     x0, #0
    bl      sys_exit_group

2:  LA      x24, g_opts             // steps: 0 or more than ctx -> ctx
    ldr     x9, [x24, #O_STEPS]
    cbz     x9, 3f
    cmp     x9, x22
    b.ls    4f
3:  str     x22, [x24, #O_STEPS]
4:  ldr     x0, [x24, #O_TOKPATH]
    LA      x9, g_model
    ldr     x1, [x9, #M_VOCAB]
    LA      x2, g_tok
    bl      llm_tok_load
    cbnz    x0, .Ltok_error

    ldr     x9, [x24, #O_SEED]      // seed 0 -> (unsigned int) time(NULL), as run.c
    cbnz    x9, 5f
    add     x0, x24, #O_SEED
    bl      llm_clock_seed          // a failed clock read is an error, never a made-up seed
    cbnz    x0, .Lplain_error
5:  LA      x0, g_sampler
    LA      x9, g_model
    ldr     x1, [x9, #M_VOCAB]
    ldr     s0, [x24, #O_TEMP]
    ldr     s1, [x24, #O_TOPP]
    ldr     x2, [x24, #O_TOPK]
    ldr     x3, [x24, #O_SEED]
    bl      llm_sampler_init
    cbnz    x0, .Lplain_error

    LA      x0, g_model
    LA      x1, g_state
    LA      x2, g_tok
    LA      x3, g_sampler
    ldr     x4, [x24, #O_PROMPT]
    ldr     x5, [x24, #O_STEPS]
    bl      llm_generate
    cbnz    x0, .Lplain_error
    mov     x0, #0
    bl      sys_exit_group

.Lmodel_error:
    LA      x1, str_kind_model
    mov     x2, x21
    mov     x3, #1                  // model size details
    bl      .Lprint_error
    mov     x0, #EXIT_RUNTIME
    bl      sys_exit_group
.Ltok_error:
    LA      x1, str_kind_tok
    LA      x9, g_opts
    ldr     x2, [x9, #O_TOKPATH]
    mov     x3, #0
    bl      .Lprint_error
    mov     x0, #EXIT_RUNTIME
    bl      sys_exit_group
.Lplain_error:
    mov     x1, #0
    mov     x2, #0
    mov     x3, #0
    bl      .Lprint_error
    mov     x0, #EXIT_RUNTIME
    bl      sys_exit_group

.Lusage_path_first:
    LA      x0, str_err_path_first
    mov     x1, #0
    b       .Lusage_detail
.Lusage_unknown:
    LA      x0, str_err_unknown
    mov     x1, x24
    b       .Lusage_detail
.Lusage_missing:
    LA      x0, str_err_missing
    mov     x1, x24
    b       .Lusage_detail
.Lusage_bad:
    mov     x0, #STDERR             // "invalid value for -x: v"
    LA      x1, str_prefix_err
    bl      llm_puts
    mov     x0, #STDERR
    LA      x1, str_err_bad
    bl      llm_puts
    mov     x0, #STDERR
    mov     x1, x24
    bl      llm_puts
    mov     x0, #STDERR
    LA      x1, str_colon
    bl      llm_puts
    mov     x0, #STDERR
    mov     x1, x25
    bl      llm_puts
    b       2f
.Lusage_detail:                     // x0 message, x1 optional argument
    mov     x19, x0
    mov     x20, x1
    mov     x0, #STDERR
    LA      x1, str_prefix_err
    bl      llm_puts
    mov     x0, #STDERR
    mov     x1, x19
    bl      llm_puts
    cbz     x20, 2f
    mov     x0, #STDERR
    mov     x1, x20
    bl      llm_puts
2:  mov     x0, #STDERR
    LA      x1, str_newline
    bl      llm_puts
.Lusage:
    mov     x0, #STDERR
    LA      x1, str_usage
    bl      llm_puts
    mov     x0, #EXIT_USAGE
    bl      sys_exit_group
ENDFUNC _start

// .Lprint_error(status, kind_or_0, path_or_0, size_details)
//   "arm-llm: error: [<kind>: ]<message>[ (expected N bytes, file has M bytes)]
//    [ (errno=E)][: <path>]\n"
.Lprint_error:
    stp     x29, x30, [sp, #-48]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    mov     x19, x0
    mov     x20, x2
    mov     x21, x1
    mov     x22, x3
    mov     x0, #STDERR
    LA      x1, str_prefix_err
    bl      llm_puts
    cbz     x21, 1f
    mov     x0, #STDERR
    mov     x1, x21
    bl      llm_puts
    mov     x0, #STDERR
    LA      x1, str_colon
    bl      llm_puts
1:  LA      x9, err_messages
    ldr     x1, [x9, x19, lsl #3]
    mov     x0, #STDERR
    bl      llm_puts
    cbz     x22, 2f
    cmp     x19, #LLM_E_TRUNCATED
    b.eq    3f
    cmp     x19, #LLM_E_TRAILING
    b.ne    2f
3:  mov     x0, #STDERR
    LA      x1, str_expected
    bl      llm_puts
    LA      x9, g_model
    ldr     x1, [x9, #M_EXPECTED_SIZE]
    mov     x0, #STDERR
    bl      llm_put_u64
    mov     x0, #STDERR
    LA      x1, str_file_has
    bl      llm_puts
    LA      x9, g_model
    ldr     x1, [x9, #M_FILE_SIZE]
    mov     x0, #STDERR
    bl      llm_put_u64
    mov     x0, #STDERR
    LA      x1, str_bytes_close
    bl      llm_puts
2:  movz    x9, #(LLM_ERRNO_STATUSES & 0xffff)    // errno only for syscall failures
    movk    x9, #(LLM_ERRNO_STATUSES >> 16), lsl #16
    lsr     x9, x9, x19
    tbz     x9, #0, 4f
    LA      x9, llm_last_errno
    ldr     x1, [x9]
    cbz     x1, 4f
    mov     x0, #STDERR
    LA      x1, str_errno
    bl      llm_puts
    LA      x9, llm_last_errno
    ldr     x1, [x9]
    mov     x0, #STDERR
    bl      llm_put_u64
    mov     x0, #STDERR
    LA      x1, str_paren_close
    bl      llm_puts
4:  cbz     x20, 5f
    mov     x0, #STDERR
    LA      x1, str_colon
    bl      llm_puts
    mov     x0, #STDERR
    mov     x1, x20
    bl      llm_puts
5:  mov     x0, #STDERR
    LA      x1, str_newline
    bl      llm_puts
    ldp     x21, x22, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #48
    ret

// .Lprint_summary: walks summary_table, printing each label and, unless the source is
// SUM_NONE, the 64-bit field it names.
.equ SUM_MODEL, 0
.equ SUM_STATE, 1
.equ SUM_NONE,  2
.Lprint_summary:
    stp     x29, x30, [sp, #-32]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    LA      x19, summary_table
1:  ldr     x1, [x19]
    cbz     x1, 4f
    mov     x0, #STDERR
    bl      llm_puts
    ldr     x9, [x19, #8]
    cmp     x9, #SUM_NONE
    b.eq    3f
    LA      x20, g_model
    cmp     x9, #SUM_MODEL
    b.eq    2f
    LA      x20, g_state
2:  ldr     x10, [x19, #16]
    ldr     x1, [x20, x10]
    mov     x0, #STDERR
    bl      llm_put_u64
3:  add     x19, x19, #24
    b       1b
4:  ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #32
    ret

.section .rodata
.p2align 3
err_messages:
    .quad   str_e_ok, str_e_open, str_e_fstat, str_e_not_regular, str_e_too_small
    .quad   str_e_format, str_e_bad_value, str_e_heads, str_e_kv_heads, str_e_head_odd
    .quad   str_e_overflow, str_e_truncated, str_e_trailing, str_e_mmap, str_e_ctx
    .quad   str_e_nomem, str_e_token, str_e_pos, str_e_tok_header, str_e_tok_len
    .quad   str_e_tok_nul, str_e_tok_dup, str_e_tok_space, str_e_prompt, str_e_write
    .quad   str_e_clock, str_e_signal
.if (. - err_messages) != (LLM_E_COUNT * 8)
.error "err_messages must have exactly LLM_E_COUNT entries"
.endif

summary_table:
    .quad   str_s_dim,      SUM_MODEL, M_DIM
    .quad   str_s_hidden,   SUM_MODEL, M_HIDDEN
    .quad   str_s_layers,   SUM_MODEL, M_LAYERS
    .quad   str_s_heads,    SUM_MODEL, M_HEADS
    .quad   str_s_kv_heads, SUM_MODEL, M_KV_HEADS
    .quad   str_s_vocab,    SUM_MODEL, M_VOCAB
    .quad   str_s_seq_len,  SUM_MODEL, M_SEQ_LEN
    .quad   str_s_head_sz,  SUM_MODEL, M_HEAD_SIZE
    .quad   str_s_kv_dim,   SUM_MODEL, M_KV_DIM
    .quad   str_s_shared,   SUM_MODEL, M_SHARED
    .quad   str_s_file,     SUM_MODEL, M_FILE_SIZE
    .quad   str_s_ctx,      SUM_STATE, S_CTX
    .quad   str_s_kv_bytes, SUM_STATE, S_KV_BYTES
    .quad   str_s_state,    SUM_STATE, S_TOTAL_BYTES
    .quad   str_newline,    SUM_NONE,  0
    .quad   0, 0, 0

str_opt_info:       .asciz "--info"
str_empty:          .asciz ""
str_default_tok:    .asciz "tokenizer.bin"
str_kind_model:     .asciz "model"
str_kind_tok:       .asciz "tokenizer"
str_usage:          .ascii "usage: arm-llm <model.bin> [-n steps] [-i prompt] [-t temperature] [-p topp]\n"
                    .asciz "                           [-k topk] [-s seed] [-z tokenizer] [-c context] [--info]\n"
str_prefix_err:     .asciz "arm-llm: error: "
str_err_path_first: .asciz "the model path must be the first argument"
str_err_unknown:    .asciz "unknown option: "
str_err_missing:    .asciz "missing value for "
str_err_bad:        .asciz "invalid value for "
str_expected:       .asciz " (expected "
str_file_has:       .asciz " bytes, file has "
str_bytes_close:    .asciz " bytes)"
str_errno:          .asciz " (errno="
str_paren_close:    .asciz ")"
str_colon:          .asciz ": "
str_newline:        .asciz "\n"

str_e_ok:           .asciz "success"
str_e_open:         .asciz "cannot open file"
str_e_fstat:        .asciz "cannot stat file"
str_e_not_regular:  .asciz "not a regular file"
str_e_too_small:    .asciz "file is too small to contain a header"
str_e_format:       .asciz "unsupported checkpoint format (llama2.c 'ak42' export); only the legacy FP32 format is supported"
str_e_bad_value:    .asciz "invalid config: every dimension must be a positive 32-bit value"
str_e_heads:        .asciz "invalid config: dim is not divisible by n_heads"
str_e_kv_heads:     .asciz "invalid config: n_kv_heads must divide n_heads"
str_e_head_odd:     .asciz "invalid config: head_size must be even for RoPE"
str_e_overflow:     .asciz "invalid config: tensor sizes overflow 64-bit arithmetic"
str_e_truncated:    .asciz "file is truncated"
str_e_trailing:     .asciz "file has trailing data"
str_e_mmap:         .asciz "cannot memory-map file"
str_e_ctx:          .asciz "invalid context length: must be between 1 and the model's seq_len (at most 1048576)"
str_e_nomem:        .asciz "cannot allocate memory"
str_e_token:        .asciz "token id out of range for the vocabulary"
str_e_pos:          .asciz "position beyond the context length"
str_e_tok_header:   .asciz "invalid header: max_token_length must be 1..65535"
str_e_tok_len:      .asciz "token length out of range"
str_e_tok_nul:      .asciz "token string contains a NUL byte"
str_e_tok_dup:      .asciz "two tokens have the same string"
str_e_tok_space:    .asciz "vocabulary has no \" \" token, needed to encode a non-empty prompt"
str_e_prompt:       .asciz "prompt does not fit in the context length"
str_e_write:        .asciz "cannot write generated text to stdout"
str_e_clock:        .asciz "cannot read the clock to choose a random seed (use -s to set one)"
str_e_signal:       .asciz "cannot install the signal policy"

str_s_dim:          .asciz "arm-llm: model ok\n  dim="
str_s_hidden:       .asciz " hidden_dim="
str_s_layers:       .asciz " n_layers="
str_s_heads:        .asciz " n_heads="
str_s_kv_heads:     .asciz " n_kv_heads="
str_s_vocab:        .asciz " vocab_size="
str_s_seq_len:      .asciz " seq_len="
str_s_head_sz:      .asciz "\n  head_size="
str_s_kv_dim:       .asciz " kv_dim="
str_s_shared:       .asciz " shared_classifier="
str_s_file:         .asciz "\n  file_bytes="
str_s_ctx:          .asciz "\n  context="
str_s_kv_bytes:     .asciz " kv_cache_bytes="
str_s_state:        .asciz " state_bytes="

.bss
.p2align 6
g_model:
    .skip   MODEL_BYTES
.p2align 6
g_state:
    .skip   STATE_BYTES
.p2align 6
g_tok:
    .skip   TOK_BYTES
.p2align 6
g_sampler:
    .skip   SAMPLER_BYTES
.p2align 6
g_opts:
    .skip   64
