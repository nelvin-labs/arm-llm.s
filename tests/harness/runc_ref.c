/* Wrappers around the pinned run.c (build/ref/run.c, extracted from the pinned commit's
 * blob). Compiled with the compiler's default FP behaviour, as `make run` would. */
#define main llama2c_main
#include <run.c> /* -isystem build/ref */
#undef main

#include "runc_ref.h"

void *ref_build(const char *checkpoint) {
    Transformer *t = calloc(1, sizeof *t);
    if (!t) return NULL;
    build_transformer(t, (char *)checkpoint);
    return t;
}
void ref_free(void *t) { free_transformer(t); free(t); }
void ref_config(void *vt, int c[7]) {
    const Config *p = &((Transformer *)vt)->config;
    c[0] = p->dim; c[1] = p->hidden_dim; c[2] = p->n_layers; c[3] = p->n_heads;
    c[4] = p->n_kv_heads; c[5] = p->vocab_size; c[6] = p->seq_len;
}
float *ref_forward(void *t, int token, int pos) { return forward(t, token, pos); }
float *ref_key_cache(void *t) { return ((Transformer *)t)->state.key_cache; }
float *ref_value_cache(void *t) { return ((Transformer *)t)->state.value_cache; }
float *ref_att(void *t) { return ((Transformer *)t)->state.att; }

void ref_matmul(float *xout, float *x, float *w, int n, int d) { matmul(xout, x, w, n, d); }
void ref_rmsnorm(float *o, float *x, float *weight, int size) { rmsnorm(o, x, weight, size); }
void ref_softmax(float *x, int size) { softmax(x, size); }
int ref_argmax(float *p, int n) { return sample_argmax(p, n); }

void *ref_tokenizer(const char *path, int vocab_size) {
    Tokenizer *t = calloc(1, sizeof *t);
    if (!t) return NULL;
    build_tokenizer(t, (char *)path, vocab_size);
    return t;
}
int ref_encode(void *tok, const char *text, int *tokens) {
    int n = 0;
    encode(tok, (char *)text, 1, 0, tokens, &n);
    return n;
}
const char *ref_decode(void *tok, int prev, int token) { return decode(tok, prev, token); }
void ref_free_tokenizer(void *tok) { free_tokenizer(tok); free(tok); }
int ref_encode_ex(void *tok, const char *text, int bos, int eos, int *tokens) {
    int n = 0;
    encode(tok, (char *)text, (int8_t)bos, (int8_t)eos, tokens, &n);
    return n;
}
int ref_str_lookup(void *tok, const char *s) {
    Tokenizer *t = tok;
    if (t->sorted_vocab == NULL) { /* encode() sorts lazily; trigger it */
        int dummy[4], n;
        encode(t, "", 0, 0, dummy, &n);
    }
    return str_lookup((char *)s, t->sorted_vocab, t->vocab_size);
}
const char *ref_vocab(void *tok, int i) { return ((Tokenizer *)tok)->vocab[i]; }
float ref_score(void *tok, int i) { return ((Tokenizer *)tok)->vocab_scores[i]; }
int ref_max_token_length(void *tok) { return (int)((Tokenizer *)tok)->max_token_length; }

unsigned int ref_random_u32(unsigned long long *state) { return random_u32(state); }
float ref_random_f32(unsigned long long *state) { return random_f32(state); }
int ref_sample_mult(float *p, int n, float coin) { return sample_mult(p, n, coin); }
int ref_sample_topp(float *p, int n, float topp, void *probindex, float coin) {
    return sample_topp(p, n, topp, probindex, coin);
}

int ref_piece_printable(const char *piece) {
    /* run.c safe_printf: skip NULL/empty pieces and lone unprintable bytes */
    if (piece == NULL || piece[0] == '\0') return 0;
    if (piece[1] == '\0') {
        unsigned char b = (unsigned char)piece[0];
        if (!(isprint(b) || isspace(b))) return 0;
    }
    return 1;
}
