/* C view of the production assembly API, for the dev-only test harness.
 * Layouts mirror src/asm/include/defs.inc; the static asserts and the exported
 * llm_*_struct_bytes constants catch drift. Integer arguments are 64-bit throughout:
 * AAPCS64 leaves the upper half of a 32-bit argument register unspecified. */
#ifndef LLM_API_H
#define LLM_API_H

#include <stddef.h>
#include <stdint.h>

enum {
    LLM_OK = 0, LLM_E_OPEN, LLM_E_FSTAT, LLM_E_NOT_REGULAR, LLM_E_TOO_SMALL,
    LLM_E_FORMAT, LLM_E_BAD_VALUE, LLM_E_HEADS, LLM_E_KV_HEADS, LLM_E_HEAD_ODD,
    LLM_E_OVERFLOW, LLM_E_TRUNCATED, LLM_E_TRAILING, LLM_E_MMAP, LLM_E_CTX,
    LLM_E_NOMEM, LLM_E_TOKEN, LLM_E_POS, LLM_E_COUNT
};

#define LLM_MAX_CTX (1u << 20)

typedef struct {
    uint64_t dim, hidden_dim, n_layers, n_heads, n_kv_heads, vocab_size, seq_len;
    uint64_t shared, head_size, kv_dim, file_size;
    const uint8_t *map_base;
    const float *tok_emb, *rms_att, *wq, *wk, *wv, *wo, *rms_ffn, *w1, *w2, *w3;
    const float *rms_final, *wcls;
    uint64_t expected_size;
} LlmModel;

typedef struct {
    uint8_t *base;
    uint64_t size, used;
} LlmArena;

typedef struct {
    uint64_t ctx;
    LlmArena arena;
    float *x, *xb, *xb2, *hb, *hb2, *q, *key_cache, *value_cache, *att, *logits;
    uint64_t kv_bytes, total_bytes;
    float *rope_cos, *rope_sin; /* [ctx][head_size/2] */
} LlmState;

/* Two-register (x0, x1) results, e.g. value + overflow flag. */
typedef struct {
    uint64_t value, flag;
} LlmPair;

_Static_assert(sizeof(LlmModel) == 200, "LlmModel size");
_Static_assert(offsetof(LlmModel, map_base) == 88, "M_MAP_BASE");
_Static_assert(offsetof(LlmModel, tok_emb) == 96, "M_TOK_EMB");
_Static_assert(offsetof(LlmModel, wcls) == 184, "M_WCLS");
_Static_assert(offsetof(LlmModel, expected_size) == 192, "M_EXPECTED_SIZE");
_Static_assert(sizeof(LlmArena) == 24, "LlmArena size");
_Static_assert(sizeof(LlmState) == 144, "LlmState size");
_Static_assert(offsetof(LlmState, rope_cos) == 128, "S_ROPE_COS");
_Static_assert(offsetof(LlmState, rope_sin) == 136, "S_ROPE_SIN");
_Static_assert(offsetof(LlmState, arena) == 8, "S_ARENA");
_Static_assert(offsetof(LlmState, x) == 32, "S_X");
_Static_assert(offsetof(LlmState, logits) == 104, "S_LOGITS");
_Static_assert(offsetof(LlmState, kv_bytes) == 112, "S_KV_BYTES");
_Static_assert(offsetof(LlmState, total_bytes) == 120, "S_TOTAL_BYTES");

extern LlmPair llm_ck_mul(uint64_t a, uint64_t b);
extern LlmPair llm_ck_add(uint64_t a, uint64_t b);
extern LlmPair llm_align_up(uint64_t value, uint64_t align);
extern LlmPair llm_parse_u64(const char *s);
extern uint64_t llm_strlen(const char *s);
extern uint64_t llm_streq(const char *a, const char *b);
extern int64_t llm_write_all(int64_t fd, const void *buf, uint64_t len);
extern int64_t llm_puts(int64_t fd, const char *s);
extern int64_t llm_put_u64(int64_t fd, uint64_t value);
extern uint64_t llm_model_parse(const void *base, uint64_t file_size, LlmModel *m);
extern uint64_t llm_model_open(const char *path, LlmModel *m);
extern void llm_model_close(LlmModel *m);
extern uint64_t llm_arena_init(LlmArena *a, uint64_t size);
extern void *llm_arena_alloc(LlmArena *a, uint64_t size, uint64_t align);
extern void llm_arena_free(LlmArena *a);
extern uint64_t llm_state_bytes(const LlmModel *m, uint64_t ctx, uint64_t *out);
extern uint64_t llm_state_alloc(const LlmModel *m, uint64_t ctx, LlmState *s);
extern void llm_state_free(LlmState *s);

/* Milestone 2: math and kernels */
extern double llm_exp(double x);
extern float llm_expf(float x);
extern void llm_sincos(double x, double *s, double *c);
extern void llm_matmul(float *xout, const float *x, const float *w, uint64_t n, uint64_t d);
extern void llm_rmsnorm(float *o, const float *x, const float *weight, uint64_t size);
extern void llm_softmax(float *x, uint64_t size);
extern void llm_swiglu(float *hb, const float *hb2, uint64_t n);
extern void llm_add(float *x, const float *y, uint64_t n);
extern void llm_rope(float *q, float *k, const float *cos_row, const float *sin_row,
                     uint64_t dim, uint64_t kv_dim, uint64_t head_size);
extern void llm_rope_tables(const LlmModel *m, LlmState *s);
extern void llm_attention(const LlmModel *m, LlmState *s, uint64_t layer, uint64_t pos);
extern uint64_t llm_forward(const LlmModel *m, LlmState *s, uint64_t token, uint64_t pos);

/* Milestone 3: tokenizer, sampler, generation */
enum {
    LLM_E_TOK_HEADER = 18, LLM_E_TOK_LEN, LLM_E_TOK_NUL, LLM_E_TOK_DUP, LLM_E_TOK_SPACE,
    LLM_E_PROMPT, LLM_E_WRITE, LLM_E_CLOCK, LLM_E_SIGNAL
};
typedef struct {
    const uint8_t *map_base;
    uint64_t map_size, vocab, max_len;
    LlmArena arena;
    uint64_t *ent;        /* offset | len << 48 */
    float *scores;
    uint32_t *sorted;
    uint8_t *buf;
    int64_t space_id;
    uint8_t *bytes;
} LlmTok;
_Static_assert(sizeof(LlmTok) == 104, "TOK_BYTES");
_Static_assert(offsetof(LlmTok, ent) == 56 && offsetof(LlmTok, space_id) == 88, "TK_*");
typedef struct {
    uint64_t vocab;
    float temperature, topp;
    uint64_t topk, rng;
    void *probindex;
    LlmArena arena;
} LlmSampler;
_Static_assert(sizeof(LlmSampler) == 64 && offsetof(LlmSampler, rng) == 24 &&
               offsetof(LlmSampler, probindex) == 32, "SP_*");

extern uint64_t llm_tok_load(const char *path, uint64_t vocab, LlmTok *t);
extern void llm_tok_free(LlmTok *t);
extern int64_t llm_tok_lookup(const LlmTok *t, const void *bytes, uint64_t len);
extern uint64_t llm_tok_encode(LlmTok *t, const char *text, uint64_t bos, uint64_t eos,
                               uint32_t *tokens, uint64_t *n);
extern void llm_tok_decode(const LlmTok *t, uint64_t prev, uint64_t token, const void *out[2]);
extern uint64_t llm_piece_printable(const void *ptr, uint64_t len);
extern uint64_t llm_parse_f32(const char *s, float *out);
extern uint32_t llm_rng_u32(uint64_t *state);
extern float llm_rng_f32(uint64_t *state);
extern uint64_t llm_argmax(const float *p, uint64_t n);
extern uint64_t llm_sample_mult(const float *p, uint64_t n, float coin);
extern uint64_t llm_sample_topp(const float *p, uint64_t n, float topp, void *probindex, float coin);
extern uint64_t llm_sample_topk(const float *p, uint64_t n, uint64_t k, float topp, void *probindex,
                                float coin);
extern uint64_t llm_sampler_init(LlmSampler *s, uint64_t vocab, float temp, float topp,
                                 uint64_t topk, uint64_t seed);
extern void llm_sampler_free(LlmSampler *s);
extern uint64_t llm_sample(LlmSampler *s, float *logits);
extern uint64_t llm_clock_seed(uint64_t *seed);
extern uint64_t llm_generate(const LlmModel *m, LlmState *s, LlmTok *t, LlmSampler *sp,
                             const char *prompt, uint64_t steps);

/* Milestone 4: signal policy */
extern uint64_t llm_signals_init(void);
extern void llm_sigbus_handler(int sig, void *info, void *ucontext);
extern uint64_t llm_map_file(const char *path, uint64_t min_size, uint64_t out[2]);

extern uint64_t llm_last_errno;
extern const uint64_t llm_model_struct_bytes;
extern const uint64_t llm_state_struct_bytes;

/* tests/harness/abi_probe.s: calls fn(a0, a1, a2) with canaries in every
 * callee-saved register and ORs a bitmask of clobbered ones into abi_violations
 * (bits 0-9: x19-x28, bits 10-17: d8-d15, bit 18: sp/x29). */
extern LlmPair abi_call(const void *fn, uint64_t a0, uint64_t a1, uint64_t a2);
/* x0-x7 from xin, d0-d7 from din; out = {x0, x1, d0 bits, d1 bits} after the call */
extern void abi_call_regs(const void *fn, const uint64_t xin[8], const double din[8],
                          uint64_t out[4]);
extern uint64_t abi_violations;

#endif
