/* Milestone 2 tests: math functions, scalar kernels, attention, forward pass, greedy
 * decoding (dev-only; never linked into production).
 *
 *   kernel_test <stories15M.bin> <generated-models-dir> <tokenizer.bin> <fixture-stdout>
 *
 * Compiled with -ffp-contract=off, so the operation-identical references (op_*) do
 * exactly the IEEE operations written. fmaf marks the places the assembly fuses. The
 * pinned run.c is compiled separately with default flags (runc_ref.c). The double
 * oracle (d_*) is the model in double precision, the arbiter for tolerance checks. */
#define _GNU_SOURCE
#include <float.h>
#include <math.h>
#include <setjmp.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

#include "llm_api.h"
#include "runc_ref.h"

static int g_pass, g_fail;
static unsigned long g_abi;
/* KTEST_QUICK=1 (mutation testing): coarser sweeps, 16 forward steps, no fixture
 * comparison. Every bit-exact and tolerance check still runs. */
static int g_quick;

#define CHECK(cond, ...)                                                          \
    do {                                                                          \
        if (cond) g_pass++;                                                       \
        else { g_fail++; fprintf(stderr, "FAIL %s:%d: ", __FILE__, __LINE__);      \
               fprintf(stderr, __VA_ARGS__); fputc('\n', stderr); }               \
    } while (0)

/* ------------------------------------------------------------ ABI-checked calls */

static uint64_t g_out[4];
static const double NOD[8];
#define P(x) ((uint64_t)(uintptr_t)(x))
#define XA(...) ((const uint64_t[8]){__VA_ARGS__})

static void acall(const char *name, const void *fn, const uint64_t x[8], const double d[8]) {
    abi_violations = 0;
    abi_call_regs(fn, x, d, g_out);
    g_abi++;
    if (abi_violations) {
        g_fail++;
        fprintf(stderr, "FAIL: %s violated AAPCS64 (clobber mask 0x%llx)\n", name,
                (unsigned long long)abi_violations);
    }
}
static double dbits(uint64_t b) { double d; memcpy(&d, &b, 8); return d; }
static double float_in_d(float f) { uint32_t u; memcpy(&u, &f, 4); return dbits(u); }
static float out_f(void) { uint32_t u = (uint32_t)g_out[2]; float f; memcpy(&f, &u, 4); return f; }

static void K_matmul(float *xo, const float *x, const float *w, uint64_t n, uint64_t d) {
    acall("llm_matmul", (const void *)llm_matmul, XA(P(xo), P(x), P(w), n, d), NOD);
}
static void K_rmsnorm(float *o, const float *x, const float *w, uint64_t n) {
    acall("llm_rmsnorm", (const void *)llm_rmsnorm, XA(P(o), P(x), P(w), n), NOD);
}
static void K_softmax(float *x, uint64_t n) {
    acall("llm_softmax", (const void *)llm_softmax, XA(P(x), n), NOD);
}
static void K_swiglu(float *hb, const float *hb2, uint64_t n) {
    acall("llm_swiglu", (const void *)llm_swiglu, XA(P(hb), P(hb2), n), NOD);
}
static void K_add(float *x, const float *y, uint64_t n) {
    acall("llm_add", (const void *)llm_add, XA(P(x), P(y), n), NOD);
}
static void K_rope(float *q, float *k, const float *c, const float *s, uint64_t dim,
                   uint64_t kvd, uint64_t hs) {
    acall("llm_rope", (const void *)llm_rope, XA(P(q), P(k), P(c), P(s), dim, kvd, hs), NOD);
}
static void K_attention(const LlmModel *m, LlmState *s, uint64_t l, uint64_t pos) {
    acall("llm_attention", (const void *)llm_attention, XA(P(m), P(s), l, pos), NOD);
}
static uint64_t K_forward(const LlmModel *m, LlmState *s, uint64_t tok, uint64_t pos) {
    acall("llm_forward", (const void *)llm_forward, XA(P(m), P(s), tok, pos), NOD);
    return g_out[0];
}
static float K_expf(float x) {
    double d[8] = {float_in_d(x)};
    acall("llm_expf", (const void *)llm_expf, XA(0), d);
    return out_f();
}
static double K_exp(double x) {
    double d[8] = {x};
    acall("llm_exp", (const void *)llm_exp, XA(0), d);
    return dbits(g_out[2]);
}
static void K_sincos(double x, double *s, double *c) {
    double d[8] = {x};
    acall("llm_sincos", (const void *)llm_sincos, XA(P(s), P(c)), d);
}

/* ------------------------------------------------------------ helpers */

static uint64_t rs = 0x243F6A8885A308D3ull;
static uint64_t rnd(void) { rs ^= rs << 13; rs ^= rs >> 7; rs ^= rs << 17; return rs; }
static double urand(void) { return (double)(rnd() >> 11) * 0x1.0p-53; }
static void fill(float *a, size_t n, float lo, float hi) {
    for (size_t i = 0; i < n; i++) a[i] = lo + (hi - lo) * (float)urand();
}
static int64_t ordf(float f) { int32_t i; memcpy(&i, &f, 4); return i < 0 ? (int64_t)INT32_MIN - i : i; }
static uint64_t ulpf(float a, float b) {
    if (isnan(a) || isnan(b)) return (isnan(a) && isnan(b)) ? 0 : UINT64_MAX;
    int64_t d = ordf(a) - ordf(b);
    return (uint64_t)(d < 0 ? -d : d);
}
static __int128 ordd(double f) { int64_t i; memcpy(&i, &f, 8); return i < 0 ? (__int128)INT64_MIN - i : i; }
static uint64_t ulpd(double a, double b) {
    if (isnan(a) || isnan(b)) return (isnan(a) && isnan(b)) ? 0 : UINT64_MAX;
    __int128 d = ordd(a) - ordd(b);
    if (d < 0) d = -d;
    return d > (__int128)UINT64_MAX ? UINT64_MAX : (uint64_t)d;
}
static const double U = 0x1.0p-24; /* float unit roundoff */

/* ------------------------------------------------------------ op-identical references */

static void op_matmul(float *xo, const float *x, const float *w, uint64_t n, uint64_t d) {
    for (uint64_t i = 0; i < d; i++) {
        float acc = 0.0f;
        for (uint64_t j = 0; j < n; j++) acc = fmaf(w[i * n + j], x[j], acc);
        xo[i] = acc;
    }
}
/* Milestone 5: the operation order of the AdvSIMD llm_matmul with A accumulators
 * (src/asm/kernels.s). Vector k (floats 4k..4k+3) of a row goes into accumulator k mod
 * A, lane by lane, with a fused multiply-add; the accumulators combine as a0, a0+a1 or
 * (a0+a1)+(a2+a3); the lanes as (l0+l1)+(l2+l3); then the n mod 4 leftover floats are
 * added in order with fmaf. Unrolling, row blocking and prefetch leave this unchanged. */
__attribute__((unused)) /* the scalar build does not call it */
static void neon_matmul(float *xo, const float *x, const float *w, uint64_t n, uint64_t d, int A) {
    for (uint64_t i = 0; i < d; i++) {
        const float *wr = w + i * n;
        float acc[4][4] = {{0}}, s[4];
        uint64_t nv = n / 4;
        for (uint64_t k = 0; k < nv; k++)
            for (int l = 0; l < 4; l++)
                acc[k % (uint64_t)A][l] = fmaf(wr[4 * k + l], x[4 * k + l], acc[k % (uint64_t)A][l]);
        for (int l = 0; l < 4; l++)
            s[l] = A == 1 ? acc[0][l] : A == 2 ? acc[0][l] + acc[1][l]
                                               : (acc[0][l] + acc[1][l]) + (acc[2][l] + acc[3][l]);
        float h = (s[0] + s[1]) + (s[2] + s[3]);
        for (uint64_t j = 4 * nv; j < n; j++) h = fmaf(wr[j], x[j], h);
        xo[i] = h;
    }
}
/* The exact model of the matmul in the build under test: the NEON order in the
 * production build (the Makefile passes MM_ACC), the scalar order in the scalar build. */
#ifdef MM_ACC
static void mm_exact(float *xo, const float *x, const float *w, uint64_t n, uint64_t d) {
    neon_matmul(xo, x, w, n, d, MM_ACC);
}
#define STR_(v) #v
#define STR(v) STR_(v)
#define BUILD_KIND "production (AdvSIMD matmul, A=" STR(MM_ACC) ")"
#else
#define mm_exact op_matmul
#define BUILD_KIND "scalar reference"
#endif
typedef void (*MatmulFn)(float *, const float *, const float *, uint64_t, uint64_t);

static void op_rmsnorm(float *o, const float *x, const float *w, uint64_t n) {
    float ss = 0.0f;
    for (uint64_t j = 0; j < n; j++) ss = fmaf(x[j], x[j], ss);
    ss = ss / (float)n;
    ss = ss + 1e-5f;
    ss = 1.0f / sqrtf(ss);
    for (uint64_t j = 0; j < n; j++) o[j] = w[j] * (ss * x[j]);
}
static void op_softmax(float *x, uint64_t n) {
    if (!n) return;
    float mx = x[0];
    for (uint64_t i = 1; i < n; i++) if (x[i] > mx) mx = x[i];
    float sum = 0.0f;
    for (uint64_t i = 0; i < n; i++) { x[i] = llm_expf(x[i] - mx); sum = sum + x[i]; }
    for (uint64_t i = 0; i < n; i++) x[i] = x[i] / sum;
}
static void op_swiglu(float *hb, const float *hb2, uint64_t n) {
    for (uint64_t i = 0; i < n; i++) {
        float v = hb[i];
        float r = 1.0f / (1.0f + llm_expf(-v));
        v = v * r;
        v = v * hb2[i];
        hb[i] = v;
    }
}
static void op_add(float *x, const float *y, uint64_t n) { for (uint64_t i = 0; i < n; i++) x[i] = x[i] + y[i]; }
static void op_rot(float *vec, uint64_t i, float fcr, float fci) {
    float v0 = vec[i], v1 = vec[i + 1];
    vec[i] = fmaf(v0, fcr, -(v1 * fci));
    vec[i + 1] = fmaf(v1, fcr, v0 * fci);
}
static void op_rope(float *q, float *k, const float *c, const float *s, uint64_t dim,
                    uint64_t kvd, uint64_t hs) {
    for (uint64_t i = 0; i < dim; i += 2) {
        uint64_t j = (i % hs) / 2;
        op_rot(q, i, c[j], s[j]);
        if (i < kvd) op_rot(k, i, c[j], s[j]);
    }
}
/* Attention in run.c's order. (Milestone 5 step 3 measured an AdvSIMD attention, +1.89 %
 * on the Pi, below the keep threshold; it was dropped, so production stays scalar here.) */
static void op_attention(const LlmModel *m, LlmState *s, uint64_t l, uint64_t pos) {
    uint64_t H = m->n_heads, hs = m->head_size, kvd = m->kv_dim, ctx = s->ctx;
    uint64_t kv_mul = H / m->n_kv_heads;
    float *kc = s->key_cache + l * ctx * kvd, *vc = s->value_cache + l * ctx * kvd;
    float sq = sqrtf((float)hs);
    for (uint64_t h = 0; h < H; h++) {
        float *qh = s->q + h * hs, *att = s->att + h * ctx, *xb = s->xb + h * hs;
        uint64_t kvo = (h / kv_mul) * hs;
        for (uint64_t t = 0; t <= pos; t++) {
            const float *k = kc + t * kvd + kvo;
            float sc = 0.0f;
            for (uint64_t i = 0; i < hs; i++) sc = fmaf(qh[i], k[i], sc);
            att[t] = sc / sq;
        }
        op_softmax(att, pos + 1);
        for (uint64_t i = 0; i < hs; i++) xb[i] = 0.0f;
        for (uint64_t t = 0; t <= pos; t++) {
            const float *v = vc + t * kvd + kvo;
            float a = att[t];
            for (uint64_t i = 0; i < hs; i++) xb[i] = fmaf(a, v[i], xb[i]);
        }
    }
}
/* The forward pass with a given matmul: op_matmul gives the scalar engine (run.c's
 * order, bit-identical to the approved scalar assembly), mm_exact the build under test. */
static void op_forward_mm(const LlmModel *m, LlmState *s, uint64_t token, uint64_t pos, MatmulFn mm) {
    uint64_t dim = m->dim, hid = m->hidden_dim, kvd = m->kv_dim, hs = m->head_size, ctx = s->ctx;
    float *x = s->x;
    memcpy(x, m->tok_emb + token * dim, dim * sizeof(float));
    for (uint64_t l = 0; l < m->n_layers; l++) {
        op_rmsnorm(s->xb, x, m->rms_att + l * dim, dim);
        float *k = s->key_cache + l * ctx * kvd + pos * kvd;
        float *v = s->value_cache + l * ctx * kvd + pos * kvd;
        mm(s->q, s->xb, m->wq + l * dim * dim, dim, dim);
        mm(k, s->xb, m->wk + l * dim * kvd, dim, kvd);
        mm(v, s->xb, m->wv + l * dim * kvd, dim, kvd);
        op_rope(s->q, k, s->rope_cos + pos * (hs / 2), s->rope_sin + pos * (hs / 2), dim, kvd, hs);
        op_attention(m, s, l, pos);
        mm(s->xb2, s->xb, m->wo + l * dim * dim, dim, dim);
        op_add(x, s->xb2, dim);
        op_rmsnorm(s->xb, x, m->rms_ffn + l * dim, dim);
        mm(s->hb, s->xb, m->w1 + l * dim * hid, dim, hid);
        mm(s->hb2, s->xb, m->w3 + l * dim * hid, dim, hid);
        op_swiglu(s->hb, s->hb2, hid);
        mm(s->xb, s->hb, m->w2 + l * dim * hid, hid, dim);
        op_add(x, s->xb, dim);
    }
    op_rmsnorm(x, x, m->rms_final, dim);
    mm(s->logits, x, m->wcls, dim, m->vocab_size);
}
static void op_forward(const LlmModel *m, LlmState *s, uint64_t token, uint64_t pos) {
    op_forward_mm(m, s, token, pos, op_matmul);
}

/* ------------------------------------------------------------ double-precision oracle */

typedef struct {
    uint64_t ctx;
    double *x, *xb, *xb2, *hb, *hb2, *q, *kc, *vc, *att, *logits;
} DState;

static void d_init(DState *d, const LlmModel *m, uint64_t ctx) {
    d->ctx = ctx;
    d->x = calloc(m->dim, 8); d->xb = calloc(m->dim, 8); d->xb2 = calloc(m->dim, 8);
    d->hb = calloc(m->hidden_dim, 8); d->hb2 = calloc(m->hidden_dim, 8); d->q = calloc(m->dim, 8);
    d->kc = calloc(m->n_layers * ctx * m->kv_dim, 8); d->vc = calloc(m->n_layers * ctx * m->kv_dim, 8);
    d->att = calloc(m->n_heads * ctx, 8); d->logits = calloc(m->vocab_size, 8);
}
static void d_free(DState *d) {
    free(d->x); free(d->xb); free(d->xb2); free(d->hb); free(d->hb2); free(d->q);
    free(d->kc); free(d->vc); free(d->att); free(d->logits);
}
static void d_matmul(double *xo, const double *x, const float *w, uint64_t n, uint64_t dd) {
    for (uint64_t i = 0; i < dd; i++) {
        double a = 0;
        for (uint64_t j = 0; j < n; j++) a += (double)w[i * n + j] * x[j];
        xo[i] = a;
    }
}
static void d_rmsnorm(double *o, const double *x, const float *w, uint64_t n) {
    double ss = 0;
    for (uint64_t j = 0; j < n; j++) ss += x[j] * x[j];
    ss = 1.0 / sqrt(ss / (double)n + 1e-5);
    for (uint64_t j = 0; j < n; j++) o[j] = (double)w[j] * (ss * x[j]);
}
static void d_softmax(double *x, uint64_t n) {
    double mx = x[0], sum = 0;
    for (uint64_t i = 1; i < n; i++) if (x[i] > mx) mx = x[i];
    for (uint64_t i = 0; i < n; i++) { x[i] = exp(x[i] - mx); sum += x[i]; }
    for (uint64_t i = 0; i < n; i++) x[i] /= sum;
}
static void d_forward(DState *d, const LlmModel *m, uint64_t token, uint64_t pos) {
    uint64_t dim = m->dim, hid = m->hidden_dim, kvd = m->kv_dim, hs = m->head_size, ctx = d->ctx;
    uint64_t H = m->n_heads, kv_mul = H / m->n_kv_heads;
    for (uint64_t i = 0; i < dim; i++) d->x[i] = m->tok_emb[token * dim + i];
    for (uint64_t l = 0; l < m->n_layers; l++) {
        d_rmsnorm(d->xb, d->x, m->rms_att + l * dim, dim);
        double *kc = d->kc + l * ctx * kvd, *vc = d->vc + l * ctx * kvd;
        double *k = kc + pos * kvd, *v = vc + pos * kvd;
        d_matmul(d->q, d->xb, m->wq + l * dim * dim, dim, dim);
        d_matmul(k, d->xb, m->wk + l * dim * kvd, dim, kvd);
        d_matmul(v, d->xb, m->wv + l * dim * kvd, dim, kvd);
        for (uint64_t i = 0; i < dim; i += 2) {
            double freq = 1.0 / pow(10000.0, (double)(i % hs) / (double)hs);
            double val = (double)pos * freq, fcr = cos(val), fci = sin(val);
            for (int r = 0; r < (i < kvd ? 2 : 1); r++) {
                double *vec = r == 0 ? d->q : k, v0 = vec[i], v1 = vec[i + 1];
                vec[i] = v0 * fcr - v1 * fci;
                vec[i + 1] = v0 * fci + v1 * fcr;
            }
        }
        for (uint64_t h = 0; h < H; h++) {
            double *qh = d->q + h * hs, *att = d->att + h * ctx, *xb = d->xb + h * hs;
            uint64_t kvo = (h / kv_mul) * hs;
            for (uint64_t t = 0; t <= pos; t++) {
                double sc = 0;
                for (uint64_t i = 0; i < hs; i++) sc += qh[i] * kc[t * kvd + kvo + i];
                att[t] = sc / sqrt((double)hs);
            }
            d_softmax(att, pos + 1);
            for (uint64_t i = 0; i < hs; i++) xb[i] = 0;
            for (uint64_t t = 0; t <= pos; t++)
                for (uint64_t i = 0; i < hs; i++) xb[i] += att[t] * vc[t * kvd + kvo + i];
        }
        d_matmul(d->xb2, d->xb, m->wo + l * dim * dim, dim, dim);
        for (uint64_t i = 0; i < dim; i++) d->x[i] += d->xb2[i];
        d_rmsnorm(d->xb, d->x, m->rms_ffn + l * dim, dim);
        d_matmul(d->hb, d->xb, m->w1 + l * dim * hid, dim, hid);
        d_matmul(d->hb2, d->xb, m->w3 + l * dim * hid, dim, hid);
        for (uint64_t i = 0; i < hid; i++) d->hb[i] = d->hb[i] / (1.0 + exp(-d->hb[i])) * d->hb2[i];
        d_matmul(d->xb, d->hb, m->w2 + l * dim * hid, hid, dim);
        for (uint64_t i = 0; i < dim; i++) d->x[i] += d->xb[i];
    }
    d_rmsnorm(d->x, d->x, m->rms_final, dim);
    d_matmul(d->logits, d->x, m->wcls, dim, m->vocab_size);
}

/* Errors of the asm and run.c float results against the double oracle, max over n.
 * The workloads are finite, so any NaN/Inf on any side is counted and fails the check:
 * ordered comparisons alone would silently skip it (reviews/milestone-02.md M02-02). */
typedef struct { double e_asm, e_ref, mx; long nonfinite; } Err;
static void err_acc(Err *e, const float *a, const float *r, const double *d, size_t n) {
    for (size_t i = 0; i < n; i++) {
        if (!isfinite(a[i]) || !isfinite(r[i]) || !isfinite(d[i])) { e->nonfinite++; continue; }
        double ea = fabs((double)a[i] - d[i]), er = fabs((double)r[i] - d[i]);
        if (ea > e->e_asm) e->e_asm = ea;
        if (er > e->e_ref) e->e_ref = er;
        if (fabs(d[i]) > e->mx) e->mx = fabs(d[i]);
    }
}
/* Acceptance, applied to ONE tensor at ONE position (one logit vector, one layer's K or
 * V row, one head's attention row). Pooling across positions or layers would let one
 * place's large reference error hide another's failure (M02-02).
 *   - every value finite on all three sides;
 *   - e_asm <= 2*e_ref + F*max|double|, with F = 2^-16 (256u).
 * The floor F is fixed, not taken from the data. On a single row, run.c's error is one
 * draw of rounding noise: on 4 of 512 rows it was ~10x below its usual level, so a
 * pure "2x run.c" rule fails by chance. The floor is a deliberate engineering budget
 * (about 15.26 ppm of the row's max), sized heuristically above the typical float32
 * error of one length-n dot product (sqrt(n)*u, 17-28u for n = 288..768). It is not
 * a rigorous bound; reassess it if precision or reduction order changes. A true value
 * of 0 gives a floor of 0, so the masking control still fails. */
#define LOCAL_FLOOR 0x1.0p-16
static int err_ok(Err e) {
    return e.nonfinite == 0 && e.e_asm <= 2.0 * e.e_ref + LOCAL_FLOOR * e.mx;
}
/* Largest local relative error (err / max|value|) per implementation, for reporting. */
typedef struct { double asm_rel, ref_rel; } RelMax;
static int local_ok(const float *a, const float *r, const double *d, size_t n, Err *agg, RelMax *rel) {
    Err e = {0, 0, 0, 0};
    err_acc(&e, a, r, d, n);
    if (agg) { /* reporting only */
        if (e.e_asm > agg->e_asm) agg->e_asm = e.e_asm;
        if (e.e_ref > agg->e_ref) agg->e_ref = e.e_ref;
        if (e.mx > agg->mx) agg->mx = e.mx;
        agg->nonfinite += e.nonfinite;
    }
    if (rel && e.mx > 0) {
        if (e.e_asm / e.mx > rel->asm_rel) rel->asm_rel = e.e_asm / e.mx;
        if (e.e_ref / e.mx > rel->ref_rel) rel->ref_rel = e.e_ref / e.mx;
    }
    return err_ok(e);
}

/* Negative controls: the comparator must reject the cases from reviews/milestone-02.md. */
static void test_comparators(void) {
    float one = 1.0f, nan = NAN, inf = INFINITY, hundred = 100.0f, ten = 10.0f, zero = 0.0f;
    double d1 = 1.0, dn = NAN, d0 = 0.0;
    CHECK(!local_ok(&nan, &one, &d1, 1, NULL, NULL), "comparator accepts NaN from asm");
    CHECK(!local_ok(&one, &nan, &d1, 1, NULL, NULL), "comparator accepts NaN from run.c");
    CHECK(!local_ok(&one, &one, &dn, 1, NULL, NULL), "comparator accepts NaN from the double oracle");
    CHECK(!local_ok(&inf, &one, &d1, 1, NULL, NULL), "comparator accepts Inf from asm");
    CHECK(local_ok(&one, &one, &d1, 1, NULL, NULL), "comparator rejects an exact match");
    /* Position 1: asm and run.c both 100 against 0 (fine relative to run.c). Position
     * 2: asm 10, run.c and double 0 (a local failure). Pooled maxima would accept it. */
    Err pooled = {0, 0, 0, 0};
    int p1 = local_ok(&hundred, &hundred, &d0, 1, &pooled, NULL);
    int p2 = local_ok(&ten, &zero, &d0, 1, &pooled, NULL);
    CHECK(p1 && !p2, "per-position check must flag the second position (p1 %d p2 %d)", p1, p2);
    CHECK(err_ok(pooled), "control: the pooled aggregate would have hidden it");
    /* The floor does not hide real errors: 1e-3 relative where run.c is exact fails. */
    float off = 1.001f;
    CHECK(!local_ok(&off, &one, &d1, 1, NULL, NULL), "a 1e-3 relative error must fail the local check");
}

/* Milestone 5 greedy rule (PLAN.md, Milestone 5, decision 2). On an identical token
 * history the engine under test chose token c where the scalar engine chose a. That is
 * acceptable only when a and c are indistinguishable against the double reference: their
 * true logits differ by no more than the two engines' measured errors at that position.
 * A near-tie between a and some third token does not excuse choosing c. */
static int argmax_equiv(int a, int c, const double *dlogits, double e_scalar, double e_test) {
    return a == c || fabs(dlogits[a] - dlogits[c]) <= e_scalar + e_test;
}

static void test_argmax_rule(void) {
    /* true logits: A = 1.0, B = 0.99999 (a near-tie with A), C = 0.5 */
    const double dl[3] = {1.0, 0.99999, 0.5};
    CHECK(argmax_equiv(0, 0, dl, 1e-4, 1e-4), "argmax rule: the same choice is accepted");
    CHECK(argmax_equiv(0, 1, dl, 1e-4, 1e-4), "argmax rule: a true near-tie (A vs B) is accepted");
    CHECK(!argmax_equiv(0, 2, dl, 1e-4, 1e-4),
          "argmax rule: choosing C must fail although A and B are a near-tie (review finding)");
    CHECK(!argmax_equiv(0, 1, dl, 1e-6, 1e-6), "argmax rule: a gap above both errors must fail");
}

/* ------------------------------------------------------------ math functions */

static void test_expf(void) {
    uint64_t max_ulp = 0, inexact = 0, n = 0, nan_bad = 0, step = g_quick ? 65537 : 257;
    for (uint64_t b = 0; b < (1ull << 32); b += step) {
        uint32_t u = (uint32_t)b;
        float x;
        memcpy(&x, &u, 4);
        float got = llm_expf(x);
        n++;
        if (isnan(x)) { nan_bad += !isnan(got); continue; }
        uint64_t e = ulpf(got, (float)exp((double)x));
        if (e > max_ulp) max_ulp = e;
        inexact += e != 0;
    }
    CHECK(max_ulp <= 1, "llm_expf max error %llu ulp over %llu inputs", (unsigned long long)max_ulp,
          (unsigned long long)n);
    CHECK(nan_bad == 0, "llm_expf NaN inputs not propagated: %llu", (unsigned long long)nan_bad);
    /* The oracle is (float)glibc exp((double)x). Agreement is not a proof of correct
     * rounding: glibc's own error and double rounding are not excluded. */
    printf("  expf: %llu inputs (every %lluth float bit pattern), max %llu ulp vs (float)glibc exp((double)x),"
           " %llu disagreements\n", (unsigned long long)n, (unsigned long long)step,
           (unsigned long long)max_ulp, (unsigned long long)inexact);

    /* Exact special results. */
    static const struct { float x, want; } sp[] = {
        {0.0f, 1.0f}, {-0.0f, 1.0f}, {INFINITY, INFINITY}, {-INFINITY, 0.0f},
        {88.7229f, INFINITY}, {1000.0f, INFINITY}, {-104.0f, 0.0f}, {-1000.0f, 0.0f},
    };
    for (size_t i = 0; i < sizeof sp / sizeof sp[0]; i++) {
        float got = K_expf(sp[i].x);
        CHECK(got == sp[i].want, "expf(%a) = %a, want %a", sp[i].x, got, sp[i].want);
    }
    /* Edges of the finite and normal ranges: largest input with a finite result
     * (exp just below FLT_MAX) and the input nearest ln(FLT_MIN), against glibc. */
    static const float edge[] = {88.72283f, -87.33654f, -87.33655f, 1.0f, -1.0f};
    for (size_t i = 0; i < sizeof edge / sizeof edge[0]; i++) {
        float got = K_expf(edge[i]), want = (float)exp((double)edge[i]);
        CHECK(isfinite(got) && ulpf(got, want) <= 1, "expf(%a) = %a, glibc %a", edge[i], got, want);
    }
    float sub = K_expf(-100.0f);
    CHECK(sub > 0.0f && sub < FLT_MIN && ulpf(sub, (float)exp(-100.0)) <= 1, "expf subnormal result %a", sub);
    CHECK(isnan(K_expf(NAN)), "expf(NaN) is NaN");
}

static void test_exp_double(void) {
    uint64_t max_ulp = 0;
    long done = 0;
    for (int i = 0; i < (g_quick ? 50000 : 1000000); i++, done++) {
        double x = -745.2 + urand() * (709.79 + 745.2);
        uint64_t e = ulpd(llm_exp(x), exp(x)); /* NaN on either side counts as UINT64_MAX */
        if (e > max_ulp) max_ulp = e;
    }
    for (int i = 0; i < 200000; i++, done++) { /* dense near 0, where softmax/SiLU spend their time */
        double x = (urand() - 0.5) * 40.0;
        uint64_t e = ulpd(llm_exp(x), exp(x));
        if (e > max_ulp) max_ulp = e;
    }
    CHECK(max_ulp <= 2, "llm_exp max error %llu ulp", (unsigned long long)max_ulp);
    printf("  exp (double): %ld inputs on [-745.2, 709.79], max %llu ulp vs glibc exp\n", done,
           (unsigned long long)max_ulp);
    CHECK(K_exp(0.0) == 1.0 && K_exp(-INFINITY) == 0.0 && isinf(K_exp(INFINITY)) &&
          isinf(K_exp(710.0)) && K_exp(-746.0) == 0.0 && isnan(K_exp(NAN)), "llm_exp specials");
    double t = K_exp(-740.0);
    CHECK(t > 0.0 && t < DBL_MIN && ulpd(t, exp(-740.0)) <= 1, "llm_exp subnormal %a vs %a", t, exp(-740.0));
}

static void test_sincos(void) {
    double max_err = 0, s, c;
    long done = 0, nonfinite = 0;
    for (int i = 0; i < (g_quick ? 60000 : 1500000); i++) {
        double x;
        switch (i % 3) {
        case 0: x = urand() * 0x1.0p20; break;                       /* RoPE range */
        case 1: x = (urand() - 0.5) * 16.0; break;                   /* small, both signs */
        default: x = (double)(rnd() % 600000) * M_PI_2 + (urand() - 0.5) * 1e-6; /* near k*pi/2 */
        }
        if (fabs(x) >= 0x1.0p20) continue;
        llm_sincos(x, &s, &c);
        done++;
        if (!isfinite(s) || !isfinite(c)) { nonfinite++; continue; } /* fmax would hide NaN */
        double e = fmax(fabs(s - sin(x)), fabs(c - cos(x)));
        if (e > max_err) max_err = e;
    }
    CHECK(nonfinite == 0, "llm_sincos produced %ld non-finite results for finite inputs", nonfinite);
    CHECK(max_err <= 0x1.0p-50, "llm_sincos max abs error %a (limit 2^-50)", max_err);
    printf("  sincos: %ld inputs on |x| < 2^20 (incl. near k*pi/2), max abs error %.3g vs glibc sin/cos\n",
           done, max_err);
    K_sincos(0.0, &s, &c);
    CHECK(s == 0.0 && c == 1.0, "sincos(0)");
    K_sincos(NAN, &s, &c);
    CHECK(isnan(s) && isnan(c), "sincos(NaN)");
    K_sincos(INFINITY, &s, &c);
    CHECK(isnan(s) && isnan(c), "sincos(inf)");
    K_sincos(0x1.0p20, &s, &c);
    CHECK(isnan(s) && isnan(c), "sincos outside |x| < 2^20 is NaN (documented domain)");
}

/* RoPE tables (reviews/milestone-02.md M02-01). Two phase-aware absolute criteria:
 *
 * Accuracy, against a binary128 oracle (aarch64 long double: powl/sinl/cosl):
 *   |table - oracle| <= 2^-25 + |angle|*2^-45
 *   2^-25 is the float rounding of a value in [-1,1]. |angle|*2^-45 bounds the double
 *   angle error: theta = exp(-(2j/hs) ln 1e4) is good to ~1e-15 relative, so the angle
 *   is good to ~|angle|*2^-49.7. 2^-45 leaves margin.
 *
 * Compatibility, against run.c's single-precision formula (glibc powf/cosf/sinf):
 *   |table - runc| <= 12*2^-24*|angle| + 2^-22
 *   run.c's angle error: exponent rounding (≤ ln(1e4)*e*2^-24 ≤ 9.21*2^-24 relative
 *   through the power), powf ≤ 1 ulp, the reciprocal and the pos*freq product 0.5 ulp
 *   each. Total < 12*2^-24*|angle|. 2^-22 covers cosf/sinf and our own rounding.
 * ULPs near zero are deliberately not the metric: they say nothing about phase error. */
typedef struct { double acc_max, acc_ratio, compat_max, compat_ratio; uint64_t entries, bad_acc, bad_compat, nonfinite; } RopeStats;

static void rope_check(const LlmState *s, uint64_t hs, RopeStats *rs_) {
    uint64_t half = hs / 2;
    for (uint64_t j = 0; j < half; j++) {
        long double theta = powl(10000.0L, -(long double)(2 * j) / (long double)hs);
        float freq = 1.0f / powf(10000.0f, (float)(2 * j) / (float)hs);
        for (uint64_t pos = 0; pos < s->ctx; pos++) {
            long double ang = (long double)pos * theta;
            float val = (float)pos * freq;
            float tc = s->rope_cos[pos * half + j], ts = s->rope_sin[pos * half + j];
            rs_->entries += 2;
            if (!isfinite(tc) || !isfinite(ts)) { rs_->nonfinite++; continue; }
            double a = (double)ang;
            double acc_b = 0x1.0p-25 + a * 0x1.0p-45;
            double ec = fabs((double)((long double)tc - cosl(ang)));
            double es = fabs((double)((long double)ts - sinl(ang)));
            double ea = fmax(ec, es);
            rs_->bad_acc += ea > acc_b;
            if (ea > rs_->acc_max) rs_->acc_max = ea;
            if (ea / acc_b > rs_->acc_ratio) rs_->acc_ratio = ea / acc_b;
            double comp_b = 12.0 * 0x1.0p-24 * a + 0x1.0p-22;
            double dc = fmax(fabs((double)tc - cosf(val)), fabs((double)ts - sinf(val)));
            rs_->bad_compat += dc > comp_b;
            if (dc > rs_->compat_max) rs_->compat_max = dc;
            if (dc / comp_b > rs_->compat_ratio) rs_->compat_ratio = dc / comp_b;
        }
    }
}

static void rope_report(const char *label, const RopeStats *r) {
    CHECK(r->nonfinite == 0, "%s: %llu non-finite RoPE entries", label, (unsigned long long)r->nonfinite);
    CHECK(r->bad_acc == 0, "%s: %llu RoPE entries outside the accuracy bound (max err %.3g)", label,
          (unsigned long long)r->bad_acc, r->acc_max);
    CHECK(r->bad_compat == 0, "%s: %llu RoPE entries outside the run.c compatibility bound (max %.3g)", label,
          (unsigned long long)r->bad_compat, r->compat_max);
    printf("  rope %-28s %9llu entries: max |err| vs binary128 %.3g (%.2f of bound); vs run.c %.3g (%.2f of bound)\n",
           label, (unsigned long long)r->entries, r->acc_max, r->acc_ratio, r->compat_max, r->compat_ratio);
}

/* A state whose RoPE tables have head_size hs and context ctx; other dims minimal. */
static int rope_state(uint64_t hs, uint64_t ctx, LlmModel *m, LlmState *s) {
    memset(m, 0, sizeof *m);
    m->dim = m->kv_dim = m->head_size = hs;
    m->n_heads = m->n_kv_heads = m->n_layers = m->hidden_dim = m->vocab_size = 1;
    m->seq_len = ctx;
    return llm_state_alloc(m, ctx, s) == LLM_OK;
}

static void test_rope_tables(const LlmModel *stories, const LlmState *s, const char *dir) {
    RopeStats r;
    memset(&r, 0, sizeof r);
    rope_check(s, stories->head_size, &r);
    rope_report("stories15M (hs 48, ctx 256)", &r);

    /* Codex's accepted-shape counterexample as a real checkpoint (gen_test_models.py). */
    char path[4096];
    snprintf(path, sizeof path, "%s/rope_hs150.bin", dir);
    LlmModel m;
    LlmState t;
    if (llm_model_open(path, &m) == LLM_OK && llm_state_alloc(&m, m.seq_len, &t) == LLM_OK) {
        memset(&r, 0, sizeof r);
        rope_check(&t, m.head_size, &r);
        rope_report("rope_hs150.bin (hs 150, ctx 112)", &r);
        llm_state_free(&t);
        llm_model_close(&m);
    } else {
        CHECK(0, "rope_hs150.bin must load (valid legacy checkpoint)");
    }
    /* Larger accepted shapes, up to the declared domain: hs 2 has theta_0 = 1 only, so
     * ctx = 2^20 reaches the largest angle that llm_sincos accepts. */
    static const struct { uint64_t hs, ctx; const char *label; } big[] = {
        {150, 28621, "hs 150, ctx 28621 (review)"}, {128, 4096, "hs 128, ctx 4096 (Llama-2)"},
        {2, 1u << 20, "hs 2, ctx 2^20 (max angle)"}};
    for (size_t i = g_quick ? 1 : 0; i < (g_quick ? 2 : 3); i++) {
        if (!rope_state(big[i].hs, big[i].ctx, &m, &t)) { CHECK(0, "rope state %s", big[i].label); continue; }
        memset(&r, 0, sizeof r);
        rope_check(&t, big[i].hs, &r);
        rope_report(big[i].label, &r);
        llm_state_free(&t);
    }
}

/* ------------------------------------------------------------ kernels */

static int bits_equal(const float *a, const float *b, size_t n) { return memcmp(a, b, n * 4) == 0; }

static void test_matmul(void) {
    static const uint64_t shapes[][2] = {{0, 3}, {1, 1}, {1, 7}, {3, 1}, {5, 4}, {16, 16},
                                         {17, 33}, {288, 288}, {288, 768}, {768, 288}, {288, 1000}};
    for (size_t c = 0; c < sizeof shapes / sizeof shapes[0]; c++) {
        uint64_t n = shapes[c][0], d = shapes[c][1];
        float *w = malloc((n * d + 1) * 4), *x = malloc((n + 1) * 4);
        float *a = malloc((d + 1) * 4), *b = malloc((d + 1) * 4), *r = malloc((d + 1) * 4);
        fill(w, n * d, -1, 1);
        fill(x, n, -1, 1);
        a[d] = b[d] = 12345.0f; /* sentinel past the end */
        K_matmul(a, x, w, n, d);
        mm_exact(b, x, w, n, d);
        CHECK(bits_equal(a, b, d) && a[d] == 12345.0f, "matmul %llux%llu not bit-identical to its exact model",
              (unsigned long long)n, (unsigned long long)d);
        ref_matmul(r, x, w, (int)n, (int)d);
        int ok = 1;
        for (uint64_t i = 0; i < d; i++) {
            double S = 0;
            for (uint64_t j = 0; j < n; j++) S += fabs((double)w[i * n + j] * x[j]);
            ok &= fabs((double)a[i] - r[i]) <= 2.0 * (double)n * U * S + 1e-37;
        }
        CHECK(ok, "matmul %llux%llu outside 2nuS bound vs run.c", (unsigned long long)n, (unsigned long long)d);
        free(w); free(x); free(a); free(b); free(r);
    }
    /* overflow propagates identically, in the scalar tail and across vector accumulators */
    float w[2] = {1e30f, 1e30f}, x[2] = {1e30f, -1e30f}, a, b;
    K_matmul(&a, x, w, 2, 1);
    mm_exact(&b, x, w, 2, 1);
    CHECK(bits_equal(&a, &b, 1), "matmul overflow/NaN behaviour matches its exact model");
    float w16[16], x16[16];
    for (int i = 0; i < 16; i++) { w16[i] = 1e30f; x16[i] = (i == 3) ? 1e30f : (i == 6) ? -1e30f : 1.0f; }
    K_matmul(&a, x16, w16, 16, 1);
    mm_exact(&b, x16, w16, 16, 1);
#ifdef MM_ACC
    /* AdvSIMD order: the +inf (element 3) and -inf (element 6) products land in different
     * lanes and only meet in the final combine, so the result is NaN. */
    CHECK(bits_equal(&a, &b, 1) && isnan(a), "matmul +inf and -inf in different lanes give NaN (%g)", (double)a);
#else
    /* Scalar order: fmaf adds the exact product -1e60 to an accumulator that is already
     * +inf, which stays +inf. */
    CHECK(bits_equal(&a, &b, 1) && isinf(a) && a > 0, "scalar matmul overflow stays +inf (%g)", (double)a);
#endif
    /* 4-mod-16 starts for x, w and xout, as the mapped weights have */
    static float wb[300 * 7 + 8], xb[300 + 8], ob[7 + 8], ow[7];
    fill(wb, 300 * 7 + 8, -1, 1);
    fill(xb, 300 + 8, -1, 1);
    for (int off = 1; off < 4; off++) {
        K_matmul(ob + off, xb + off, wb + off, 300, 7);
        mm_exact(ow, xb + off, wb + off, 300, 7);
        CHECK(bits_equal(ob + off, ow, 7), "matmul with every buffer at offset %d floats", off);
    }
}

/* ------------------------------------------------------------ guard pages (Milestone 5) */
/* Padding and sentinels cannot see a load past the end of a buffer when the memory next
 * to it is readable. Here every buffer sits against a PROT_NONE page: with its END flush
 * against the page after it, or its START right after the page before it. A read or write
 * outside the buffer faults; the handler jumps back and the case fails. With the end
 * pinned to a page boundary the length decides the start, so sweeping lengths gives every
 * tail size and every 4-byte alignment residue at the protected end. */
static sigjmp_buf g_guard_jb;
static void guard_segv(int sig) { (void)sig; siglongjmp(g_guard_jb, 1); }

typedef struct { uint8_t *base; size_t len; } Guarded;
static float *guarded(Guarded *g, size_t nfloats, int at_end) {
    size_t pg = (size_t)sysconf(_SC_PAGESIZE), data = (nfloats * 4 + pg - 1) / pg * pg;
    if (data == 0) data = pg;
    g->len = data + 2 * pg;
    g->base = mmap(NULL, g->len, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (g->base == MAP_FAILED) { perror("mmap"); exit(1); }
    mprotect(g->base, pg, PROT_NONE);
    mprotect(g->base + pg + data, pg, PROT_NONE);
    return (float *)(at_end ? g->base + pg + data - nfloats * 4 : g->base + pg);
}
static void unguard(Guarded *g) { munmap(g->base, g->len); }

/* One matmul with x, w and xout all against guard pages. Returns 1 if it did not fault
 * and matched its oracle bit for bit (op_matmul: the scalar order; Milestone 5 step 2
 * swaps in the operation-matched oracle of the vectorised kernel). */
static int guarded_matmul(uint64_t n, uint64_t d, int at_end) {
    Guarded gx, gw, go;
    float *x = guarded(&gx, n, at_end), *w = guarded(&gw, n * d, at_end), *o = guarded(&go, d, at_end);
    float *want = malloc((d + 1) * 4);
    fill(x, n, -1, 1);
    fill(w, n * d, -1, 1);
    mm_exact(want, x, w, n, d);
    struct sigaction sa = {0}, old_segv, old_bus;
    sa.sa_handler = guard_segv;
    sigaction(SIGSEGV, &sa, &old_segv);
    sigaction(SIGBUS, &sa, &old_bus);
    volatile int ok = 0;
    if (sigsetjmp(g_guard_jb, 1) == 0) {
        llm_matmul(o, x, w, n, d); /* direct call: a fault must not unwind through the ABI probe */
        ok = bits_equal(o, want, d);
    }
    sigaction(SIGSEGV, &old_segv, NULL);
    sigaction(SIGBUS, &old_bus, NULL);
    free(want);
    unguard(&gx); unguard(&gw); unguard(&go);
    return ok;
}

/* Control: a 1-float overread of an end-flush buffer must fault (proves the guard works). */
static int guard_control_faults(void) {
    Guarded g;
    volatile float *x = guarded(&g, 5, 1);
    struct sigaction sa = {0}, old;
    sa.sa_handler = guard_segv;
    sigaction(SIGSEGV, &sa, &old);
    volatile int faulted = 0;
    if (sigsetjmp(g_guard_jb, 1) == 0) { float v = x[5]; (void)v; }
    else faulted = 1;
    sigaction(SIGSEGV, &old, NULL);
    unguard(&g);
    return faulted;
}

static void test_guarded_matmul(void) {
    static const uint64_t ds[] = {0, 1, 2, 3, 4, 5, 7, 8, 9};
    int cases = 0, bad = 0;
    for (int at_end = 1; at_end >= 0; at_end--)
        for (uint64_t n = 0; n <= 70; n++)
            for (size_t k = 0; k < sizeof ds / sizeof ds[0]; k++) {
                cases++;
                if (!guarded_matmul(n, ds[k], at_end)) {
                    bad++;
                    if (bad <= 5) fprintf(stderr, "    guarded matmul n=%llu d=%llu %s: fault or mismatch\n",
                                          (unsigned long long)n, (unsigned long long)ds[k],
                                          at_end ? "end-flush" : "start-flush");
                }
            }
    for (uint64_t n = 250; n <= 290; n += 3) { /* long rows, every residue mod 16 */
        cases += 2;
        bad += !guarded_matmul(n, 3, 1) + !guarded_matmul(n, 3, 0);
    }
    CHECK(guard_control_faults(),
          "guard-page control: reading one float past an end-flush buffer must fault");
    CHECK(bad == 0, "guarded matmul: %d of %d cases faulted or mismatched", bad, cases);
    printf("  guarded matmul: %d cases (x, w, xout against PROT_NONE pages, end- and start-flush), %d bad\n",
           cases, bad);
}

static void test_rmsnorm(void) {
    static const uint64_t sizes[] = {1, 2, 3, 7, 64, 288, 768, 1000};
    for (size_t c = 0; c < sizeof sizes / sizeof sizes[0]; c++) {
        uint64_t n = sizes[c];
        float *x = malloc(n * 4), *w = malloc(n * 4), *a = malloc(n * 4), *b = malloc(n * 4),
              *r = malloc(n * 4), *al = malloc(n * 4);
        fill(x, n, -4, 4);
        fill(w, n, -1, 1);
        K_rmsnorm(a, x, w, n);
        op_rmsnorm(b, x, w, n);
        CHECK(bits_equal(a, b, n), "rmsnorm n=%llu not bit-identical", (unsigned long long)n);
        memcpy(al, x, n * 4);
        K_rmsnorm(al, al, w, n);
        CHECK(bits_equal(al, b, n), "rmsnorm n=%llu in place (o == x) differs", (unsigned long long)n);
        ref_rmsnorm(r, x, w, (int)n);
        int ok = 1;
        for (uint64_t j = 0; j < n; j++) ok &= fabs((double)a[j] - r[j]) <= 2.0 * (double)(n + 8) * U * fabs(r[j]) + 1e-37;
        CHECK(ok, "rmsnorm n=%llu outside 2(n+8)u bound vs run.c", (unsigned long long)n);
        memset(x, 0, n * 4);
        K_rmsnorm(a, x, w, n);
        op_rmsnorm(b, x, w, n);
        CHECK(bits_equal(a, b, n), "rmsnorm of zeros");
        free(x); free(w); free(a); free(b); free(r); free(al);
    }
}

static void test_softmax(void) {
    static const uint64_t sizes[] = {1, 2, 3, 16, 256, 1000};
    static const float ranges[] = {1.0f, 30.0f, 200.0f};
    for (size_t c = 0; c < sizeof sizes / sizeof sizes[0]; c++)
        for (size_t g = 0; g < 3; g++) {
            uint64_t n = sizes[c];
            float *a = malloc(n * 4), *b = malloc(n * 4), *r = malloc(n * 4);
            fill(a, n, -ranges[g], ranges[g]);
            if (n > 2) a[n / 2] = -INFINITY;
            memcpy(b, a, n * 4);
            memcpy(r, a, n * 4);
            K_softmax(a, n);
            op_softmax(b, n);
            CHECK(bits_equal(a, b, n), "softmax n=%llu range %g not bit-identical", (unsigned long long)n, ranges[g]);
            ref_softmax(r, (int)n);
            int ok = 1;
            double sum = 0;
            for (uint64_t i = 0; i < n; i++) {
                ok &= fabs((double)a[i] - r[i]) <= 2.0 * (double)(n + 4) * U * fabs(r[i]) + 1e-30;
                sum += a[i];
            }
            CHECK(ok, "softmax n=%llu outside 2(n+4)u bound vs run.c", (unsigned long long)n);
            CHECK(fabs(sum - 1.0) <= (double)(n + 4) * U, "softmax n=%llu sums to %.9g", (unsigned long long)n, sum);
            free(a); free(b); free(r);
        }
    float e[4] = {3.0f, 3.0f, 3.0f, 3.0f};
    K_softmax(e, 4);
    CHECK(e[0] == 0.25f && e[3] == 0.25f, "softmax of equal values");
    float one = 42.0f;
    K_softmax(&one, 1);
    CHECK(one == 1.0f, "softmax of one value is 1");
    K_softmax(NULL, 0); /* must not touch memory */
}

static void test_swiglu_add(void) {
    static const uint64_t sizes[] = {1, 5, 768, 1000};
    for (size_t c = 0; c < sizeof sizes / sizeof sizes[0]; c++) {
        uint64_t n = sizes[c];
        float *h = malloc(n * 4), *h2 = malloc(n * 4), *a = malloc(n * 4), *b = malloc(n * 4);
        fill(h, n, -12, 12);
        fill(h2, n, -3, 3);
        if (n > 3) { h[0] = 100.0f; h[1] = -100.0f; h[2] = 0.0f; } /* exp overflow / underflow */
        memcpy(a, h, n * 4);
        memcpy(b, h, n * 4);
        K_swiglu(a, h2, n);
        op_swiglu(b, h2, n);
        CHECK(bits_equal(a, b, n), "swiglu n=%llu not bit-identical", (unsigned long long)n);
        int ok = 1; /* vs run.c's loop (forward(), FFN) with glibc expf */
        for (uint64_t i = 0; i < n; i++) {
            float v = h[i];
            v *= (1.0f / (1.0f + expf(-v)));
            v *= h2[i];
            ok &= fabs((double)a[i] - v) <= 8.0 * U * fabs(v) + 1e-37;
        }
        CHECK(ok, "swiglu n=%llu outside 8u bound vs run.c loop", (unsigned long long)n);
        memcpy(a, h, n * 4);
        memcpy(b, h, n * 4);
        K_add(a, h2, n);
        op_add(b, h2, n);
        CHECK(bits_equal(a, b, n), "add n=%llu not bit-identical", (unsigned long long)n);
        free(h); free(h2); free(a); free(b);
    }
}

static void test_rope_kernel(const LlmState *s, uint64_t hs) {
    static const uint64_t cfg[][2] = {{288, 288}, {64, 16}, {32, 8}, {96, 96}}; /* dim, kv_dim */
    uint64_t half = hs / 2;
    static const uint64_t poss[] = {0, 1, 100, 255};
    for (size_t c = 0; c < sizeof cfg / sizeof cfg[0]; c++)
        for (size_t p = 0; p < 4; p++) {
            uint64_t dim = cfg[c][0], kvd = cfg[c][1], pos = poss[p] % s->ctx;
            if (dim % hs || kvd % hs) continue;
            float *q = malloc(dim * 4), *k = malloc(kvd * 4), *q2 = malloc(dim * 4), *k2 = malloc(kvd * 4);
            fill(q, dim, -2, 2);
            fill(k, kvd, -2, 2);
            memcpy(q2, q, dim * 4);
            memcpy(k2, k, kvd * 4);
            const float *cr = s->rope_cos + pos * half, *sr = s->rope_sin + pos * half;
            K_rope(q, k, cr, sr, dim, kvd, hs);
            op_rope(q2, k2, cr, sr, dim, kvd, hs);
            CHECK(bits_equal(q, q2, dim) && bits_equal(k, k2, kvd), "rope dim %llu kv %llu pos %llu",
                  (unsigned long long)dim, (unsigned long long)kvd, (unsigned long long)pos);
            free(q); free(k); free(q2); free(k2);
        }
}

static void test_attention_case(uint64_t H, uint64_t kvh, uint64_t hs, uint64_t ctx, uint64_t L,
                                uint64_t layer, uint64_t pos) {
    LlmModel m;
    memset(&m, 0, sizeof m);
    m.n_heads = H; m.n_kv_heads = kvh; m.head_size = hs; m.dim = H * hs; m.kv_dim = kvh * hs;
    m.n_layers = L; m.hidden_dim = 8; m.vocab_size = 8; m.seq_len = ctx;
    LlmState a, b;
    if (llm_state_alloc(&m, ctx, &a) || llm_state_alloc(&m, ctx, &b)) { CHECK(0, "attention state alloc"); return; }
    uint64_t rows = L * ctx * m.kv_dim;
    fill(a.q, m.dim, -1, 1);
    fill(a.key_cache, rows, -1, 1);
    fill(a.value_cache, rows, -1, 1);
    /* Causal mask: every cache row after pos holds NaN and must never be read. */
    for (uint64_t l = 0; l < L; l++)
        for (uint64_t t = pos + 1; t < ctx; t++)
            for (uint64_t i = 0; i < m.kv_dim; i++) {
                a.key_cache[(l * ctx + t) * m.kv_dim + i] = NAN;
                a.value_cache[(l * ctx + t) * m.kv_dim + i] = NAN;
            }
    memcpy(b.q, a.q, m.dim * 4);
    memcpy(b.key_cache, a.key_cache, rows * 4);
    memcpy(b.value_cache, a.value_cache, rows * 4);
    K_attention(&m, &a, layer, pos);
    op_attention(&m, &b, layer, pos);
    int same = bits_equal(a.xb, b.xb, m.dim), finite = 1;
    for (uint64_t h = 0; h < H; h++) same &= bits_equal(a.att + h * ctx, b.att + h * ctx, pos + 1);
    for (uint64_t i = 0; i < m.dim; i++) finite &= isfinite(a.xb[i]);
    CHECK(same, "attention H=%llu kv=%llu hs=%llu pos=%llu layer=%llu not bit-identical",
          (unsigned long long)H, (unsigned long long)kvh, (unsigned long long)hs,
          (unsigned long long)pos, (unsigned long long)layer);
    CHECK(finite, "attention read a masked (NaN) cache row: H=%llu kv=%llu pos=%llu",
          (unsigned long long)H, (unsigned long long)kvh, (unsigned long long)pos);
    double wsum = 0;
    for (uint64_t t = 0; t <= pos; t++) wsum += a.att[t];
    CHECK(fabs(wsum - 1.0) < 1e-5, "attention weights of head 0 sum to %.9g", wsum);
    llm_state_free(&a);
    llm_state_free(&b);
}

/* Milestone 5: llm_attention with q, both caches, att and xb against PROT_NONE pages (end-
 * and start-flush), at the last layer and the last position so the final head reads the
 * very end of every buffer. The state is built by hand: llm_attention reads only ctx, q,
 * key_cache, value_cache, att and xb from it. */
static int guarded_attention(uint64_t H, uint64_t kvh, uint64_t hs, int at_end) {
    enum { CTX = 5, L = 2 };
    LlmModel m;
    memset(&m, 0, sizeof m);
    m.n_heads = H; m.n_kv_heads = kvh; m.head_size = hs; m.dim = H * hs; m.kv_dim = kvh * hs;
    m.n_layers = L; m.seq_len = CTX;
    uint64_t rows = L * CTX * m.kv_dim, pos = CTX - 1, layer = L - 1;
    Guarded gq, gk, gv, ga, gx;
    LlmState s, e;
    memset(&s, 0, sizeof s);
    s.ctx = CTX;
    s.q = guarded(&gq, m.dim, at_end);
    s.key_cache = guarded(&gk, rows, at_end);
    s.value_cache = guarded(&gv, rows, at_end);
    s.att = guarded(&ga, H * CTX, at_end);
    s.xb = guarded(&gx, m.dim, at_end);
    fill(s.q, m.dim, -1, 1);
    fill(s.key_cache, rows, -1, 1);
    fill(s.value_cache, rows, -1, 1);
    e = s; /* the exact model works on copies */
    e.q = malloc(m.dim * 4); e.key_cache = malloc(rows * 4); e.value_cache = malloc(rows * 4);
    e.att = malloc(H * CTX * 4); e.xb = malloc(m.dim * 4);
    memcpy(e.q, s.q, m.dim * 4);
    memcpy(e.key_cache, s.key_cache, rows * 4);
    memcpy(e.value_cache, s.value_cache, rows * 4);
    op_attention(&m, &e, layer, pos);
    struct sigaction sa = {0}, old_segv, old_bus;
    sa.sa_handler = guard_segv;
    sigaction(SIGSEGV, &sa, &old_segv);
    sigaction(SIGBUS, &sa, &old_bus);
    volatile int ok = 0;
    if (sigsetjmp(g_guard_jb, 1) == 0) {
        llm_attention(&m, &s, layer, pos); /* direct call: a fault must not unwind through the probe */
        ok = bits_equal(s.xb, e.xb, m.dim);
        for (uint64_t h = 0; h < H; h++) ok &= bits_equal(s.att + h * CTX, e.att + h * CTX, pos + 1);
    }
    sigaction(SIGSEGV, &old_segv, NULL);
    sigaction(SIGBUS, &old_bus, NULL);
    free(e.q); free(e.key_cache); free(e.value_cache); free(e.att); free(e.xb);
    unguard(&gq); unguard(&gk); unguard(&gv); unguard(&ga); unguard(&gx);
    return ok;
}

static void test_attention(void) {
    static const uint64_t cfg[][3] = {{6, 6, 48}, {8, 2, 8}, {8, 4, 8}, {4, 1, 8}, {1, 1, 2}};
    for (size_t c = 0; c < sizeof cfg / sizeof cfg[0]; c++) {
        uint64_t ctx = 32;
        test_attention_case(cfg[c][0], cfg[c][1], cfg[c][2], ctx, 2, 1, 0);
        test_attention_case(cfg[c][0], cfg[c][1], cfg[c][2], ctx, 2, 1, 13);
        test_attention_case(cfg[c][0], cfg[c][1], cfg[c][2], ctx, 2, 0, ctx - 1);
    }
    /* Milestone 5: a wider range of head sizes (even, 2..66). Written for the AdvSIMD
     * attention that was measured and dropped; kept because it widens the scalar
     * kernel's coverage too. */
    static const uint64_t hss[] = {2, 4, 6, 8, 10, 12, 14, 16, 18, 20, 22, 30, 32, 34, 36, 48, 50, 62, 64, 66};
    for (size_t c = 0; c < sizeof hss / sizeof hss[0]; c++) {
        test_attention_case(3, 1, hss[c], 9, 1, 0, 8);
        test_attention_case(2, 2, hss[c], 9, 2, 1, 3);
    }
    int cases = 0, bad = 0;
    for (int at_end = 1; at_end >= 0; at_end--)
        for (size_t c = 0; c < sizeof hss / sizeof hss[0]; c++) {
            cases += 2;
            bad += !guarded_attention(2, 1, hss[c], at_end) + !guarded_attention(2, 2, hss[c], at_end);
        }
    CHECK(bad == 0, "guarded attention: %d of %d cases faulted or mismatched", bad, cases);
    printf("  guarded attention: %d cases (q, K/V cache, att, xb against PROT_NONE pages), %d bad\n", cases, bad);
}

/* ------------------------------------------------------------ forward pass */

static int argmax_f(const float *p, uint64_t n) { /* run.c sample_argmax */
    int best = 0;
    for (uint64_t i = 1; i < n; i++) if (p[i] > p[best]) best = (int)i;
    return best;
}

typedef struct {
    Err logits, kv, att;          /* aggregates, for reporting only */
    RelMax rlogits, rkv, ratt;    /* largest local relative errors, for reporting */
    int exact_logits, exact_kv, argmax_mismatch, positions;
    int bad_logits, bad_kv, bad_att; /* local (per position / layer / head) violations */
    /* Milestone 5 criteria, with the scalar engine in place of run.c. The scalar engine
     * is op_forward (B): kernel_test_scalar proves it bit-identical to the approved
     * scalar assembly. In the scalar build these hold trivially (A == B). */
    Err s_logits, s_kv, s_att;
    int bad_s_logits, bad_s_kv, bad_s_att;
    int argmax_diff_scalar, argmax_bad_scalar; /* differences / unexplained differences */
} FwdStats;

/* A: the assembly. B: the scalar engine (op_forward). E: the exact C model of the build
 * under test (B itself in the scalar build). */
static void compare_step(const LlmModel *m, const LlmState *A, const LlmState *B, const LlmState *E, void *ref,
                         const DState *D, uint64_t pos, const float *ref_logits, FwdStats *st) {
    uint64_t kvd = m->kv_dim, ctx = A->ctx, L = m->n_layers;
    st->positions++;
    st->exact_logits += bits_equal(A->logits, E->logits, m->vocab_size);
    st->bad_logits += !local_ok(A->logits, ref_logits, D->logits, m->vocab_size, &st->logits, &st->rlogits);
    st->bad_s_logits += !local_ok(A->logits, B->logits, D->logits, m->vocab_size, &st->s_logits, NULL);
    int kv_same = 1;
    for (uint64_t l = 0; l < L; l++) {
        size_t off = (l * ctx + pos) * kvd;
        kv_same &= bits_equal(A->key_cache + off, E->key_cache + off, kvd) &&
                   bits_equal(A->value_cache + off, E->value_cache + off, kvd);
        st->bad_kv += !local_ok(A->key_cache + off, ref_key_cache(ref) + off, D->kc + off, kvd, &st->kv, &st->rkv);
        st->bad_kv += !local_ok(A->value_cache + off, ref_value_cache(ref) + off, D->vc + off, kvd, &st->kv, &st->rkv);
        st->bad_s_kv += !local_ok(A->key_cache + off, B->key_cache + off, D->kc + off, kvd, &st->s_kv, NULL);
        st->bad_s_kv += !local_ok(A->value_cache + off, B->value_cache + off, D->vc + off, kvd, &st->s_kv, NULL);
    }
    st->exact_kv += kv_same;
    for (uint64_t h = 0; h < m->n_heads; h++)
        st->bad_s_att += !local_ok(A->att + h * ctx, B->att + h * ctx, D->att + h * ctx, pos + 1, &st->s_att, NULL);
    for (uint64_t h = 0; h < m->n_heads; h++)
        if (!local_ok(A->att + h * ctx, ref_att(ref) + h * ctx, D->att + h * ctx, pos + 1, &st->att, &st->ratt)) {
            st->bad_att++;
            Err e = {0, 0, 0, 0};
            err_acc(&e, A->att + h * ctx, ref_att(ref) + h * ctx, D->att + h * ctx, pos + 1);
            fprintf(stderr, "    attention row pos %llu head %llu: asm %.3g run.c %.3g max %.3g (limit %.3g)\n",
                    (unsigned long long)pos, (unsigned long long)h, e.e_asm, e.e_ref, e.mx,
                    2.0 * e.e_ref + LOCAL_FLOOR * e.mx);
        }
}

/* Runs positions 0..steps-1 through asm (A), op-identical C (B), run.c and the double
 * oracle on the same tokens. tokens[pos] is the input token; when `generate` is set,
 * tokens after the prompt are run.c's greedy choices and the asm argmax is checked
 * against them. Returns the asm-chosen continuation in asm_next. */
static void run_forward(const char *label, const char *path, uint64_t steps, int *tokens,
                        int n_prompt, int generate, int *asm_next, FwdStats *st) {
    LlmModel m;
    LlmState A, B;
    memset(st, 0, sizeof *st);
    if (llm_model_open(path, &m) != LLM_OK) { CHECK(0, "%s: open", label); return; }
    if (llm_state_alloc(&m, m.seq_len, &A) || llm_state_alloc(&m, m.seq_len, &B)) { CHECK(0, "%s: alloc", label); return; }
#ifdef MM_ACC
    LlmState E; /* the exact model of the production kernels */
    if (llm_state_alloc(&m, m.seq_len, &E)) { CHECK(0, "%s: alloc", label); return; }
    LlmState *Ep = &E;
#else
    LlmState *Ep = &B; /* the scalar build is the scalar engine */
#endif
    void *ref = ref_build(path);
    DState D;
    d_init(&D, &m, m.seq_len);
    for (uint64_t pos = 0; pos < steps && pos < m.seq_len; pos++) {
        int tok = tokens[pos];
        uint64_t st_code = K_forward(&m, &A, (uint64_t)tok, pos);
        CHECK(st_code == LLM_OK, "%s: forward status %llu at pos %llu", label, (unsigned long long)st_code,
              (unsigned long long)pos);
        op_forward(&m, &B, (uint64_t)tok, pos);
#ifdef MM_ACC
        op_forward_mm(&m, Ep, (uint64_t)tok, pos, mm_exact);
#endif
        float *rl = ref_forward(ref, tok, (int)pos);
        d_forward(&D, &m, (uint64_t)tok, pos);
        compare_step(&m, &A, &B, Ep, ref, &D, pos, rl, st);
        int ra = argmax_f(rl, m.vocab_size), aa = argmax_f(A.logits, m.vocab_size);
        st->argmax_mismatch += ra != aa;
        int sa = argmax_f(B.logits, m.vocab_size); /* the scalar engine's choice */
        if (sa != aa) {
            Err e = {0, 0, 0, 0};
            err_acc(&e, A.logits, B.logits, D.logits, m.vocab_size);
            st->argmax_diff_scalar++;
            if (argmax_equiv(sa, aa, D.logits, e.e_ref, e.e_asm))
                /* Milestone 6: a free-running divergence on the board is accepted only at
                 * a position listed here for the same workload (PLAN.md, Milestone 6). */
                printf("    %s pos %llu: explained near-tie: chose %d, scalar chose %d; true logits %.9g vs %.9g,"
                       " errors %.3g + %.3g\n", label, (unsigned long long)pos, aa, sa, D.logits[aa],
                       D.logits[sa], e.e_asm, e.e_ref);
            else {
                st->argmax_bad_scalar++;
                fprintf(stderr, "    pos %llu: chose %d, scalar chose %d; true logits %.9g vs %.9g, errors %.3g + %.3g\n",
                        (unsigned long long)pos, aa, sa, D.logits[aa], D.logits[sa], e.e_asm, e.e_ref);
            }
        }
        if (asm_next) asm_next[pos] = aa;
        /* Teacher forcing from the scalar engine's choice (decision 2). In the scalar build
         * it equals run.c's choice, which the argmax check below requires. */
        if (generate && (int)pos + 1 >= n_prompt && pos + 1 < steps) tokens[pos + 1] = sa;
        /* KV cache rows after pos are still untouched (zero) in every layer. */
        if (pos + 1 < m.seq_len) {
            int clean = 1;
            for (uint64_t l = 0; l < m.n_layers; l++)
                for (uint64_t i = 0; i < m.kv_dim; i++)
                    clean &= A.key_cache[(l * m.seq_len + pos + 1) * m.kv_dim + i] == 0.0f;
            CHECK(clean, "%s: forward at pos %llu wrote a later cache row", label, (unsigned long long)pos);
        }
    }
    /* Invalid token / position: status code, state untouched. */
    float before = A.logits[0], xb0 = A.x[0];
    CHECK(K_forward(&m, &A, m.vocab_size, 0) == LLM_E_TOKEN, "%s: token == vocab rejected", label);
    CHECK(K_forward(&m, &A, 0, A.ctx) == LLM_E_POS, "%s: pos == ctx rejected", label);
    CHECK(A.logits[0] == before && A.x[0] == xb0, "%s: rejected forward left the state untouched", label);

    printf("  forward %-16s %3llu positions: logits bit-identical to the exact model at %d/%d, KV at %d/%d; "
           "argmax mismatches vs run.c %d\n", label, (unsigned long long)st->positions, st->exact_logits,
           st->positions, st->exact_kv, st->positions, st->argmax_mismatch);
    printf("    max |err| vs double oracle   logits: asm %.3g run.c %.3g (|max| %.3g)   KV: asm %.3g run.c %.3g"
           "   att: asm %.3g run.c %.3g\n", st->logits.e_asm, st->logits.e_ref, st->logits.mx,
           st->kv.e_asm, st->kv.e_ref, st->att.e_asm, st->att.e_ref);
    CHECK(st->exact_logits == st->positions, "%s: logits not bit-identical to the exact model", label);
    CHECK(st->exact_kv == st->positions, "%s: KV cache not bit-identical to the exact model", label);
    CHECK(st->bad_logits == 0, "%s: logits violate the per-position criterion at %d positions", label, st->bad_logits);
    CHECK(st->bad_kv == 0, "%s: %d (position, layer, K/V) rows violate the criterion", label, st->bad_kv);
    CHECK(st->bad_att == 0, "%s: %d (position, head) attention rows violate the criterion", label, st->bad_att);
    CHECK(st->logits.nonfinite + st->kv.nonfinite + st->att.nonfinite == 0, "%s: non-finite values", label);
    printf("    per-position checks: %d logit vectors, %d KV rows, %d attention rows; %ld non-finite values\n",
           st->positions, st->positions * (int)m.n_layers * 2, st->positions * (int)m.n_heads,
           st->logits.nonfinite + st->kv.nonfinite + st->att.nonfinite);
    printf("    largest local relative error (err/max|value|), asm vs run.c:  logits %.2g / %.2g   "
           "KV %.2g / %.2g   att %.2g / %.2g   (floor 2^-16 = %.2g)\n",
           st->rlogits.asm_rel, st->rlogits.ref_rel, st->rkv.asm_rel, st->rkv.ref_rel,
           st->ratt.asm_rel, st->ratt.ref_rel, LOCAL_FLOOR);
#ifndef MM_ACC
    /* Only the scalar build follows run.c's order; the production build is held to the
     * scalar-engine argmax rule below instead (decision 2). */
    CHECK(st->argmax_mismatch == 0, "%s: %d argmax mismatches vs run.c", label, st->argmax_mismatch);
#endif

    /* Milestone 5 criteria against the scalar engine (decision 2). */
    printf("    vs scalar engine: max |err| vs double  logits %.3g / %.3g   KV %.3g / %.3g   att %.3g / %.3g"
           "  (this build / scalar);  argmax differences %d (unexplained %d)\n",
           st->s_logits.e_asm, st->s_logits.e_ref, st->s_kv.e_asm, st->s_kv.e_ref, st->s_att.e_asm,
           st->s_att.e_ref, st->argmax_diff_scalar, st->argmax_bad_scalar);
    CHECK(st->bad_s_logits == 0, "%s: logits violate the criterion vs the scalar engine at %d positions", label,
          st->bad_s_logits);
    CHECK(st->bad_s_kv == 0, "%s: %d K/V rows violate the criterion vs the scalar engine", label, st->bad_s_kv);
    CHECK(st->bad_s_att == 0, "%s: %d attention rows violate the criterion vs the scalar engine", label,
          st->bad_s_att);
    CHECK(st->argmax_bad_scalar == 0, "%s: %d argmax choices differ from the scalar engine without a true tie",
          label, st->argmax_bad_scalar);

    d_free(&D);
    ref_free(ref);
    llm_state_free(&A);
    llm_state_free(&B);
#ifdef MM_ACC
    llm_state_free(&E);
#endif
    llm_model_close(&m);
}

static char *read_file(const char *path, size_t *len) {
    FILE *f = fopen(path, "rb");
    if (!f) return NULL;
    fseek(f, 0, SEEK_END);
    long n = ftell(f);
    fseek(f, 0, SEEK_SET);
    char *buf = malloc((size_t)n + 1);
    *len = fread(buf, 1, (size_t)n, f);
    buf[*len] = 0;
    fclose(f);
    return buf;
}

/* Greedy decoding exactly like run.c generate() with -t 0 -n 64 -i "Once upon a time",
 * but every logit comes from llm_forward; text must equal the committed fixture. */
static void test_greedy(const char *model, const char *tokpath, const char *fixture) {
    enum { MAXSTEPS = 64 };
    const int STEPS = g_quick ? 16 : MAXSTEPS;
    void *tok = ref_tokenizer(tokpath, 32000);
    int prompt[MAXSTEPS + 8], tokens[MAXSTEPS + 1], asm_next[MAXSTEPS];
    int n = ref_encode(tok, "Once upon a time", prompt);
    CHECK(n >= 2 && prompt[0] == 1, "prompt encodes with BOS (%d tokens)", n);
    memset(tokens, 0, sizeof tokens);
    for (int i = 0; i < n && i < STEPS; i++) tokens[i] = prompt[i];
    FwdStats st;
    run_forward("stories15M", model, (uint64_t)STEPS, tokens, n, 1, asm_next, &st);
    if (g_quick) return;

    /* Rebuild run.c's printed text from the asm choices (as generate() does). */
    char text[8192] = {0};
    size_t len = 0;
    int token = tokens[0];
    for (int pos = 0; pos < STEPS; pos++) {
        int next = pos < n - 1 ? prompt[pos + 1] : asm_next[pos];
        if (next == 1) break;
        const char *piece = ref_decode(tok, token, next);
        if (ref_piece_printable(piece) && len + strlen(piece) < sizeof text - 2) {
            memcpy(text + len, piece, strlen(piece));
            len += strlen(piece);
        }
        token = next;
    }
    text[len++] = '\n';
    size_t flen = 0;
    char *want = read_file(fixture, &flen);
    CHECK(want && flen == len && memcmp(want, text, len) == 0,
          "asm greedy text differs from the committed fixture:\n  got:  %.*s\n  want: %s", (int)len, text,
          want ? want : "(unreadable)");
    printf("  greedy: 64 steps with llm_forward reproduce the committed fixture byte for byte: %s\n",
           (want && flen == len && memcmp(want, text, len) == 0) ? "yes" : "NO");
    free(want);
}

/* Milestone 5, decision 2: a longer teacher-forced run (every position of the
 * 256-token context) on a second prompt, so the argmax and per-tensor criteria see
 * attention over long histories. Full mode only; about three minutes under QEMU. */
static void test_long_context(const char *model, const char *tokpath) {
    enum { STEPS = 256 };
    void *tok = ref_tokenizer(tokpath, 32000);
    int prompt[STEPS + 8], tokens[STEPS + 1];
    int n = ref_encode(tok, "The little dog wanted to play in the park with his friend", prompt);
    CHECK(n >= 2 && prompt[0] == 1, "long-context prompt encodes with BOS (%d tokens)", n);
    memset(tokens, 0, sizeof tokens);
    for (int i = 0; i < n && i < STEPS; i++) tokens[i] = prompt[i];
    FwdStats st;
    run_forward("stories15M-256", model, STEPS, tokens, n, 1, NULL, &st);
}

/* Milestone 6 (Codex plan review): replay each long benchmark workload itself, from its
 * committed prompt file, teacher-forced along the scalar engine's history over the whole
 * context, with the per-tensor criteria and the argmax rule at every position. Evidence
 * from another prompt cannot explain a divergence on these workloads. Full mode only. */
static void test_workload_replay(const char *model, const char *tokpath, const char *dir, const char *name) {
    enum { STEPS = 256, MAXP = 2048 };
    char path[4096], label[64];
    snprintf(path, sizeof path, "%s/%s.txt", dir, name);
    snprintf(label, sizeof label, "replay-%s", name);
    size_t len = 0;
    char *text = read_file(path, &len);
    CHECK(text && len > 0 && len < MAXP && strlen(text) == len, "%s: prompt file %s readable and plain", label, path);
    if (!text || len == 0 || len >= MAXP || strlen(text) != len) { free(text); return; }
    void *tok = ref_tokenizer(tokpath, 32000);
    static int prompt[MAXP + 8];
    int tokens[STEPS + 1];
    int n = ref_encode(tok, text, prompt);
    CHECK(n >= 2 && n < STEPS && prompt[0] == 1, "%s: prompt encodes with BOS in under %d tokens (%d)", label, STEPS, n);
    printf("  %s: prompt %zu bytes, %d tokens with BOS\n", label, len, n);
    memset(tokens, 0, sizeof tokens);
    for (int i = 0; i < n && i < STEPS; i++) tokens[i] = prompt[i];
    FwdStats st;
    if (n >= 2 && n < STEPS) run_forward(label, model, STEPS, tokens, n, 1, NULL, &st);
    free(text);
}

static void test_synthetic(const char *dir, const char *name, uint64_t vocab, uint64_t seq) {
    char path[4096];
    snprintf(path, sizeof path, "%s/%s", dir, name);
    int tokens[64];
    for (uint64_t p = 0; p < seq && p < 64; p++) tokens[p] = (int)((p * 7 + 3) % vocab);
    FwdStats st;
    run_forward(name, path, seq, tokens, (int)seq, 0, NULL, &st);
}

int main(int argc, char **argv) {
    if (argc != 5 && argc != 6) {
        fprintf(stderr, "usage: %s <stories15M.bin> <models-dir> <tokenizer.bin> <fixture-stdout> [prompts-dir]\n",
                argv[0]);
        return 2;
    }
    g_quick = getenv("KTEST_QUICK") != NULL;
    printf("build: %s\n", BUILD_KIND);
    printf("math functions%s\n", g_quick ? " (quick mode)" : "");
    test_comparators();
    test_argmax_rule();
    test_expf();
    test_exp_double();
    test_sincos();

    LlmModel m;
    LlmState s;
    if (llm_model_open(argv[1], &m) != LLM_OK || llm_state_alloc(&m, m.seq_len, &s) != LLM_OK) {
        fprintf(stderr, "cannot load %s\n", argv[1]);
        return 1;
    }
    test_rope_tables(&m, &s, argv[2]);
    printf("kernels\n");
    test_matmul();
    test_guarded_matmul();
    test_rmsnorm();
    test_softmax();
    test_swiglu_add();
    test_rope_kernel(&s, m.head_size);
    test_attention();
    llm_state_free(&s);
    llm_model_close(&m);

    printf("forward pass\n");
    test_synthetic(argv[2], "valid_gqa_unshared.bin", 50, 16);
    test_synthetic(argv[2], "valid_mqa_shared.bin", 20, 8);
    test_greedy(argv[1], argv[3], argv[4]);
    if (!g_quick) test_long_context(argv[1], argv[3]);
    if (!g_quick && argc == 6) {
        test_workload_replay(argv[1], argv[3], argv[5], "w2");
        test_workload_replay(argv[1], argv[3], argv[5], "w3");
    }

    printf("kernel tests: %d passed, %d failed, %lu ABI-checked calls into assembly\n", g_pass, g_fail, g_abi);
    return g_fail ? 1 : 0;
}
