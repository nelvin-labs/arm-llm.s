/* Milestone 1 unit and differential tests (dev-only; never linked into production).
 *
 * Links the production assembly objects and the pinned llama2.c run.c, and runs under
 * qemu-aarch64 -cpu cortex-a53:
 *   test_harness <stories15M.bin> <generated-models-dir>
 *
 * Every call into the assembly goes through abi_call(), so AAPCS64 preservation of
 * x19-x28, d8-d15, sp and x29 is checked on every call, not on a sample. */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

#include "llm_api.h"

#define main llama2c_main
#include <run.c> /* found via -isystem: the pinned reference, warnings suppressed */
#undef main

extern void abi_bad_clobber_x23(void);
extern void abi_bad_clobber_d12(void);

static int g_pass, g_fail;
static unsigned long g_abi_calls;

#define CHECK(cond, ...)                                                    \
    do {                                                                    \
        if (cond) {                                                         \
            g_pass++;                                                       \
        } else {                                                            \
            g_fail++;                                                       \
            fprintf(stderr, "FAIL %s:%d: ", __FILE__, __LINE__);            \
            fprintf(stderr, __VA_ARGS__);                                   \
            fputc('\n', stderr);                                            \
        }                                                                   \
    } while (0)

#define CHECK_EQ(got, want, what)                                           \
    do {                                                                    \
        unsigned long long g_ = (unsigned long long)(got);                  \
        unsigned long long w_ = (unsigned long long)(want);                 \
        CHECK(g_ == w_, "%s: got %llu (0x%llx), want %llu (0x%llx)", what,  \
              g_, g_, w_, w_);                                              \
    } while (0)

#define U(x) ((uint64_t)(uintptr_t)(x))
#define ACALL(fn, a0, a1, a2) abi_checked((const void *)(fn), U(a0), U(a1), U(a2), #fn, __LINE__)

static LlmPair abi_checked(const void *fn, uint64_t a0, uint64_t a1, uint64_t a2,
                           const char *name, int line) {
    abi_violations = 0;
    LlmPair r = abi_call(fn, a0, a1, a2);
    g_abi_calls++;
    if (abi_violations) {
        g_fail++;
        fprintf(stderr, "FAIL line %d: %s violated AAPCS64 (clobber mask 0x%llx)\n", line,
                name, (unsigned long long)abi_violations);
    }
    return r;
}

static const char *status_name(uint64_t s) {
    static const char *names[] = {"OK", "OPEN", "FSTAT", "NOT_REGULAR", "TOO_SMALL",
                                  "FORMAT", "BAD_VALUE", "HEADS", "KV_HEADS", "HEAD_ODD",
                                  "OVERFLOW", "TRUNCATED", "TRAILING", "MMAP", "CTX", "NOMEM",
                                  "TOKEN", "POS"};
    return s < LLM_E_COUNT ? names[s] : "?";
}

#define CHECK_STATUS(got, want, what)                                       \
    CHECK((got) == (uint64_t)(want), "%s: got %s, want %s", what,           \
          status_name(got), status_name(want))

/* ------------------------------------------------------------------ helpers */

/* Checkpoint size implied by a header, computed independently in 128-bit arithmetic
 * following run.c memory_map_weights. Returns 0 if it does not fit in 64 bits. */
static int oracle_size(const int32_t c[7], uint64_t *out) {
    __int128 dim = c[0], hid = c[1], L = c[2], H = c[3], KV = c[4], S = c[6];
    __int128 v = c[5] < 0 ? -(__int128)c[5] : c[5];
    if (H <= 0) return 0; /* callers may probe invalid headers; never divide by zero */
    __int128 head = dim / H, kvd = KV * head;
    __int128 n = v * dim + L * dim + L * dim * dim + 2 * L * dim * kvd + L * dim * dim +
                 L * dim + 3 * L * dim * hid + dim + 2 * ((S * head) / 2);
    if (c[5] < 0) n += v * dim;
    __int128 bytes = 28 + 4 * n;
    if (bytes > (__int128)UINT64_MAX) return 0;
    *out = (uint64_t)bytes;
    return 1;
}

static void put_header(uint8_t *buf, const int32_t c[7]) { memcpy(buf, c, 28); }

static int count_lines(const char *path) {
    static char buf[1 << 20];
    int fd = open(path, O_RDONLY | O_CLOEXEC), lines = 0;
    if (fd < 0) return -1;
    ssize_t n;
    while ((n = read(fd, buf, sizeof buf)) > 0)
        for (ssize_t i = 0; i < n; i++) lines += buf[i] == '\n';
    close(fd);
    return lines;
}

static int lowest_free_fd(void) {
    int fd = open("/dev/null", O_RDONLY | O_CLOEXEC);
    if (fd >= 0) close(fd);
    return fd;
}

/* Returns the permission string of the mapping that starts at addr, or "" if none. */
static const char *mapping_perms(const void *addr) {
    static char perms[8];
    unsigned long start, end;
    char line[512];
    FILE *f = fopen("/proc/self/maps", "r");
    perms[0] = 0;
    if (!f) return perms;
    while (fgets(line, sizeof line, f))
        if (sscanf(line, "%lx-%lx %7s", &start, &end, perms) == 3 && start == (unsigned long)addr)
            break;
        else
            perms[0] = 0;
    fclose(f);
    return perms;
}

/* Failure contract: after a failed open every field is 0 except the two diagnostic
 * sizes; after a failed state_alloc the whole struct is 0. */
static int model_cleared(const LlmModel *m) {
    LlmModel c = *m, z;
    memset(&z, 0, sizeof z);
    c.file_size = c.expected_size = 0;
    return memcmp(&c, &z, sizeof c) == 0;
}
static int state_cleared(const LlmState *s) {
    static const LlmState z;
    return memcmp(s, &z, sizeof z) == 0;
}

/* ------------------------------------------------------------------ tests */

static void test_layout(void) {
    CHECK_EQ(llm_model_struct_bytes, sizeof(LlmModel), "asm MODEL_BYTES vs C");
    CHECK_EQ(llm_state_struct_bytes, sizeof(LlmState), "asm STATE_BYTES vs C");
}

static void test_abi_probe_detects_violations(void) {
    abi_violations = 0;
    abi_call((const void *)abi_bad_clobber_x23, 0, 0, 0);
    CHECK_EQ(abi_violations, 1u << 4, "probe flags x23 clobber");
    abi_violations = 0;
    abi_call((const void *)abi_bad_clobber_d12, 0, 0, 0);
    CHECK_EQ(abi_violations, 1u << 14, "probe flags d12 clobber");
    abi_violations = 0;
}

static void test_arith(void) {
    static const struct { uint64_t a, b, r, of; } mul[] = {
        {0, UINT64_MAX, 0, 0}, {3, 5, 15, 0}, {UINT64_MAX, 1, UINT64_MAX, 0},
        {UINT64_MAX, 2, UINT64_MAX - 1, 1}, {1ull << 32, 1ull << 32, 0, 1},
        {1ull << 32, (1ull << 32) - 1, (1ull << 32) * ((1ull << 32) - 1), 0},
    };
    for (size_t i = 0; i < sizeof mul / sizeof mul[0]; i++) {
        LlmPair r = ACALL(llm_ck_mul, mul[i].a, mul[i].b, 0);
        CHECK_EQ(r.flag, mul[i].of, "ck_mul overflow flag");
        if (!mul[i].of) CHECK_EQ(r.value, mul[i].r, "ck_mul value");
    }
    static const struct { uint64_t a, b, r, of; } add[] = {
        {1, 2, 3, 0}, {UINT64_MAX, 0, UINT64_MAX, 0}, {UINT64_MAX, 1, 0, 1},
        {1ull << 63, 1ull << 63, 0, 1},
    };
    for (size_t i = 0; i < sizeof add / sizeof add[0]; i++) {
        LlmPair r = ACALL(llm_ck_add, add[i].a, add[i].b, 0);
        CHECK_EQ(r.flag, add[i].of, "ck_add overflow flag");
        if (!add[i].of) CHECK_EQ(r.value, add[i].r, "ck_add value");
    }
    static const struct { uint64_t v, al, r, of; } al[] = {
        {0, 64, 0, 0}, {1, 64, 64, 0}, {64, 64, 64, 0}, {65, 64, 128, 0}, {5, 1, 5, 0},
        {UINT64_MAX - 63, 64, UINT64_MAX - 63, 0}, {UINT64_MAX - 62, 64, 0, 1},
    };
    for (size_t i = 0; i < sizeof al / sizeof al[0]; i++) {
        LlmPair r = ACALL(llm_align_up, al[i].v, al[i].al, 0);
        CHECK_EQ(r.flag, al[i].of, "align_up overflow flag");
        if (!al[i].of) CHECK_EQ(r.value, al[i].r, "align_up value");
    }
}

static void test_strings(void) {
    static const struct { const char *s; uint64_t v; int bad; } pu[] = {
        {"0", 0, 0}, {"42", 42, 0}, {"007", 7, 0}, {"18446744073709551615", UINT64_MAX, 0},
        {"18446744073709551616", 0, 1}, {"99999999999999999999", 0, 1}, {"", 0, 1},
        {"-1", 0, 1}, {"+1", 0, 1}, {" 1", 0, 1}, {"1 ", 0, 1}, {"12a", 0, 1}, {"a", 0, 1},
        {"1/", 0, 1}, {"1:", 0, 1},
    };
    for (size_t i = 0; i < sizeof pu / sizeof pu[0]; i++) {
        LlmPair r = ACALL(llm_parse_u64, pu[i].s, 0, 0);
        CHECK(r.flag == (uint64_t)pu[i].bad, "parse_u64(\"%s\") flag %llu", pu[i].s,
              (unsigned long long)r.flag);
        if (!pu[i].bad) CHECK_EQ(r.value, pu[i].v, pu[i].s);
    }
    CHECK_EQ(ACALL(llm_strlen, "", 0, 0).value, 0, "strlen empty");
    CHECK_EQ(ACALL(llm_strlen, "abc", 0, 0).value, 3, "strlen abc");
    static const struct { const char *a, *b; uint64_t eq; } se[] = {
        {"", "", 1}, {"a", "", 0}, {"", "a", 0}, {"abc", "abc", 1}, {"abc", "abd", 0},
        {"ab", "abc", 0}, {"abc", "ab", 0}, {"-c", "-c", 1}, {"-c", "-cc", 0},
    };
    for (size_t i = 0; i < sizeof se / sizeof se[0]; i++)
        CHECK(ACALL(llm_streq, se[i].a, se[i].b, 0).value == se[i].eq, "streq(\"%s\",\"%s\")",
              se[i].a, se[i].b);
}

static void test_io(void) {
    int p[2];
    /* Larger than the default 64 KiB pipe, so the partial-write test works even if
     * F_SETPIPE_SZ is unavailable. */
    static uint8_t out[1 << 18], in[1 << 18];
    for (size_t i = 0; i < sizeof out; i++) out[i] = (uint8_t)(i * 31 + 7);

    if (pipe2(p, O_CLOEXEC) == 0) {
        CHECK_EQ(ACALL(llm_write_all, p[1], out, 1000).value, 0, "write_all 1000 bytes");
        CHECK(read(p[0], in, sizeof in) == 1000 && memcmp(in, out, 1000) == 0,
              "write_all bytes arrive intact");
        CHECK_EQ(ACALL(llm_write_all, p[1], out, 0).value, 0, "write_all len 0");

        static const uint64_t vals[] = {0, 9, 10, 1234567890, UINT64_MAX};
        for (size_t i = 0; i < sizeof vals / sizeof vals[0]; i++) {
            char want[32];
            snprintf(want, sizeof want, "%llu", (unsigned long long)vals[i]);
            CHECK_EQ(ACALL(llm_put_u64, p[1], vals[i], 0).value, 0, "put_u64 status");
            ssize_t n = read(p[0], in, sizeof in);
            CHECK(n == (ssize_t)strlen(want) && memcmp(in, want, (size_t)n) == 0,
                  "put_u64(%s) wrote '%.*s'", want, (int)(n > 0 ? n : 0), (char *)in);
        }
        CHECK_EQ(ACALL(llm_puts, p[1], "hello", 0).value, 0, "puts status");
        CHECK(read(p[0], in, sizeof in) == 5 && memcmp(in, "hello", 5) == 0, "puts bytes");
        close(p[0]);
        close(p[1]);
    } else {
        CHECK(0, "pipe2 failed: %s", strerror(errno));
    }

    CHECK_EQ(ACALL(llm_write_all, -1, out, 10).value, (uint64_t)-EBADF, "write_all bad fd");

    /* Partial-write accounting on a full non-blocking pipe. The kernel accepts only the
     * pipe's capacity, then returns EAGAIN. Since Milestone 4, write_all waits for the
     * pipe to drain and resumes, and before that it returned -EAGAIN. A child reads
     * after a delay. Every byte must arrive exactly once and in order. */
    if (pipe2(p, O_CLOEXEC | O_NONBLOCK) == 0) {
        fcntl(p[1], F_SETPIPE_SZ, 4096);
        int cap = fcntl(p[1], F_GETPIPE_SZ);
        if (cap > 0 && (size_t)cap < sizeof out) {
            fflush(stdout);
            pid_t pid = fork();
            if (pid == 0) {
                close(p[1]);
                usleep(200000);
                fcntl(p[0], F_SETFL, fcntl(p[0], F_GETFL) & ~O_NONBLOCK);
                ssize_t got = 0, n;
                while ((n = read(p[0], in + got, sizeof in - (size_t)got)) > 0) got += n;
                _exit(got == (ssize_t)sizeof out && memcmp(in, out, sizeof out) == 0 ? 0 : 1);
            }
            close(p[0]);
            CHECK_EQ(ACALL(llm_write_all, p[1], out, sizeof out).value, 0,
                     "write_all on a full non-blocking pipe waits and completes");
            close(p[1]);
            int status = 0;
            waitpid(pid, &status, 0);
            CHECK(WIFEXITED(status) && WEXITSTATUS(status) == 0,
                  "all %zu bytes delivered in order through a %d-byte non-blocking pipe", sizeof out, cap);
        } else {
            CHECK(0, "could not size a non-blocking pipe (F_GETPIPE_SZ=%d)", cap);
            close(p[0]);
        }
        if (cap <= 0 || (size_t)cap >= sizeof out) close(p[1]);
    }
}

typedef struct {
    const char *name;
    int32_t c[7];
    int mode; /* 0 exact oracle size, 1 oracle + delta, 2 fixed size = delta */
    int64_t delta;
    uint64_t want;
} HdrCase;

static void test_header_validation(void) {
    const int32_t IMIN = INT32_MIN;
    static HdrCase cases[] = {
        {"stories15M", {288, 768, 6, 6, 6, 32000, 256}, 0, 0, LLM_OK},
        {"gqa", {64, 96, 2, 8, 2, 50, 16}, 0, 0, LLM_OK},
        {"mqa unshared", {32, 48, 1, 4, 1, -20, 8}, 0, 0, LLM_OK},
        {"minimal", {2, 1, 1, 1, 1, 1, 1}, 0, 0, LLM_OK},
        {"odd seq_len", {48, 64, 2, 6, 3, -7, 5}, 0, 0, LLM_OK},
        {"near 2^63 bytes, no overflow", {1 << 30, 1, 1, 1 << 29, 1, 1, 1}, 0, 0, LLM_OK},
        {"size 0", {288, 768, 6, 6, 6, 32000, 256}, 2, 0, LLM_E_TOO_SMALL},
        {"size 27", {288, 768, 6, 6, 6, 32000, 256}, 2, 27, LLM_E_TOO_SMALL},
        {"size 28", {64, 96, 2, 8, 2, 50, 16}, 2, 28, LLM_E_TRUNCATED},
        {"ak42 magic", {0x616b3432, 1, 1, 1, 1, 1, 1}, 2, 256, LLM_E_FORMAT},
        {"dim 0", {0, 96, 2, 8, 2, 50, 16}, 2, 1000, LLM_E_BAD_VALUE},
        {"dim -1", {-1, 96, 2, 8, 2, 50, 16}, 2, 1000, LLM_E_BAD_VALUE},
        {"dim INT32_MIN", {0, 96, 2, 8, 2, 50, 16}, 2, 1000, LLM_E_BAD_VALUE},
        {"hidden 0", {64, 0, 2, 8, 2, 50, 16}, 2, 1000, LLM_E_BAD_VALUE},
        {"hidden -7", {64, -7, 2, 8, 2, 50, 16}, 2, 1000, LLM_E_BAD_VALUE},
        {"layers 0", {64, 96, 0, 8, 2, 50, 16}, 2, 1000, LLM_E_BAD_VALUE},
        {"layers -5", {64, 96, -5, 8, 2, 50, 16}, 2, 1000, LLM_E_BAD_VALUE},
        {"heads 0", {64, 96, 2, 0, 2, 50, 16}, 2, 1000, LLM_E_BAD_VALUE},
        {"kv_heads 0", {64, 96, 2, 8, 0, 50, 16}, 2, 1000, LLM_E_BAD_VALUE},
        {"seq_len 0", {64, 96, 2, 8, 2, 50, 0}, 2, 1000, LLM_E_BAD_VALUE},
        {"seq_len -1", {64, 96, 2, 8, 2, 50, -1}, 2, 1000, LLM_E_BAD_VALUE},
        {"vocab 0", {64, 96, 2, 8, 2, 0, 16}, 2, 1000, LLM_E_BAD_VALUE},
        {"vocab INT32_MIN", {64, 96, 2, 8, 2, 0, 16}, 2, 1000, LLM_E_BAD_VALUE},
        {"dim % heads", {10, 96, 2, 3, 3, 50, 16}, 2, 1000, LLM_E_HEADS},
        {"kv_heads > heads", {64, 96, 2, 2, 4, 50, 16}, 2, 1000, LLM_E_KV_HEADS},
        {"heads % kv_heads", {24, 96, 2, 6, 4, 50, 16}, 2, 1000, LLM_E_KV_HEADS},
        {"head_size 3", {12, 96, 2, 4, 4, 50, 16}, 2, 1000, LLM_E_HEAD_ODD},
        {"head_size 1", {6, 96, 2, 6, 6, 50, 16}, 2, 1000, LLM_E_HEAD_ODD},
        {"mul overflow", {1 << 30, 1, 1 << 30, 1, 1, 1, 1}, 2, 1000, LLM_E_OVERFLOW},
        {"add overflow", {1 << 20, 1 << 21, 1 << 20, 1 << 19, 1 << 19, 1, 1}, 2, 1000,
         LLM_E_OVERFLOW},
        {"all INT32_MAX", {INT32_MAX, INT32_MAX, INT32_MAX, 1, 1, INT32_MAX, INT32_MAX}, 2, 1000,
         LLM_E_HEAD_ODD},
        {"truncated by 1", {64, 96, 2, 8, 2, 50, 16}, 1, -1, LLM_E_TRUNCATED},
        {"truncated by 4", {64, 96, 2, 8, 2, 50, 16}, 1, -4, LLM_E_TRUNCATED},
        {"trailing 1", {64, 96, 2, 8, 2, 50, 16}, 1, 1, LLM_E_TRAILING},
        {"trailing 4", {64, 96, 2, 8, 2, 50, 16}, 1, 4, LLM_E_TRAILING},
        {"unshared missing wcls", {64, 96, 2, 8, 2, -50, 16}, 1, -(50 * 64 * 4), LLM_E_TRUNCATED},
        {"shared with extra wcls", {64, 96, 2, 8, 2, 50, 16}, 1, 50 * 64 * 4, LLM_E_TRAILING},
    };
    for (size_t i = 0; i < sizeof cases / sizeof cases[0]; i++) {
        HdrCase *hc = &cases[i];
        if (strcmp(hc->name, "dim INT32_MIN") == 0) hc->c[0] = IMIN;
        if (strcmp(hc->name, "vocab INT32_MIN") == 0) hc->c[5] = IMIN;
        uint64_t size = 0;
        if (hc->mode == 2) {
            size = (uint64_t)hc->delta;
        } else {
            CHECK(oracle_size(hc->c, &size), "%s: oracle overflow", hc->name);
            if (hc->mode == 1) size += (uint64_t)hc->delta;
        }
        uint8_t hdr[28];
        put_header(hdr, hc->c);
        LlmModel m;
        memset(&m, 0xa5, sizeof m);
        uint64_t st = ACALL(llm_model_parse, hdr, size, &m).value;
        char what[96];
        snprintf(what, sizeof what, "parse '%s'", hc->name);
        CHECK_STATUS(st, hc->want, what);
        CHECK(m.map_base == hdr && m.file_size == size, "%s: base/size recorded", hc->name);
        if (hc->want == LLM_OK || hc->want == LLM_E_TRUNCATED || hc->want == LLM_E_TRAILING) {
            if (hc->mode != 2 || hc->want == LLM_OK) {
                uint64_t exact = 0;
                oracle_size(hc->c, &exact);
                CHECK_EQ(m.expected_size, exact, "expected_size");
            }
        }
        if (hc->want == LLM_OK) {
            CHECK_EQ(m.dim, hc->c[0], "dim");
            CHECK_EQ(m.vocab_size, hc->c[5] < 0 ? -(int64_t)hc->c[5] : hc->c[5], "vocab");
            CHECK_EQ(m.shared, hc->c[5] > 0, "shared flag");
            CHECK_EQ(m.head_size, hc->c[0] / hc->c[3], "head_size");
            CHECK_EQ(m.kv_dim, (uint64_t)hc->c[4] * (uint64_t)(hc->c[0] / hc->c[3]), "kv_dim");
        }
    }

    /* The size check must come before any dereference: a NULL base with a size too
     * small for a header must be rejected without touching memory. */
    LlmModel m;
    CHECK_STATUS(ACALL(llm_model_parse, NULL, 27, &m).value, LLM_E_TOO_SMALL, "parse(NULL, 27)");
    CHECK_STATUS(ACALL(llm_model_parse, NULL, 0, &m).value, LLM_E_TOO_SMALL, "parse(NULL, 0)");
}

/* Independent validator written from the format definition (ARCHITECTURE.md), not from
 * the assembly: the same checks in the same order, with sizes in 128-bit arithmetic. */
static uint64_t oracle_status(const int32_t c[7], uint64_t size, uint64_t *expected) {
    *expected = 0;
    if (size < 28) return LLM_E_TOO_SMALL;
    if ((uint32_t)c[0] == 0x616b3432u) return LLM_E_FORMAT;
    static const int pos_fields[] = {0, 1, 2, 3, 4, 6};
    for (size_t i = 0; i < 6; i++)
        if (c[pos_fields[i]] <= 0) return LLM_E_BAD_VALUE;
    if (c[5] == 0 || c[5] == INT32_MIN) return LLM_E_BAD_VALUE;
    if (c[0] % c[3]) return LLM_E_HEADS;
    if (c[4] > c[3] || c[3] % c[4]) return LLM_E_KV_HEADS;
    if ((c[0] / c[3]) & 1) return LLM_E_HEAD_ODD;
    uint64_t exact;
    if (!oracle_size(c, &exact)) return LLM_E_OVERFLOW;
    *expected = exact;
    return size < exact ? LLM_E_TRUNCATED : size > exact ? LLM_E_TRAILING : LLM_OK;
}

static uint64_t rng_state = 0x9e3779b97f4a7c15ull;
static uint64_t rng(void) {
    rng_state ^= rng_state << 13;
    rng_state ^= rng_state >> 7;
    rng_state ^= rng_state << 17;
    return rng_state;
}

static int32_t boundary_i32(void) {
    switch (rng() % 10) {
    case 0: { static const int32_t b[] = {0, 1, 2, -1, INT32_MIN, INT32_MAX, INT32_MAX - 1,
                                          INT32_MIN + 1, 0x616b3432};
              return b[rng() % (sizeof b / sizeof b[0])]; }
    case 1: case 2: return (int32_t)(1u << (rng() % 31));
    case 3: return (int32_t)rng();
    default: return (int32_t)(1 + rng() % 64);
    }
}

static int oracle_mismatches;
static void oracle_case(const int32_t c[7], uint64_t size, const char *label) {
    uint8_t hdr[28];
    LlmModel m;
    uint64_t exp;
    put_header(hdr, c);
    uint64_t want = oracle_status(c, size, &exp);
    uint64_t got = ACALL(llm_model_parse, hdr, size, &m).value;
    int bad = got != want;
    if (!bad && (want == LLM_OK || want == LLM_E_TRUNCATED || want == LLM_E_TRAILING))
        bad = m.expected_size != exp;
    if (bad && oracle_mismatches++ < 10)
        fprintf(stderr, "ORACLE MISMATCH (%s): {%d,%d,%d,%d,%d,%d,%d} size %llu: asm %s, oracle %s"
                " (expected_size asm %llu oracle %llu)\n", label, c[0], c[1], c[2], c[3], c[4],
                c[5], c[6], (unsigned long long)size, status_name(got), status_name(want),
                (unsigned long long)m.expected_size, (unsigned long long)exp);
}

static void test_header_oracle(void) {
    const int32_t base[7] = {64, 96, 2, 8, 2, 50, 16};
    const int32_t vals[] = {0, -1, INT32_MIN, INT32_MAX, 1, 2};
    uint64_t exact = 0;
    oracle_size(base, &exact);

    /* Each field at each boundary value, with exact, short, long and huge claimed sizes. */
    for (int f = 0; f < 7; f++)
        for (size_t v = 0; v < sizeof vals / sizeof vals[0]; v++) {
            int32_t c[7];
            memcpy(c, base, sizeof c);
            c[f] = vals[v];
            uint64_t e = exact, sizes[] = {0, 27, 28, 1000, UINT64_MAX};
            if (oracle_size(c, &e)) { sizes[0] = e; sizes[1] = e - 1; sizes[2] = e + 1; }
            for (size_t s = 0; s < sizeof sizes / sizeof sizes[0]; s++) oracle_case(c, sizes[s], "field matrix");
        }

    /* Truncated one byte short of every tensor end, and exactly at it, for unshared and
     * shared layouts; plus every size from 0 to 27. */
    const int32_t layouts[2][7] = {{64, 96, 2, 8, 2, -50, 16}, {32, 48, 1, 4, 1, 20, 8}};
    for (int l = 0; l < 2; l++) {
        const int32_t *c = layouts[l];
        uint64_t d = (uint64_t)c[0], h = (uint64_t)c[1], L = (uint64_t)c[2],
                 v = (uint64_t)(c[5] < 0 ? -c[5] : c[5]), hs = d / (uint64_t)c[3],
                 kvd = (uint64_t)c[4] * hs, S = (uint64_t)c[6];
        uint64_t counts[] = {v * d, L * d, L * d * d, L * d * kvd, L * d * kvd, L * d * d, L * d,
                             L * d * h, L * h * d, L * d * h, d, S * hs / 2, S * hs / 2,
                             c[5] < 0 ? v * d : 0};
        uint64_t end = 28;
        for (size_t k = 0; k < sizeof counts / sizeof counts[0]; k++) {
            if (!counts[k]) continue;
            end += counts[k] * 4;
            oracle_case(c, end - 1, "tensor end - 1");
            oracle_case(c, end, "tensor end");
        }
        uint64_t total;
        oracle_size(c, &total);
        CHECK_EQ(end, total, "tensor ends sum to the oracle size");
        for (uint64_t s = 0; s < 28; s++) oracle_case(c, s, "short size");
    }

    /* Seeded random headers biased toward boundaries, plus structurally valid ones. */
    for (int i = 0; i < 200000; i++) {
        int32_t c[7];
        if (i % 3 == 0) {
            int32_t heads = (int32_t)(1 + rng() % 16), head = (int32_t)(2 * (1 + rng() % 32));
            int32_t kvdiv[] = {1, 2, 4, 8, 16};
            int32_t kv = heads;
            for (int t = 0; t < 4; t++) {
                int32_t k = kvdiv[rng() % 5];
                if (heads % k == 0) { kv = heads / k; break; }
            }
            c[0] = heads * head; c[1] = (int32_t)(1 + rng() % 512); c[2] = (int32_t)(1 + rng() % 8);
            c[3] = heads; c[4] = kv; c[5] = (int32_t)(1 + rng() % 4096) * (rng() & 1 ? 1 : -1);
            c[6] = (int32_t)(1 + rng() % 512);
        } else {
            for (int f = 0; f < 7; f++) c[f] = rng() % 4 ? boundary_i32() : base[f];
        }
        uint64_t e = 0, size;
        int has = oracle_size(c, &e) && c[3] > 0 && c[0] > 0;
        switch (rng() % 6) {
        case 0: size = has ? e : 1000; break;
        case 1: size = has ? e - 1 : 27; break;
        case 2: size = has ? e + 4 : UINT64_MAX; break;
        case 3: size = rng() % 64; break;
        case 4: size = rng(); break;
        default: size = rng() % (1ull << 40); break;
        }
        oracle_case(c, size, "fuzz");
    }
    CHECK(oracle_mismatches == 0, "%d header cases disagree with the independent oracle",
          oracle_mismatches);

    /* A header that ends at a PROT_NONE guard page: for every claimed size up to 28, the
     * parser must read nothing beyond the bytes it was told exist. */
    long pg = sysconf(_SC_PAGESIZE);
    uint8_t *g = mmap(NULL, 2 * (size_t)pg, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (g != MAP_FAILED && mprotect(g + pg, (size_t)pg, PROT_NONE) == 0) {
        uint8_t hdr[28];
        put_header(hdr, base);
        for (uint64_t n = 0; n <= 28; n++) {
            uint8_t *h = g + pg - n;
            memcpy(h, hdr, n);
            LlmModel m;
            uint64_t st = ACALL(llm_model_parse, h, n, &m).value;
            CHECK_STATUS(st, n < 28 ? LLM_E_TOO_SMALL : LLM_E_TRUNCATED, "guard-page header");
        }
        munmap(g, 2 * (size_t)pg);
    } else {
        CHECK(0, "guard page setup failed");
    }
}

/* Tensor pointers from the asm parser vs run.c memory_map_weights on the same buffer. */
static void test_offsets_vs_reference(void) {
    static const int32_t cfgs[][7] = {
        {288, 768, 6, 6, 6, 32000, 256}, {64, 96, 2, 8, 2, 50, 16}, {32, 48, 1, 4, 1, -20, 8},
        {2, 1, 1, 1, 1, 1, 1},           {64, 96, 3, 8, 4, -50, 16}, {48, 64, 2, 6, 3, -7, 5},
    };
    for (size_t i = 0; i < sizeof cfgs / sizeof cfgs[0]; i++) {
        const int32_t *c = cfgs[i];
        uint64_t size;
        if (!oracle_size(c, &size)) { CHECK(0, "oracle"); continue; }
        uint8_t *buf = calloc(1, size);
        if (!buf) { CHECK(0, "calloc %llu", (unsigned long long)size); continue; }
        put_header(buf, c);
        LlmModel m;
        CHECK_STATUS(ACALL(llm_model_parse, buf, size, &m).value, LLM_OK, "parse valid config");
        Config cfg = {c[0], c[1], c[2], c[3], c[4], abs(c[5]), c[6]};
        TransformerWeights w;
        memory_map_weights(&w, &cfg, (float *)(buf + 28), c[5] > 0);
        const struct { const char *n; const float *a, *r; } t[] = {
            {"token_embedding", m.tok_emb, w.token_embedding_table},
            {"rms_att", m.rms_att, w.rms_att_weight}, {"wq", m.wq, w.wq}, {"wk", m.wk, w.wk},
            {"wv", m.wv, w.wv}, {"wo", m.wo, w.wo}, {"rms_ffn", m.rms_ffn, w.rms_ffn_weight},
            {"w1", m.w1, w.w1}, {"w2", m.w2, w.w2}, {"w3", m.w3, w.w3},
            {"rms_final", m.rms_final, w.rms_final_weight}, {"wcls", m.wcls, w.wcls},
        };
        for (size_t k = 0; k < sizeof t / sizeof t[0]; k++)
            CHECK(t[k].a == t[k].r, "config %zu tensor %s: asm offset %td, run.c offset %td", i,
                  t[k].n, (const uint8_t *)t[k].a - buf, (const uint8_t *)t[k].r - buf);
        free(buf);
    }
}

static void compare_with_reference(const char *path) {
    LlmModel m;
    uint64_t st = ACALL(llm_model_open, path, &m, 0).value;
    CHECK_STATUS(st, LLM_OK, path);
    if (st != LLM_OK) return;
    CHECK(strcmp(mapping_perms(m.map_base), "r--p") == 0, "%s mapped read-only private, got '%s'",
          path, mapping_perms(m.map_base));

    Transformer t;
    build_transformer(&t, (char *)path);
    const Config *c = &t.config;
    CHECK_EQ(m.dim, c->dim, "dim vs run.c");
    CHECK_EQ(m.hidden_dim, c->hidden_dim, "hidden_dim vs run.c");
    CHECK_EQ(m.n_layers, c->n_layers, "n_layers vs run.c");
    CHECK_EQ(m.n_heads, c->n_heads, "n_heads vs run.c");
    CHECK_EQ(m.n_kv_heads, c->n_kv_heads, "n_kv_heads vs run.c");
    CHECK_EQ(m.vocab_size, c->vocab_size, "vocab_size vs run.c");
    CHECK_EQ(m.seq_len, c->seq_len, "seq_len vs run.c");
    CHECK_EQ(m.file_size, t.file_size, "file_size vs run.c");
    CHECK_EQ(m.shared, t.weights.wcls == t.weights.token_embedding_table, "shared vs run.c");

    const uint8_t *rb = (const uint8_t *)t.data;
    const TransformerWeights *w = &t.weights;
    const struct { const char *n; const float *a, *r; } tens[] = {
        {"token_embedding", m.tok_emb, w->token_embedding_table},
        {"rms_att", m.rms_att, w->rms_att_weight}, {"wq", m.wq, w->wq}, {"wk", m.wk, w->wk},
        {"wv", m.wv, w->wv}, {"wo", m.wo, w->wo}, {"rms_ffn", m.rms_ffn, w->rms_ffn_weight},
        {"w1", m.w1, w->w1}, {"w2", m.w2, w->w2}, {"w3", m.w3, w->w3},
        {"rms_final", m.rms_final, w->rms_final_weight}, {"wcls", m.wcls, w->wcls},
    };
    for (size_t k = 0; k < sizeof tens / sizeof tens[0]; k++)
        CHECK((const uint8_t *)tens[k].a - m.map_base == (const uint8_t *)tens[k].r - rb,
              "%s: tensor %s offset differs from run.c", path, tens[k].n);
    CHECK(memcmp(m.map_base, rb, m.file_size) == 0, "%s: mapped bytes differ from run.c", path);
    free_transformer(&t);

    ACALL(llm_model_close, &m, 0, 0);
    CHECK(m.map_base == NULL, "close clears map_base");
    ACALL(llm_model_close, &m, 0, 0); /* second close is a no-op */
}

static void test_open(const char *model_path, const char *dir) {
    char path[4096];
    compare_with_reference(model_path);
    snprintf(path, sizeof path, "%s/valid_gqa_unshared.bin", dir);
    compare_with_reference(path);
    snprintf(path, sizeof path, "%s/valid_mqa_shared.bin", dir);
    compare_with_reference(path);

    /* Read the manifest before measuring fds/mappings so stdio cannot skew the counts. */
    static char names[64][256];
    static int statuses[64];
    unsigned cases = 0;
    snprintf(path, sizeof path, "%s/manifest.tsv", dir);
    FILE *mf = fopen(path, "r");
    CHECK(mf != NULL, "open manifest %s", path);
    char line[1024];
    while (mf && cases < 64 && fgets(line, sizeof line, mf))
        if (sscanf(line, "%255[^\t]\t%d", names[cases], &statuses[cases]) == 2 &&
            statuses[cases] != 0)
            cases++;
    if (mf) fclose(mf);
    CHECK(cases >= 20, "manifest error cases: %u", cases);

    int fd0 = lowest_free_fd(), maps0 = count_lines("/proc/self/maps");
    LlmModel m;
    for (unsigned i = 0; i < cases; i++) {
        if (snprintf(path, sizeof path, "%s/%s", dir, names[i]) >= (int)sizeof path) {
            CHECK(0, "path too long for %s", names[i]);
            continue;
        }
        memset(&m, 0x5a, sizeof m);
        uint64_t st = ACALL(llm_model_open, path, &m, 0).value;
        CHECK_STATUS(st, statuses[i], names[i]);
        CHECK(m.map_base == NULL, "%s: nothing left mapped after failure", names[i]);
        CHECK(model_cleared(&m), "%s: failed open left stale fields (dim=0x%llx tok_emb=%p)",
              names[i], (unsigned long long)m.dim, (const void *)m.tok_emb);
        if (statuses[i] == LLM_E_TRUNCATED || statuses[i] == LLM_E_TRAILING)
            CHECK(m.file_size != 0 && m.expected_size != 0 && m.file_size != m.expected_size,
                  "%s: diagnostic sizes kept", names[i]);
    }
    const char *special[] = {"/dev/null", "", "/nonexistent/x.bin", dir};
    for (size_t i = 0; i < sizeof special / sizeof special[0]; i++) {
        memset(&m, 0x5a, sizeof m);
        ACALL(llm_model_open, special[i], &m, 0);
        CHECK(model_cleared(&m), "failed open of '%s' left stale fields", special[i]);
    }

    snprintf(path, sizeof path, "%s/does_not_exist.bin", dir);
    CHECK_STATUS(ACALL(llm_model_open, path, &m, 0).value, LLM_E_OPEN, "nonexistent");
    CHECK_EQ(llm_last_errno, ENOENT, "nonexistent errno");
    CHECK_STATUS(ACALL(llm_model_open, dir, &m, 0).value, LLM_E_NOT_REGULAR, "directory");
    CHECK_EQ(llm_last_errno, 0, "directory errno untouched");
    CHECK_STATUS(ACALL(llm_model_open, "/dev/null", &m, 0).value, LLM_E_NOT_REGULAR, "/dev/null");
    CHECK_STATUS(ACALL(llm_model_open, "", &m, 0).value, LLM_E_OPEN, "empty path");

    snprintf(path, sizeof path, "/tmp/arm-llm-test-%d.fifo", (int)getpid());
    unlink(path);
    if (mkfifo(path, 0600) == 0) {
        CHECK_STATUS(ACALL(llm_model_open, path, &m, 0).value, LLM_E_NOT_REGULAR,
                     "fifo (must not block)");
        unlink(path);
    } else {
        CHECK(0, "mkfifo: %s", strerror(errno));
    }

    if (geteuid() != 0) {
        snprintf(path, sizeof path, "/tmp/arm-llm-test-%d.noperm", (int)getpid());
        int fd = open(path, O_CREAT | O_WRONLY | O_TRUNC, 0000);
        if (fd >= 0) {
            close(fd);
            CHECK_STATUS(ACALL(llm_model_open, path, &m, 0).value, LLM_E_OPEN, "no permission");
            CHECK_EQ(llm_last_errno, EACCES, "no permission errno");
            unlink(path);
        }
    }

    CHECK_EQ(lowest_free_fd(), fd0, "no fd leaked by failed opens");
    CHECK_EQ(count_lines("/proc/self/maps"), maps0, "no mapping leaked by failed opens");

    /* Repeated successful open/close cycles leak nothing either. */
    for (int i = 0; i < 5; i++) {
        ACALL(llm_model_open, model_path, &m, 0);
        ACALL(llm_model_close, &m, 0, 0);
    }
    CHECK_EQ(lowest_free_fd(), fd0, "no fd leaked by open/close cycles");
    CHECK_EQ(count_lines("/proc/self/maps"), maps0, "no mapping leaked by open/close cycles");
}

static uint64_t align64(uint64_t v) { return (v + 63) & ~63ull; }

/* Buffer sizes in floats, following run.c malloc_run_state with seq_len -> ctx. */
#define NBUF 12
static void expected_counts(const LlmModel *m, uint64_t ctx, uint64_t n[NBUF]) {
    n[0] = n[1] = n[2] = m->dim;               /* x, xb, xb2 */
    n[3] = n[4] = m->hidden_dim;               /* hb, hb2 */
    n[5] = m->dim;                             /* q */
    n[6] = n[7] = m->n_layers * ctx * m->kv_dim; /* key_cache, value_cache */
    n[8] = m->n_heads * ctx;                   /* att */
    n[9] = m->vocab_size;                      /* logits */
    n[10] = n[11] = ctx * (m->head_size / 2);  /* rope_cos, rope_sin */
}

static void check_state(const LlmModel *m, uint64_t ctx, const LlmState *s, const char *label) {
    float *bufs[NBUF] = {s->x, s->xb, s->xb2, s->hb, s->hb2, s->q,
                         s->key_cache, s->value_cache, s->att, s->logits,
                         s->rope_cos, s->rope_sin};
    uint64_t n[NBUF], total = 0;
    expected_counts(m, ctx, n);
    for (int i = 0; i < NBUF; i++) total += align64(n[i] * 4);

    CHECK_EQ(s->ctx, ctx, "state ctx");
    CHECK_EQ(s->total_bytes, total, "state total bytes");
    CHECK_EQ(s->arena.size, total, "arena size");
    /* The arena reserves alignment padding after the last buffer; used stops at its end. */
    CHECK_EQ(s->arena.used, total - (align64(n[NBUF - 1] * 4) - n[NBUF - 1] * 4),
             "arena used up to the last buffer's end");
    CHECK_EQ(s->kv_bytes, 2 * m->n_layers * ctx * m->kv_dim * 4, "kv_cache bytes formula");
    CHECK(((uintptr_t)s->arena.base & 4095) == 0, "%s: arena page aligned", label);

    for (int i = 0; i < NBUF; i++) {
        const uint8_t *p = (const uint8_t *)bufs[i];
        CHECK(((uintptr_t)p & 63) == 0, "%s: buffer %d 64-byte aligned", label, i);
        CHECK(p >= s->arena.base && p + n[i] * 4 <= s->arena.base + s->arena.size,
              "%s: buffer %d inside arena", label, i);
        if (i >= 10) continue; /* RoPE tables are filled by llm_rope_tables */
        int zero = 1;
        for (uint64_t k = 0; k < n[i]; k++) zero &= bufs[i][k] == 0.0f;
        CHECK(zero, "%s: buffer %d zero-filled", label, i);
    }
    /* Position 0 rotates by angle 0: cos = 1 and sin = 0 exactly, for every frequency. */
    int row0 = 1;
    for (uint64_t j = 0; j < m->head_size / 2; j++)
        row0 &= s->rope_cos[j] == 1.0f && s->rope_sin[j] == 0.0f;
    CHECK(row0, "%s: RoPE row 0 is cos 1 / sin 0", label);
    /* Fill every buffer with its own value, then verify none was overwritten by another:
     * any overlap between buffers shows up here. */
    for (int i = 0; i < NBUF; i++)
        for (uint64_t k = 0; k < n[i]; k++) bufs[i][k] = (float)(i + 1);
    for (int i = 0; i < NBUF; i++) {
        int ok = 1;
        for (uint64_t k = 0; k < n[i]; k++) ok &= bufs[i][k] == (float)(i + 1);
        CHECK(ok, "%s: buffer %d not overlapped by another", label, i);
    }
}

static void test_state(const char *model_path, const char *dir) {
    LlmModel m;
    LlmState s;
    uint64_t bytes;
    if (ACALL(llm_model_open, model_path, &m, 0).value != LLM_OK) { CHECK(0, "open model"); return; }

    CHECK_STATUS(ACALL(llm_state_bytes, &m, 0, &bytes).value, LLM_E_CTX, "state_bytes ctx 0");
    CHECK_STATUS(ACALL(llm_state_bytes, &m, m.seq_len + 1, &bytes).value, LLM_E_CTX,
                 "state_bytes ctx seq_len+1");
    CHECK_STATUS(ACALL(llm_state_bytes, &m, UINT64_MAX, &bytes).value, LLM_E_CTX,
                 "state_bytes ctx UINT64_MAX");
    CHECK_STATUS(ACALL(llm_state_bytes, &m, m.seq_len, &bytes).value, LLM_OK, "state_bytes seq_len");
    /* 3,683,840 (M1 buffers) + 2 * 256 * 24 * 4 (RoPE tables) = 3,732,992 */
    CHECK_EQ(bytes, 3732992, "stories15M state bytes at ctx 256 (hand-computed)");
    CHECK_STATUS(ACALL(llm_state_bytes, &m, (uint64_t)LLM_MAX_CTX + 1, &bytes).value, LLM_E_CTX,
                 "state_bytes ctx above 2^20");

    uint64_t ctxs[] = {m.seq_len, 1, 16};
    for (size_t i = 0; i < sizeof ctxs / sizeof ctxs[0]; i++) {
        char label[64];
        snprintf(label, sizeof label, "stories15M ctx %llu", (unsigned long long)ctxs[i]);
        CHECK_STATUS(ACALL(llm_state_alloc, &m, ctxs[i], &s).value, LLM_OK, label);
        check_state(&m, ctxs[i], &s, label);
        ACALL(llm_state_free, &s, 0, 0);
        CHECK(s.arena.base == NULL, "state_free clears arena");
        ACALL(llm_state_free, &s, 0, 0);
    }
    memset(&s, 0x5a, sizeof s);
    CHECK_STATUS(ACALL(llm_state_alloc, &m, 0, &s).value, LLM_E_CTX, "state_alloc ctx 0");
    CHECK(state_cleared(&s), "state fully zero after ctx failure");
    memset(&s, 0x5a, sizeof s);
    CHECK_STATUS(ACALL(llm_state_alloc, &m, m.seq_len + 1, &s).value, LLM_E_CTX, "ctx seq_len+1");
    CHECK(state_cleared(&s), "state fully zero after ctx seq_len+1 failure");
    ACALL(llm_model_close, &m, 0, 0);

    char path[4096];
    snprintf(path, sizeof path, "%s/valid_gqa_unshared.bin", dir);
    if (ACALL(llm_model_open, path, &m, 0).value == LLM_OK) {
        CHECK_EQ(m.kv_dim, 16, "gqa kv_dim");
        CHECK_STATUS(ACALL(llm_state_alloc, &m, m.seq_len, &s).value, LLM_OK, "gqa state");
        check_state(&m, m.seq_len, &s, "gqa");
        ACALL(llm_state_free, &s, 0, 0);
        ACALL(llm_model_close, &m, 0, 0);
    } else {
        CHECK(0, "open %s", path);
    }

    /* state_bytes re-checks its own arithmetic even for configs parse would reject. */
    LlmModel f;
    memset(&f, 0, sizeof f);
    f.dim = f.hidden_dim = f.n_heads = f.vocab_size = 1;
    f.seq_len = UINT64_MAX;
    f.n_layers = 1ull << 40; f.kv_dim = 1ull << 40;
    CHECK_STATUS(ACALL(llm_state_bytes, &f, 1ull << 20, &bytes).value, LLM_E_OVERFLOW,
                 "state_bytes count overflow");
    f.n_layers = 1; f.kv_dim = 1ull << 62;
    CHECK_STATUS(ACALL(llm_state_bytes, &f, 1, &bytes).value, LLM_E_OVERFLOW,
                 "state_bytes byte overflow");
    f.kv_dim = UINT64_MAX / 4;
    CHECK_STATUS(ACALL(llm_state_bytes, &f, 1, &bytes).value, LLM_E_OVERFLOW,
                 "state_bytes alignment overflow");
    f.kv_dim = 1ull << 50;
    memset(&s, 0x5a, sizeof s);
    CHECK_STATUS(ACALL(llm_state_alloc, &f, 1, &s).value, LLM_E_NOMEM, "state_alloc 8 PiB");
    CHECK_EQ(llm_last_errno, ENOMEM, "state_alloc errno");
    CHECK(state_cleared(&s), "state fully zero after NOMEM (incl. total_bytes)");
    f.kv_dim = 1ull << 62;
    memset(&s, 0x5a, sizeof s);
    CHECK_STATUS(ACALL(llm_state_alloc, &f, 1, &s).value, LLM_E_OVERFLOW, "state_alloc overflow");
    CHECK(state_cleared(&s), "state fully zero after OVERFLOW");
}

static void test_arena(void) {
    LlmArena a;
    CHECK_STATUS(ACALL(llm_arena_init, &a, 0, 0).value, LLM_E_NOMEM, "arena_init 0");
    CHECK(a.base == NULL, "arena_init 0 leaves base NULL");
    CHECK_STATUS(ACALL(llm_arena_init, &a, 1ull << 62, 0).value, LLM_E_NOMEM, "arena_init 4 EiB");
    CHECK_EQ(llm_last_errno, ENOMEM, "arena_init huge errno");

    CHECK_STATUS(ACALL(llm_arena_init, &a, 4096, 0).value, LLM_OK, "arena_init 4096");
    uint8_t *base = a.base;
    CHECK(ACALL(llm_arena_alloc, &a, 10, 64).value == U(base), "first alloc at base");
    CHECK(ACALL(llm_arena_alloc, &a, 10, 64).value == U(base + 64), "second alloc aligned");
    CHECK_EQ(a.used, 74, "used after two allocs");
    CHECK(ACALL(llm_arena_alloc, &a, 4096, 1).value == 0, "oversized alloc fails");
    CHECK(ACALL(llm_arena_alloc, &a, UINT64_MAX, 64).value == 0, "UINT64_MAX alloc fails");
    CHECK(ACALL(llm_arena_alloc, &a, 1, 1ull << 63).value == 0, "huge alignment fails");
    CHECK_EQ(a.used, 74, "failed allocs leave used unchanged");
    CHECK(ACALL(llm_arena_alloc, &a, 4096 - 128, 64).value == U(base + 128), "exact fit");
    CHECK_EQ(a.used, 4096, "arena full");
    CHECK(ACALL(llm_arena_alloc, &a, 1, 1).value == 0, "alloc on full arena fails");
    CHECK(ACALL(llm_arena_alloc, &a, 0, 1).value == U(base + 4096), "zero-size alloc at end");
    ACALL(llm_arena_free, &a, 0, 0);
    CHECK(a.base == NULL && a.size == 0 && a.used == 0, "arena_free resets");
    ACALL(llm_arena_free, &a, 0, 0);
    CHECK(ACALL(llm_arena_alloc, &a, 1, 1).value == 0, "alloc on an unmapped arena fails");

    /* The returned *address* must honour the alignment, not just the offset
     * (reviews round2-adversarial-evidence.txt: 2^63 on a fresh arena returned base). */
    CHECK_STATUS(ACALL(llm_arena_init, &a, 1 << 20, 0).value, LLM_OK, "arena_init 1 MiB");
    CHECK(ACALL(llm_arena_alloc, &a, 1, 1ull << 63).value == 0, "2^63 alignment on fresh arena fails");
    CHECK(ACALL(llm_arena_alloc, &a, 1, 1ull << 40).value == 0, "2^40 alignment fails");
    CHECK(ACALL(llm_arena_alloc, &a, 1, 0).value == 0, "alignment 0 rejected");
    CHECK(ACALL(llm_arena_alloc, &a, 1, 3).value == 0, "alignment 3 rejected");
    CHECK(ACALL(llm_arena_alloc, &a, 1, 96).value == 0, "alignment 96 rejected");
    CHECK_EQ(a.used, 0, "rejected requests leave used unchanged");
    static const uint64_t aligns[] = {1, 2, 64, 4096, 8192, 65536, 262144};
    for (size_t i = 0; i < sizeof aligns / sizeof aligns[0]; i++) {
        uint64_t p = ACALL(llm_arena_alloc, &a, 24, aligns[i]).value;
        CHECK(p != 0 && p % aligns[i] == 0, "alloc aligned to %llu: got 0x%llx",
              (unsigned long long)aligns[i], (unsigned long long)p);
        CHECK(p + 24 <= U(a.base) + a.size && p >= U(a.base), "aligned alloc inside arena");
    }
    ACALL(llm_arena_free, &a, 0, 0);
}

int main(int argc, char **argv) {
    if (argc != 3) {
        fprintf(stderr, "usage: %s <stories15M.bin> <generated-models-dir>\n", argv[0]);
        return 2;
    }
    test_layout();
    test_abi_probe_detects_violations();
    test_arith();
    test_strings();
    test_io();
    test_header_validation();
    test_header_oracle();
    test_offsets_vs_reference();
    test_open(argv[1], argv[2]);
    test_state(argv[1], argv[2]);
    test_arena();
    printf("unit tests: %d passed, %d failed, %lu ABI-checked calls into assembly\n", g_pass,
           g_fail, g_abi_calls);
    return g_fail ? 1 : 0;
}
