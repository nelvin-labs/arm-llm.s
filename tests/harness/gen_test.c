/* Milestone 3, review M03-01: generation and seed selection when clock_gettime fails.
 *
 *   gen_test <generated-models-dir>
 *
 * Links the production objects (real sys.o) with -Wl,--wrap=sys_clock_gettime, so every
 * clock read made by generate.s and sampler.s goes through __wrap_sys_clock_gettime
 * below. The wrapper can pass through to the kernel, return fixed times, or fail while
 * leaving the output untouched or filling it with garbage. Before each call the stack
 * below the caller is poisoned, so a read of an unwritten timespec could not go
 * unnoticed. Every call into the assembly goes through abi_call_regs. */
#define _GNU_SOURCE
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#include "llm_api.h"

static int g_pass, g_fail;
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
static void acall(const char *name, const void *fn, const uint64_t x[8]) {
    abi_violations = 0;
    abi_call_regs(fn, x, NOD, g_out);
    CHECK(abi_violations == 0, "%s violated AAPCS64 (mask 0x%llx)", name, (unsigned long long)abi_violations);
}

/* ------------------------------------------------------------- clock stub */

typedef struct { int64_t sec, nsec; } Ts;
enum { REAL, FIXED, FAIL_FIRST, FAIL_SECOND, FAIL_ALL, FAIL_SECOND_GARBAGE };
static int g_mode, g_calls;
static Ts g_fixed[2];
static uint64_t g_last_clk;

extern int64_t __real_sys_clock_gettime(uint64_t clk, Ts *out);
int64_t __wrap_sys_clock_gettime(uint64_t clk, Ts *out);
int64_t __wrap_sys_clock_gettime(uint64_t clk, Ts *out) {
    int n = g_calls++;
    g_last_clk = clk;
    switch (g_mode) {
    case REAL: return __real_sys_clock_gettime(clk, out);
    case FIXED: *out = g_fixed[n < 2 ? n : 1]; return 0;
    case FAIL_FIRST: if (n == 0) return -EIO; *out = g_fixed[1]; return 0;
    case FAIL_SECOND: if (n == 1) return -EIO; *out = g_fixed[0]; return 0;
    case FAIL_ALL: return -EIO;
    case FAIL_SECOND_GARBAGE:
        if (n == 1) { out->sec = -999; out->nsec = 7; return -EINVAL; }
        *out = g_fixed[0];
        return 0;
    }
    return -ENOSYS;
}

/* Fill 64 KiB of stack below this frame with a pattern. */
__attribute__((noinline)) static void poison_stack(void) {
    volatile unsigned char buf[65536];
    for (size_t i = 0; i < sizeof buf; i++) buf[i] = 0xA5;
    __asm__ volatile("" ::"r"(buf) : "memory");
}

/* --------------------------------------------------------- run generation */

static LlmModel g_m;
static LlmState g_s;
static LlmTok g_t;
static LlmSampler g_sp;

typedef struct { uint64_t status; int calls; char out[4096], err[4096]; } Run;

static void slurp(FILE *f, char *dst, size_t cap) {
    fflush(f);
    rewind(f);
    size_t n = fread(dst, 1, cap - 1, f);
    dst[n] = 0;
}

static Run run(int mode, const char *prompt, uint64_t steps) {
    Run r;
    FILE *fo = tmpfile(), *fe = tmpfile();
    fflush(stdout);
    fflush(stderr);
    int so = dup(1), se = dup(2);
    dup2(fileno(fo), 1);
    dup2(fileno(fe), 2);
    g_mode = mode;
    g_calls = 0;
    poison_stack();
    acall("llm_generate", (const void *)llm_generate, XA(P(&g_m), P(&g_s), P(&g_t), P(&g_sp), P(prompt), steps));
    r.status = g_out[0];
    r.calls = g_calls;
    dup2(so, 1);
    dup2(se, 2);
    close(so);
    close(se);
    slurp(fo, r.out, sizeof r.out);
    slurp(fe, r.err, sizeof r.err);
    fclose(fo);
    fclose(fe);
    return r;
}

static const char *WARN5 = "arm-llm: warning: cannot read the monotonic clock (errno=5); tok/s not reported\n";

static void test_generation(void) {
    const char *prompt = "a b ab"; /* the MQA test model's context is 8 */
    uint32_t toks[64];
    uint64_t n = 0;
    CHECK(llm_tok_encode(&g_t, prompt, 1, 0, toks, &n) == LLM_OK && n >= 3 && n <= g_s.ctx,
          "prompt encodes to %llu forced tokens (ctx %llu)", (unsigned long long)n, (unsigned long long)g_s.ctx);
    /* steps = n: every position runs (only the last samples), so pos ends at n. */
    uint64_t steps = n;
    g_fixed[0] = (Ts){10, 0};
    g_fixed[1] = (Ts){12, 0};

    Run real = run(REAL, prompt, steps);
    CHECK(real.status == LLM_OK && real.calls == 2, "real clock: status %llu, %d calls",
          (unsigned long long)real.status, real.calls);
    CHECK(g_last_clk == 1, "generation times with CLOCK_MONOTONIC (got clock %llu)", (unsigned long long)g_last_clk);
    CHECK(strncmp(real.err, "achieved tok/s: ", 16) == 0, "real clock reports a rate: '%s'", real.err);
    CHECK(real.out[0] != 0, "generation wrote text");

    Run fx = run(FIXED, prompt, steps);
    char want[64];
    snprintf(want, sizeof want, "achieved tok/s: %.6f\n", (double)(steps - 1) / 2.0);
    CHECK(fx.status == LLM_OK && fx.calls == 2 && strcmp(fx.err, want) == 0,
          "fixed 2 s clock: status %llu, %d calls, stderr '%s', want '%s'", (unsigned long long)fx.status, fx.calls,
          fx.err, want);
    CHECK(strcmp(fx.out, real.out) == 0, "stdout does not depend on the clock");

    static const struct { int mode, calls; const char *err, *label; } fails[] = {
        {FAIL_FIRST, 1, NULL, "start read fails (not retried)"},
        {FAIL_SECOND, 2, NULL, "end read fails"},
        {FAIL_ALL, 1, NULL, "every read fails"},
        {FAIL_SECOND_GARBAGE, 2, "arm-llm: warning: cannot read the monotonic clock (errno=22); tok/s not reported\n",
         "end read fails after writing garbage"},
    };
    for (size_t i = 0; i < sizeof fails / sizeof fails[0]; i++) {
        Run f = run(fails[i].mode, prompt, steps);
        const char *we = fails[i].err ? fails[i].err : WARN5;
        CHECK(f.status == LLM_OK, "%s: status %llu", fails[i].label, (unsigned long long)f.status);
        CHECK(f.calls == fails[i].calls, "%s: %d clock calls, want %d", fails[i].label, f.calls, fails[i].calls);
        CHECK(strcmp(f.err, we) == 0, "%s: stderr '%s', want '%s'", fails[i].label, f.err, we);
        CHECK(strcmp(f.out, real.out) == 0, "%s: stdout differs from the healthy run", fails[i].label);
    }

    /* One position: no rate either way, and nothing to warn about. */
    Run one = run(FAIL_ALL, prompt, 1);
    CHECK(one.status == LLM_OK && one.err[0] == 0, "steps 1 with a failing clock: status %llu, stderr '%s'",
          (unsigned long long)one.status, one.err);
    Run one_ok = run(FIXED, prompt, 1);
    CHECK(one_ok.status == LLM_OK && one_ok.err[0] == 0 && strcmp(one.out, one_ok.out) == 0,
          "steps 1: no tok/s line, same text");

    /* Functional stability only: 50 failing runs later, the output is unchanged. This
     * compares output; it does not measure mappings (review M03-04). Arena release is
     * shown by Codex's ownership probe; committed map/unmap counters are planned for
     * Milestone 4. */
    for (int i = 0; i < 50; i++) (void)run(i % 2 ? FAIL_FIRST : FAIL_SECOND, prompt, steps);
    Run again = run(FIXED, prompt, steps);
    CHECK(strcmp(again.out, real.out) == 0 && strcmp(again.err, want) == 0, "50 failing runs later, still identical");
    printf("  generation: real, fixed, 4 clock-failure modes, steps 1, 50 repeats: %d checks so far\n", g_pass);
}

static void test_seed(void) {
    static const struct { int mode; Ts t; uint64_t want_status, want_seed, want_errno; const char *label; } c[] = {
        {FIXED, {0x100000007ll, 0}, LLM_OK, 7, 0, "seconds truncated to 32 bits"},
        {FIXED, {0, 0}, LLM_OK, 1, 0, "0 seconds -> seed 1"},
        {FIXED, {0x100000000ll, 5}, LLM_OK, 1, 0, "2^32 seconds -> (unsigned) 0 -> 1"},
        {FAIL_ALL, {0, 0}, LLM_E_CLOCK, 0xDEADull, 5, "clock failure"},
        {FAIL_FIRST, {0, 0}, LLM_E_CLOCK, 0xDEADull, 5, "clock failure, no retry"},
    };
    for (size_t i = 0; i < sizeof c / sizeof c[0]; i++) {
        uint64_t seed = 0xDEADull;
        g_mode = c[i].mode;
        g_calls = 0;
        g_fixed[0] = g_fixed[1] = c[i].t;
        llm_last_errno = 0;
        poison_stack();
        acall("llm_clock_seed", (const void *)llm_clock_seed, XA(P(&seed)));
        CHECK(g_out[0] == c[i].want_status && seed == c[i].want_seed && g_calls == 1,
              "seed, %s: status %llu seed %llu calls %d", c[i].label, (unsigned long long)g_out[0],
              (unsigned long long)seed, g_calls);
        CHECK(g_last_clk == 0, "seed uses CLOCK_REALTIME");
        if (c[i].want_status != LLM_OK)
            CHECK(llm_last_errno == c[i].want_errno, "seed, %s: errno %llu", c[i].label,
                  (unsigned long long)llm_last_errno);
    }
    uint64_t seed = 0;
    g_mode = REAL;
    uint32_t before = (uint32_t)time(NULL);
    acall("llm_clock_seed", (const void *)llm_clock_seed, XA(P(&seed)));
    uint32_t after = (uint32_t)time(NULL);
    CHECK(g_out[0] == LLM_OK && seed >= before && seed <= after, "real clock seed %llu in [%u, %u]",
          (unsigned long long)seed, before, after);
    printf("  seed: 3 fixed times, 2 failures, real clock\n");
}

int main(int argc, char **argv) {
    if (argc != 2) { fprintf(stderr, "usage: %s <models-dir>\n", argv[0]); return 2; }
    char mp[4096], tp[4096];
    snprintf(mp, sizeof mp, "%s/valid_mqa_shared.bin", argv[1]);
    snprintf(tp, sizeof tp, "%s/tok_mqa20.bin", argv[1]);
    if (llm_model_open(mp, &g_m) || llm_state_alloc(&g_m, g_m.seq_len, &g_s) ||
        llm_tok_load(tp, g_m.vocab_size, &g_t) || llm_sampler_init(&g_sp, g_m.vocab_size, 0.0f, 0.9f, 0, 1)) {
        fprintf(stderr, "cannot set up %s / %s\n", mp, tp);
        return 1;
    }
    printf("generation clock handling\n");
    test_generation();
    test_seed();
    llm_sampler_free(&g_sp);
    llm_tok_free(&g_t);
    llm_state_free(&g_s);
    llm_model_close(&g_m);
    printf("generation/clock tests: %d passed, %d failed\n", g_pass, g_fail);
    return g_fail ? 1 : 0;
}
