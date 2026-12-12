/* Milestone 3 tests: tokenizer and sampler against the pinned run.c (dev-only).
 *
 *   tok_test <tokenizer.bin> <generated-models-dir>
 *
 * Every call into the assembly goes through abi_call_regs (AAPCS64 preservation).
 * Bulk comparisons use direct calls after an ABI-checked sample. */
#define _GNU_SOURCE
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "llm_api.h"
#include "runc_ref.h"

static int g_pass, g_fail;
static unsigned long g_abi;
#define CHECK(cond, ...)                                                          \
    do {                                                                          \
        if (cond) g_pass++;                                                       \
        else { g_fail++; fprintf(stderr, "FAIL %s:%d: ", __FILE__, __LINE__);      \
               fprintf(stderr, __VA_ARGS__); fputc('\n', stderr); }               \
    } while (0)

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
        fprintf(stderr, "FAIL: %s violated AAPCS64 (mask 0x%llx)\n", name, (unsigned long long)abi_violations);
    }
}
static double fbits(float f) { uint32_t u; memcpy(&u, &f, 4); double d; uint64_t b = u; memcpy(&d, &b, 8); return d; }

static uint64_t K_load(const char *path, uint64_t vocab, LlmTok *t) {
    acall("llm_tok_load", (const void *)llm_tok_load, XA(P(path), vocab, P(t)), NOD);
    return g_out[0];
}
static uint64_t K_encode(LlmTok *t, const char *s, int bos, int eos, uint32_t *tok, uint64_t *n) {
    acall("llm_tok_encode", (const void *)llm_tok_encode, XA(P(t), P(s), (uint64_t)bos, (uint64_t)eos, P(tok), P(n)), NOD);
    return g_out[0];
}

static uint64_t rs = 0x9E3779B97F4A7C15ull;
static uint64_t rnd(void) { rs ^= rs << 13; rs ^= rs >> 7; rs ^= rs << 17; return rs; }
static double urand(void) { return (double)(rnd() >> 11) * 0x1.0p-53; }

/* ------------------------------------------------------------ tokenizer */

static void test_vocab_and_lookup(LlmTok *t, void *ref, uint64_t V) {
    int bad_bytes = 0, bad_score = 0, bad_lookup = 0;
    for (uint64_t i = 0; i < V; i++) {
        const char *rv = ref_vocab(ref, (int)i);
        uint64_t len = t->ent[i] >> 48;
        const uint8_t *p = t->map_base + (t->ent[i] & 0xFFFFFFFFFFFFull);
        bad_bytes += len != strlen(rv) || memcmp(p, rv, len) != 0;
        bad_score += memcmp(&t->scores[i], &(float){ref_score(ref, (int)i)}, 4) != 0;
        int64_t id = (i % 997 == 0) ? (acall("llm_tok_lookup", (const void *)llm_tok_lookup, XA(P(t), P(p), len), NOD),
                                       (int64_t)g_out[0])
                                    : llm_tok_lookup(t, p, len);
        bad_lookup += id != (int64_t)i;
    }
    CHECK(bad_bytes == 0, "%d token strings differ from run.c", bad_bytes);
    CHECK(bad_score == 0, "%d token scores differ from run.c", bad_score);
    CHECK(bad_lookup == 0, "%d vocabulary strings do not look up to their own id", bad_lookup);
    CHECK(t->max_len == (uint64_t)ref_max_token_length(ref), "max_token_length");

    /* The sorted index is strictly increasing in strcmp order (run.c's sorted_vocab
     * order). A different but self-consistent order would still look up correctly, so
     * this is checked directly. */
    int bad_order = 0;
    for (uint64_t i = 0; i < V; i++) {
        bad_order += t->sorted[i] >= V;
        if (i + 1 < V && t->sorted[i] < V && t->sorted[i + 1] < V)
            bad_order += strcmp(ref_vocab(ref, (int)t->sorted[i]), ref_vocab(ref, (int)t->sorted[i + 1])) >= 0;
    }
    CHECK(bad_order == 0, "%d sorted-index entries out of strcmp order", bad_order);

    /* Random strings, mostly not in the vocabulary: same answer as run.c str_lookup. */
    int mism = 0, found = 0;
    char s[40];
    for (int k = 0; k < 20000; k++) {
        int n = 1 + (int)(rnd() % 8);
        for (int j = 0; j < n; j++) s[j] = (char)(k % 3 ? 'a' + rnd() % 26 : 1 + rnd() % 255);
        s[n] = 0;
        int r = ref_str_lookup(ref, s);
        int64_t a = llm_tok_lookup(t, s, (uint64_t)n);
        mism += (int64_t)r != a;
        found += r >= 0;
    }
    CHECK(mism == 0, "%d random-string lookups differ from run.c", mism);
    printf("  vocabulary: %llu tokens identical to run.c; 20000 random lookups (%d hits) identical\n",
           (unsigned long long)V, found);
}

static int encode_same(LlmTok *t, void *ref, const char *s, int bos, int eos, int abi) {
    size_t L = strlen(s);
    int *rt = malloc((L + 3) * sizeof(int));
    uint32_t *at = malloc((L + 3) * sizeof(uint32_t));
    uint64_t an = 0;
    int rn = ref_encode_ex(ref, s, bos, eos, rt);
    uint64_t st = abi ? K_encode(t, s, bos, eos, at, &an) : llm_tok_encode(t, s, (uint64_t)bos, (uint64_t)eos, at, &an);
    int ok = st == LLM_OK && an == (uint64_t)rn;
    for (int i = 0; ok && i < rn; i++) ok = at[i] == (uint32_t)rt[i];
    free(rt);
    free(at);
    return ok;
}

static void test_encode(LlmTok *t, void *ref) {
    static const char *corpus[] = {
        "", "Once upon a time", "Once upon a time", " ", "  ", "a", "Hello, world!",
        "The quick brown fox jumps over the lazy dog.", "Lily and Tom are twins.\nThey play.",
        "tab\there", "1234567890 3.14159 -42", "!@#$%^&*()_+-=[]{}|;':\",./<>?`~",
        "caf\xc3\xa9 na\xc3\xafve r\xc3\xa9sum\xc3\xa9", "\xe4\xb8\xad\xe6\x96\x87\xe6\xb5\x8b\xe8\xaf\x95",
        "emoji \xf0\x9f\x90\xb1\xf0\x9f\x9a\x80 done", "\xf0\x9f\x98\x80\xf0\x9f\x98\x81\xf0\x9f\x98\x82",
        "\x80\x80\x80", "\xc3", "\xe4\xb8", "a\x80" "b\xbf\xbf" "c", "\xf0\x9f\x90\xb1\x80\x80\x80\x80",
        "\xff\xfe\xfd", "\x01\x02\x03\x7f", "<0x41>", "<s></s>", "\n\n\n",
        "Ünïcödé 🐱 test", "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
        "the the the the the the the the the the the the the the the the",
    };
    int bad = 0, cases = 0;
    for (size_t i = 0; i < sizeof corpus / sizeof corpus[0]; i++)
        for (int bos = 0; bos < 2; bos++)
            for (int eos = 0; eos < 2; eos++) {
                cases++;
                if (!encode_same(t, ref, corpus[i], bos, eos, 1)) {
                    bad++;
                    fprintf(stderr, "    encode mismatch: \"%s\" bos %d eos %d\n", corpus[i], bos, eos);
                }
            }
    /* Random strings: printable ASCII, arbitrary bytes, and UTF-8 code points. */
    char s[300];
    for (int k = 0; k < 3000; k++) {
        int kind = k % 3, n = (int)(rnd() % (k % 50 == 0 ? 250 : 40)), j = 0;
        while (j < n) {
            if (kind == 0) s[j++] = (char)(32 + rnd() % 95);
            else if (kind == 1) s[j++] = (char)(1 + rnd() % 255);
            else {
                uint32_t cp = (uint32_t)(rnd() % 4 == 0 ? 0x20 + rnd() % 0x60 : 0x80 + rnd() % 0x10FF80);
                if (cp >= 0xD800 && cp < 0xE000) cp = 0x4E2D;
                if (cp < 0x80 && j < n) s[j++] = (char)cp;
                else if (cp < 0x800 && j + 1 < n) { s[j++] = (char)(0xC0 | cp >> 6); s[j++] = (char)(0x80 | (cp & 63)); }
                else if (cp < 0x10000 && j + 2 < n) {
                    s[j++] = (char)(0xE0 | cp >> 12); s[j++] = (char)(0x80 | ((cp >> 6) & 63)); s[j++] = (char)(0x80 | (cp & 63));
                } else if (j + 3 < n) {
                    s[j++] = (char)(0xF0 | cp >> 18); s[j++] = (char)(0x80 | ((cp >> 12) & 63));
                    s[j++] = (char)(0x80 | ((cp >> 6) & 63)); s[j++] = (char)(0x80 | (cp & 63));
                } else break;
            }
        }
        s[j] = 0;
        cases++;
        if (!encode_same(t, ref, s, (int)(rnd() & 1), (int)(rnd() & 1), k % 100 == 0)) bad++;
    }
    CHECK(bad == 0, "%d of %d encodings differ from run.c", bad, cases);
    printf("  encode: %d strings (corpus x BOS/EOS, random ASCII, raw bytes, UTF-8) identical to run.c\n", cases);
}

/* The 50-token synthetic vocabulary holds 2-, 3- and 4-byte UTF-8 tokens. Strings built
 * only from in-vocabulary groups are well defined in run.c and must encode identically.
 * A byte whose fallback id (byte + 3) is >= 50 must be rejected (run.c reads past its
 * vocabulary there). */
static void test_encode_small(LlmTok *t, void *ref) {
    static const char *ok[] = {
        "a", "b", "ab", "ba", " a b", "aaa bbb ab", "\xf0\x9f\x90\xb1", "a\xf0\x9f\x90\xb1" "b",
        "\xc3\xa9\xe4\xb8\xad\xf0\x9f\x90\xb1", "\xf0\x9f\x90\xb1\xf0\x9f\x90\xb1 \xf0\x9f\x90\xb1",
        "\xe4\xb8\xad \xc3\xa9 a", "",
    };
    int bad = 0, cases = 0;
    for (size_t i = 0; i < sizeof ok / sizeof ok[0]; i++)
        for (int bos = 0; bos < 2; bos++)
            for (int eos = 0; eos < 2; eos++) {
                cases++;
                if (!encode_same(t, ref, ok[i], bos, eos, 1)) {
                    bad++;
                    fprintf(stderr, "    gqa50 encode mismatch: \"%s\" bos %d eos %d\n", ok[i], bos, eos);
                }
            }
    CHECK(bad == 0, "gqa50: %d of %d encodings differ from run.c", bad, cases);
    static const char *oob[] = {"q", "abq", "\xf0\x9f\x90", "a\x80", "\xff", "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"};
    int notrej = 0;
    for (size_t i = 0; i < sizeof oob / sizeof oob[0]; i++) {
        uint32_t toks[64];
        uint64_t nt;
        notrej += K_encode(t, oob[i], 1, 0, toks, &nt) != LLM_E_TOKEN;
    }
    CHECK(notrej == 0, "gqa50: %d out-of-vocabulary byte fallbacks not rejected", notrej);
    printf("  encode gqa50: %d strings with 2/3/4-byte UTF-8 tokens identical to run.c; "
           "6 out-of-range byte fallbacks rejected\n", cases);
}

static void test_decode(LlmTok *t, void *ref, uint64_t V, const char *label) {
    static const int prevs[] = {1, 2, 500};
    int bad = 0, badp = 0;
    for (int pi = 0; pi < 3; pi++)
        for (uint64_t i = 0; i < V; i++) {
            const void *out[2];
            if (i % 1013 == 0) {
                acall("llm_tok_decode", (const void *)llm_tok_decode, XA(P(t), (uint64_t)prevs[pi], i, P(out)), NOD);
            } else {
                llm_tok_decode(t, (uint64_t)prevs[pi], i, out);
            }
            const char *rp = ref_decode(ref, prevs[pi], (int)i);
            uint64_t len = (uint64_t)(uintptr_t)out[1];
            /* run.c pieces are C strings; a decoded raw byte 0 is the empty string */
            size_t rl = strlen(rp);
            int same = (len == rl && memcmp(out[0], rp, rl) == 0) ||
                       (len == 1 && rl == 0 && ((const uint8_t *)out[0])[0] == 0);
            bad += !same;
            badp += (int)llm_piece_printable(out[0], len) != ref_piece_printable(rp);
        }
    CHECK(bad == 0, "%s: %d decoded pieces differ from run.c", label, bad);
    CHECK(badp == 0, "%s: %d printable decisions differ from run.c", label, badp);
    printf("  decode %-14s %llu tokens x 3 predecessors identical to run.c (pieces and printable filter)\n",
           label, (unsigned long long)V);
}

static void test_tokenizer_corpus(const char *dir) {
    char path[4096], line[512];
    snprintf(path, sizeof path, "%s/tok_manifest.tsv", dir);
    FILE *f = fopen(path, "r");
    CHECK(f != NULL, "open %s", path);
    int n = 0;
    while (f && fgets(line, sizeof line, f)) {
        char name[256];
        unsigned long long vocab;
        int want;
        if (sscanf(line, "%255[^\t]\t%llu\t%d", name, &vocab, &want) != 3) continue;
        if (snprintf(path, sizeof path, "%s/%s", dir, name) >= (int)sizeof path) continue;
        LlmTok t;
        memset(&t, 0x5a, sizeof t);
        uint64_t st = K_load(path, vocab, &t);
        CHECK(st == (uint64_t)want, "tokenizer %s: status %llu, want %d", name, (unsigned long long)st, want);
        if (st != LLM_OK) {
            CHECK(t.map_base == NULL && t.arena.base == NULL && t.space_id == -1,
                  "tokenizer %s: failed load left state behind", name);
        } else {
            if (strcmp(name, "tok_nospace.bin") == 0) {
                uint32_t toks[8];
                uint64_t nt;
                CHECK(t.space_id == -1, "tok_nospace has no space token");
                CHECK(K_encode(&t, "hi", 1, 0, toks, &nt) == LLM_E_TOK_SPACE, "non-empty prompt without \" \" token");
                CHECK(K_encode(&t, "", 1, 0, toks, &nt) == LLM_OK && nt == 1 && toks[0] == 1, "empty prompt still encodes");
            }
            if (strstr(name, "tok_gqa50") || strstr(name, "tok_mqa20")) {
                void *ref = ref_tokenizer(path, (int)vocab);
                test_decode(&t, ref, vocab, name + 4);
                if (strstr(name, "tok_gqa50")) test_encode_small(&t, ref);
                ref_free_tokenizer(ref);
            }
            if (strcmp(name, "tok_v2.bin") == 0) {
                /* Two tokens: BOS (id 1) exists, EOS (id 2) does not. */
                uint32_t toks[8];
                uint64_t nt = 99;
                CHECK(K_encode(&t, "", 1, 0, toks, &nt) == LLM_OK && nt == 1 && toks[0] == 1, "vocab 2: BOS only");
                CHECK(K_encode(&t, "", 1, 1, toks, &nt) == LLM_E_TOKEN, "vocab 2: EOS out of range");
                CHECK(K_encode(&t, " ", 0, 0, toks, &nt) == LLM_OK && nt == 2, "vocab 2: space prompt");
                CHECK(K_encode(&t, "x", 0, 0, toks, &nt) == LLM_E_TOKEN, "vocab 2: byte fallback out of range");
            }
            acall("llm_tok_free", (const void *)llm_tok_free, XA(P(&t)), NOD);
            acall("llm_tok_free", (const void *)llm_tok_free, XA(P(&t)), NOD); /* idempotent */
        }
        n++;
    }
    if (f) fclose(f);
    CHECK(n >= 15, "tokenizer corpus cases: %d", n);
    printf("  tokenizer corpus: %d files, every status as expected\n", n);
}

/* ------------------------------------------------------------ sampler */

static void softmax_d(float *p, int n, double scale) {
    double mx = -1e300, sum = 0;
    for (int i = 0; i < n; i++) if (p[i] > mx) mx = p[i];
    for (int i = 0; i < n; i++) { p[i] = (float)exp((p[i] - mx) * scale); sum += p[i]; }
    for (int i = 0; i < n; i++) p[i] = (float)(p[i] / sum);
}

/* Op-identical top-k reference (documented semantics: before-order, then top-p, then
 * run.c's cumulative / cdf walk in float). */
typedef struct { float prob; int index; } PI;
static int pi_before(const void *a, const void *b) {
    const PI *x = a, *y = b;
    if (x->prob > y->prob) return -1;
    if (x->prob < y->prob) return 1;
    return (x->index > y->index) - (x->index < y->index);
}
static int ref_topk(const float *p, int n, int k, float topp, float coin) {
    PI *v = malloc((size_t)n * sizeof *v);
    for (int i = 0; i < n; i++) { v[i].prob = p[i]; v[i].index = i; }
    qsort(v, (size_t)n, sizeof *v, pi_before);
    int trunc = topp > 0 && topp < 1, last = k - 1;
    float cum = 0.0f;
    for (int i = 0; i < k; i++) { cum += v[i].prob; if (trunc && cum > topp) { last = i; break; } }
    float r = coin * cum, cdf = 0.0f;
    int res = v[last].index;
    for (int i = 0; i <= last; i++) { cdf += v[i].prob; if (r < cdf) { res = v[i].index; break; } }
    free(v);
    return res;
}

static int topp_candidates(const float *p, int n, float topp) {
    float cutoff = (1.0f - topp) / (float)(n - 1);
    int c = 0;
    for (int i = 0; i < n; i++) c += p[i] >= cutoff;
    return c;
}

static int has_ties_among_candidates(const float *p, int n, float topp) {
    float cutoff = (1.0f - topp) / (float)(n - 1);
    int c = 0;
    float *v = malloc((size_t)n * sizeof *v);
    for (int i = 0; i < n; i++) if (p[i] >= cutoff) v[c++] = p[i];
    int tie = 0;
    for (int i = 0; i < c && !tie; i++)
        for (int j = i + 1; j < c && !tie; j++) tie = v[i] == v[j];
    free(v);
    return tie;
}

static void test_sampler(void) {
    /* PRNG streams, several seeds. */
    static const uint64_t seeds[] = {1, 42, 1234567, 0xDEADBEEFull, 1732860000ull};
    int bad = 0;
    for (size_t s = 0; s < 5; s++) {
        unsigned long long a = seeds[s], r = seeds[s];
        uint64_t b = seeds[s];
        (void)r;
        for (int i = 0; i < 200000; i++) bad += llm_rng_u32(&b) != ref_random_u32(&a);
        bad += b != a; /* states stay in lockstep */
        unsigned long long c = seeds[s];
        uint64_t d = seeds[s];
        for (int i = 0; i < 2000; i++) {
            float x;
            if (i % 500 == 0) {
                acall("llm_rng_f32", (const void *)llm_rng_f32, XA(P(&d)), NOD);
                uint32_t u = (uint32_t)g_out[2];
                memcpy(&x, &u, 4);
            } else {
                x = llm_rng_f32(&d);
            }
            float y = ref_random_f32(&c);
            bad += memcmp(&x, &y, 4) != 0;
        }
        bad += d != c;
    }
    CHECK(bad == 0, "%d PRNG draws differ from run.c", bad);
    printf("  rng: 5 seeds x 200000 u32 + 2000 f32 draws bit-identical to run.c\n");

    /* sample_mult / sample_topp on softmax distributions. */
    static const int sizes[] = {2, 7, 100, 32000};
    static const float topps[] = {0.1f, 0.5f, 0.9f, 0.95f, 0.99f};
    int mult_bad = 0, topp_bad = 0, topp_tie_diff = 0, cases = 0, topk_bad = 0, topp_empty = 0;
    for (size_t si = 0; si < 4; si++) {
        int n = sizes[si];
        float *p = malloc((size_t)n * 4), *q = malloc((size_t)n * 4);
        void *pa = malloc((size_t)n * 8), *pr = malloc((size_t)n * 8);
        for (int trial = 0; trial < (n > 1000 ? 30 : 300); trial++) {
            for (int i = 0; i < n; i++) p[i] = (float)((urand() - 0.5) * 20.0);
            if (trial % 5 == 0) for (int i = 1; i < n; i += 3) p[i] = p[i - 1]; /* ties */
            softmax_d(p, n, trial % 2 ? 1.0 : 0.3);
            float coin = (float)urand();
            if (trial == 0) coin = 0.0f;
            if (trial == 1) coin = 0.99999994f;
            cases++;
            int r = ref_sample_mult(p, n, coin);
            double din[8] = {fbits(coin)};
            acall("llm_sample_mult", (const void *)llm_sample_mult, XA(P(p), (uint64_t)n), din);
            mult_bad += (int)g_out[0] != r;
            for (size_t ti = 0; ti < 5; ti++) {
                uint64_t ar = llm_sample_topp(p, (uint64_t)n, topps[ti], pa, coin);
                if (topp_candidates(p, n, topps[ti]) == 0) {
                    /* run.c reads probindex[-1] here (undefined); we return the argmax */
                    topp_empty++;
                    topp_bad += (int)ar != ref_argmax(p, n);
                    continue;
                }
                memcpy(q, p, (size_t)n * 4);
                int rr = ref_sample_topp(q, n, topps[ti], pr, coin);
                if ((int)ar != rr) {
                    if (has_ties_among_candidates(p, n, topps[ti])) topp_tie_diff++;
                    else topp_bad++;
                }
                if (n > 2) {
                    int k = 1 + (int)(rnd() % (uint64_t)(n - 1));
                    uint64_t ak = llm_sample_topk(p, (uint64_t)n, (uint64_t)k, topps[ti], pa, coin);
                    topk_bad += (int)ak != ref_topk(p, n, k, topps[ti], coin);
                }
            }
        }
        free(p); free(q); free(pa); free(pr);
    }
    /* Exact boundaries random draws never hit. Every value is exact in float, and a
     * real coin (a multiple of 2^-24) can land on them. */
    {
        uint64_t pa_small[8], pr_small[8]; /* 3 x {float prob; int index} */
        static const struct { float p[3]; int n; float coin; } mb[] = {
            {{0.5f, 0.5f}, 2, 0.5f}, {{0.25f, 0.25f, 0.5f}, 3, 0.25f}, {{0.25f, 0.25f, 0.5f}, 3, 0.5f},
            {{0.75f, 0.25f}, 2, 0.75f}};
        for (size_t i = 0; i < sizeof mb / sizeof mb[0]; i++) {
            float p[3];
            memcpy(p, mb[i].p, sizeof p);
            int r = ref_sample_mult(p, mb[i].n, mb[i].coin);
            mult_bad += (int)llm_sample_mult(p, (uint64_t)mb[i].n, mb[i].coin) != r;
            cases++;
        }
        /* cumulative == topp exactly: run.c keeps going (strict >). */
        static const struct { float p[3]; float topp, coin; int want; } tb[] = {
            {{0.5f, 0.3125f, 0.1875f}, 0.5f, 0.9f, 1},
            {{0.3125f, 0.1875f, 0.5f}, 0.5f, 0.9f, 0},
            {{0.5f, 0.3125f, 0.1875f}, 0.5f, 0.5f, 0}};
        for (size_t i = 0; i < sizeof tb / sizeof tb[0]; i++) {
            float p[3], q[3];
            memcpy(p, tb[i].p, sizeof p);
            memcpy(q, tb[i].p, sizeof q);
            uint64_t ar = llm_sample_topp(p, 3, tb[i].topp, pa_small, tb[i].coin);
            int rr = ref_sample_topp(q, 3, tb[i].topp, pr_small, tb[i].coin);
            topp_bad += (int)ar != rr || rr != tb[i].want;
            cases++;
        }
    }
    CHECK(mult_bad == 0, "%d sample_mult choices differ from run.c", mult_bad);
    CHECK(topp_bad == 0, "%d sample_topp choices differ from run.c without probability ties", topp_bad);
    CHECK(topk_bad == 0, "%d sample_topk choices differ from the reference", topk_bad);
    printf("  sampling: %d distributions: sample_mult identical; sample_topp identical except %d cases with tied "
           "probabilities (order unspecified in run.c's qsort); %d empty-candidate cases (run.c undefined) "
           "return the argmax; top-k identical to its reference\n", cases, topp_tie_diff, topp_empty);

    /* Full llm_sample: temperature, softmax, coin and dispatch vs an op-identical C
     * pipeline using the same llm_softmax, and run.c's samplers for the final pick. */
    int n = 32000, sbad = 0;
    float *logits = malloc((size_t)n * 4), *a = malloc((size_t)n * 4), *b = malloc((size_t)n * 4);
    void *pr = malloc((size_t)n * 8);
    static const struct { float t, p; uint64_t k; } cfg[] = {
        {0.0f, 0.9f, 0}, {1.0f, 0.9f, 0}, {0.8f, 0.0f, 0}, {1.0f, 1.0f, 0}, {0.5f, 0.5f, 0}, {1.2f, 0.95f, 0},
        {1.0f, 0.9f, 40}, {0.7f, 0.0f, 5}};
    for (size_t c = 0; c < sizeof cfg / sizeof cfg[0]; c++) {
        LlmSampler s;
        double din[8] = {fbits(cfg[c].t), fbits(cfg[c].p)};
        acall("llm_sampler_init", (const void *)llm_sampler_init, XA(P(&s), (uint64_t)n, cfg[c].k, 1234 + c), din);
        CHECK(g_out[0] == LLM_OK, "sampler init");
        unsigned long long rng = 1234 + c;
        for (int trial = 0; trial < 6; trial++) {
            for (int i = 0; i < n; i++) logits[i] = (float)((urand() - 0.5) * 16.0);
            memcpy(a, logits, (size_t)n * 4);
            memcpy(b, logits, (size_t)n * 4);
            acall("llm_sample", (const void *)llm_sample, XA(P(&s), P(a)), NOD);
            int got = (int)g_out[0], want;
            if (cfg[c].t == 0.0f) {
                want = ref_argmax(b, n);
            } else {
                for (int q = 0; q < n; q++) b[q] /= cfg[c].t;
                llm_softmax(b, (uint64_t)n);
                float coin = ref_random_f32(&rng);
                if (cfg[c].k > 0 && cfg[c].k < (uint64_t)n) want = ref_topk(b, n, (int)cfg[c].k, cfg[c].p, coin);
                else if (cfg[c].p <= 0 || cfg[c].p >= 1) want = ref_sample_mult(b, n, coin);
                else want = ref_sample_topp(b, n, cfg[c].p, pr, coin);
            }
            sbad += got != want;
        }
        CHECK(cfg[c].t == 0.0f || s.rng == rng, "sampler RNG state tracks run.c (config %zu)", c);
        acall("llm_sampler_free", (const void *)llm_sampler_free, XA(P(&s)), NOD);
    }
    CHECK(sbad == 0, "%d llm_sample results differ from the op-identical pipeline", sbad);
    printf("  llm_sample: 8 configurations (greedy, temperature, top-p, top-k) x 6 draws identical\n");
    free(logits); free(a); free(b); free(pr);

    /* Edge: a one-token vocabulary, and parse_f32 vs atof. */
    float one = 5.0f;
    LlmSampler s1;
    llm_sampler_init(&s1, 1, 1.0f, 0.9f, 0, 7);
    CHECK(llm_sample(&s1, &one) == 0, "one-token vocabulary samples token 0");
    llm_sampler_free(&s1);
    static const char *nums[] = {"0", "1", "0.9", "0.95", ".5", "1.0", "2.5", "0.123456789012345",
                                 "123456789012345", "007", "0.1", "1.2"};
    int fbad = 0;
    for (size_t i = 0; i < sizeof nums / sizeof nums[0]; i++) {
        float v = -1.0f;
        fbad += llm_parse_f32(nums[i], &v) != 0 || v != (float)atof(nums[i]);
    }
    static const char *badnums[] = {"", ".", "-1", "+1", "1e5", "1.2.3", " 1", "1 ", "abc", "nan", "inf",
                                    "1234567890123456", "0x1"};
    for (size_t i = 0; i < sizeof badnums / sizeof badnums[0]; i++) {
        float v;
        fbad += llm_parse_f32(badnums[i], &v) == 0;
    }
    CHECK(fbad == 0, "%d parse_f32 results wrong (vs atof / expected rejection)", fbad);
}

int main(int argc, char **argv) {
    if (argc != 3) { fprintf(stderr, "usage: %s <tokenizer.bin> <models-dir>\n", argv[0]); return 2; }
    printf("tokenizer\n");
    LlmTok t;
    if (K_load(argv[1], 32000, &t) != LLM_OK) { fprintf(stderr, "cannot load %s\n", argv[1]); return 1; }
    void *ref = ref_tokenizer(argv[1], 32000);
    test_vocab_and_lookup(&t, ref, 32000);
    CHECK(t.space_id == ref_str_lookup(ref, " "), "space token id");
    test_encode(&t, ref);
    test_decode(&t, ref, 32000, "stories");
    ref_free_tokenizer(ref);
    llm_tok_free(&t);
    test_tokenizer_corpus(argv[2]);
    printf("sampler\n");
    test_sampler();
    printf("tokenizer/sampler tests: %d passed, %d failed, %lu ABI-checked calls into assembly\n", g_pass, g_fail, g_abi);
    return g_fail ? 1 : 0;
}
