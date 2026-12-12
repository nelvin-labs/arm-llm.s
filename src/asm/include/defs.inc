// Shared constants, struct layouts and macros for every production module.
// Struct layouts are mirrored in tests/harness/llm_api.h; keep the two in sync.

// ---- Linux AArch64 syscall numbers (asm-generic table) ----
.equ SYS_openat,        56
.equ SYS_close,         57
.equ SYS_read,          63
.equ SYS_write,         64
.equ SYS_fstat,         80
.equ SYS_ppoll,         73
.equ SYS_exit_group,    94
.equ SYS_clock_gettime, 113
.equ SYS_rt_sigaction,  134
.equ SYS_rt_sigprocmask, 135
.equ SYS_munmap,        215
.equ SYS_mmap,          222
.equ CLOCK_REALTIME,    0
.equ CLOCK_MONOTONIC,   1

.equ AT_FDCWD,          -100
.equ O_RDONLY,          0
.equ O_NOCTTY,          0x100
.equ O_NONBLOCK,        0x800
.equ O_CLOEXEC,         0x80000
.equ PROT_READ,         1
.equ PROT_WRITE,        2
.equ MAP_PRIVATE,       0x02
.equ MAP_ANONYMOUS,     0x20
.equ EINTR,             4
.equ EIO,               5
.equ EAGAIN,            11      // == EWOULDBLOCK on Linux
.equ POLLOUT,           4
.equ SIGBUS,            7
.equ SIGPIPE,           13
.equ SIG_IGN,           1
.equ SIG_UNBLOCK,       1       // rt_sigprocmask "how"
.equ SIGSET_BYTES,      8       // kernel sigset_t (rt_sigaction's sigsetsize)
// struct sigaction as the AArch64 kernel reads it (it has SA_RESTORER)
.equ SA_HANDLER,        0
.equ SA_FLAGS,          8
.equ SA_RESTORER_PTR,   16
.equ SA_MASK,           24
.equ SIGACTION_BYTES,   32

.equ STDOUT,            1
.equ STDERR,            2

// struct stat (asm-generic, 128 bytes)
.equ STAT_BYTES,        128
.equ STAT_MODE,         16
.equ STAT_SIZE,         48
.equ S_IFMT,            0xF000
.equ S_IFREG,           0x8000

// ---- Status codes (0 = success, positive = failure) ----
.equ LLM_OK,            0
.equ LLM_E_OPEN,        1
.equ LLM_E_FSTAT,       2
.equ LLM_E_NOT_REGULAR, 3
.equ LLM_E_TOO_SMALL,   4
.equ LLM_E_FORMAT,      5
.equ LLM_E_BAD_VALUE,   6
.equ LLM_E_HEADS,       7
.equ LLM_E_KV_HEADS,    8
.equ LLM_E_HEAD_ODD,    9
.equ LLM_E_OVERFLOW,    10
.equ LLM_E_TRUNCATED,   11
.equ LLM_E_TRAILING,    12
.equ LLM_E_MMAP,        13
.equ LLM_E_CTX,         14
.equ LLM_E_NOMEM,       15
.equ LLM_E_TOKEN,       16
.equ LLM_E_POS,         17
.equ LLM_E_TOK_HEADER,  18      // tokenizer max_token_length outside 1..65535
.equ LLM_E_TOK_LEN,     19      // a token length outside 0..max_token_length
.equ LLM_E_TOK_NUL,     20      // a token string contains a NUL byte
.equ LLM_E_TOK_DUP,     21      // two tokens have the same string
.equ LLM_E_TOK_SPACE,   22      // no " " token, needed to encode a non-empty prompt
.equ LLM_E_PROMPT,      23      // prompt tokens exceed the context length
.equ LLM_E_WRITE,       24      // writing generated text failed
.equ LLM_E_CLOCK,       25      // the realtime clock failed while choosing a default seed
.equ LLM_E_SIGNAL,      26      // rt_sigaction failed while installing the signal policy
.equ LLM_E_COUNT,       27

// Statuses that come from a failed syscall: only these are reported with "(errno=E)".
.equ LLM_ERRNO_STATUSES, (1 << LLM_E_OPEN) | (1 << LLM_E_FSTAT) | (1 << LLM_E_MMAP) | (1 << LLM_E_NOMEM) | (1 << LLM_E_WRITE) | (1 << LLM_E_CLOCK) | (1 << LLM_E_SIGNAL)

// Largest supported context length: keeps every RoPE angle pos*freq below 2^20, the
// range where llm_sincos's 3-part reduction is accurate (freq <= 1).
.equ MAX_CTX,           0x100000

// ---- Legacy llama2.c checkpoint ----
.equ HEADER_BYTES,      28          // 7 x int32
.equ CKPT_MAGIC_V1,     0x616b3432  // "ak42": newer export formats, unsupported
.equ INT32_MAX,         0x7fffffff

// ---- Model (200 bytes, all fields 8 bytes) ----
.equ M_DIM,             0
.equ M_HIDDEN,          8
.equ M_LAYERS,          16
.equ M_HEADS,           24
.equ M_KV_HEADS,        32
.equ M_VOCAB,           40
.equ M_SEQ_LEN,         48
.equ M_SHARED,          56
.equ M_HEAD_SIZE,       64
.equ M_KV_DIM,          72
.equ M_FILE_SIZE,       80
.equ M_MAP_BASE,        88
.equ M_TOK_EMB,         96
.equ M_RMS_ATT,         104
.equ M_WQ,              112
.equ M_WK,              120
.equ M_WV,              128
.equ M_WO,              136
.equ M_RMS_FFN,         144
.equ M_W1,              152
.equ M_W2,              160
.equ M_W3,              168
.equ M_RMS_FINAL,       176
.equ M_WCLS,            184
.equ M_EXPECTED_SIZE,   192
.equ MODEL_BYTES,       200

// ---- Arena (24 bytes) ----
.equ A_BASE,            0
.equ A_SIZE,            8
.equ A_USED,            16
.equ ARENA_BYTES,       24

// ---- RunState (144 bytes); buffers carved from the embedded arena ----
.equ S_CTX,             0
.equ S_ARENA,           8
.equ S_X,               32
.equ S_XB,              40
.equ S_XB2,             48
.equ S_HB,              56
.equ S_HB2,             64
.equ S_Q,               72
.equ S_KEY_CACHE,       80
.equ S_VALUE_CACHE,     88
.equ S_ATT,             96
.equ S_LOGITS,          104
.equ S_KV_BYTES,        112
.equ S_TOTAL_BYTES,     120
.equ S_ROPE_COS,        128     // [ctx][head_size/2] cos(pos * freq_j), float
.equ S_ROPE_SIN,        136     // [ctx][head_size/2] sin(pos * freq_j), float
.equ STATE_BYTES,       144

.equ BUF_ALIGN,         64          // Cortex-A53 L1 data cache line

// ---- Tokenizer (104 bytes) ----
// TK_ENT[i] = file offset of token i's bytes | (length << 48)
.equ TK_MAP_BASE,       0
.equ TK_MAP_SIZE,       8
.equ TK_VOCAB,          16
.equ TK_MAXLEN,         24
.equ TK_ARENA,          32      // 24-byte arena
.equ TK_ENT,            56      // u64[vocab]
.equ TK_SCORES,         64      // f32[vocab]
.equ TK_SORTED,         72      // u32[vocab], ids in byte-lexicographic order
.equ TK_BUF,            80      // scratch, 2*max_token_length + 8 bytes
.equ TK_SPACE_ID,       88      // id of " ", or -1
.equ TK_BYTES,          96      // 256-byte table: byte i = i (decoded raw-byte pieces)
.equ TOK_BYTES,         104
.equ TK_MAXLEN_LIMIT,   65535
.equ TK_LEN_SHIFT,      48

// ---- Sampler (64 bytes) ----
.equ SP_VOCAB,          0
.equ SP_TEMP,           8       // f32
.equ SP_TOPP,           12      // f32
.equ SP_TOPK,           16      // 0 = off
.equ SP_RNG,            24      // xorshift* state
.equ SP_PROBIDX,        32      // {f32 prob, u32 index}[vocab]
.equ SP_ARENA,          40      // 24-byte arena
.equ SAMPLER_BYTES,     64

// ---- Mapped file (16 bytes), filled by llm_map_file ----
.equ MF_BASE,           0
.equ MF_SIZE,           8

// ---- Macros ----

// Load the address of a symbol (±4 GiB, PC-relative).
.macro LA reg, sym
    adrp    \reg, \sym
    add     \reg, \reg, :lo12:\sym
.endm

// dst = a * b, branching to \fail on unsigned 64-bit overflow. Clobbers \tmp.
.macro CKMUL dst, a, b, tmp, fail
    umulh   \tmp, \a, \b
    cbnz    \tmp, \fail
    mul     \dst, \a, \b
.endm

// dst = a + b, branching to \fail on unsigned 64-bit overflow.
.macro CKADD dst, a, b, fail
    adds    \dst, \a, \b
    b.cs    \fail
.endm

// Zero \bytes (a multiple of 8) at [\base]. Clobbers \tmp and flags.
.macro ZERO_BYTES base, bytes, tmp
    mov     \tmp, #0
.Lzb\@:
    str     xzr, [\base, \tmp]
    add     \tmp, \tmp, #8
    cmp     \tmp, #\bytes
    b.lo    .Lzb\@
.endm

.macro FUNC name
    .global \name
    .type   \name, %function
    .p2align 2
\name:
.endm

.macro ENDFUNC name
    .size   \name, . - \name
.endm
