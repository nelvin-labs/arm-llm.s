/* Thin C wrappers over the pinned llama2.c run.c (tests/harness/runc_ref.c), so the
 * kernel tests can be compiled with different FP-contraction flags than the reference
 * itself. Dev-only. */
#ifndef RUNC_REF_H
#define RUNC_REF_H

void *ref_build(const char *checkpoint);          /* Transformer*, via build_transformer */
void ref_free(void *t);
void ref_config(void *t, int cfg[7]);              /* dim hidden layers heads kv vocab seq */
float *ref_forward(void *t, int token, int pos);   /* run.c forward() */
float *ref_key_cache(void *t);                     /* [layer][seq_len][kv_dim] */
float *ref_value_cache(void *t);
float *ref_att(void *t);                           /* [head][seq_len] */

void ref_matmul(float *xout, float *x, float *w, int n, int d);
void ref_rmsnorm(float *o, float *x, float *weight, int size);
void ref_softmax(float *x, int size);
int ref_argmax(float *p, int n);                   /* run.c sample_argmax */

void *ref_tokenizer(const char *path, int vocab_size);
int ref_encode(void *tok, const char *text, int *tokens); /* bos=1, eos=0 as generate() */
const char *ref_decode(void *tok, int prev, int token);
int ref_piece_printable(const char *piece);        /* run.c safe_printf's filter */
void ref_free_tokenizer(void *tok);
int ref_encode_ex(void *tok, const char *text, int bos, int eos, int *tokens);
int ref_str_lookup(void *tok, const char *s);      /* after sorting the vocabulary */
const char *ref_vocab(void *tok, int i);
float ref_score(void *tok, int i);
int ref_max_token_length(void *tok);

unsigned int ref_random_u32(unsigned long long *state);
float ref_random_f32(unsigned long long *state);
int ref_sample_mult(float *p, int n, float coin);
/* probindex: n records of {float prob; int index} (run.c ProbIndex) */
int ref_sample_topp(float *p, int n, float topp, void *probindex, float coin);

#endif
