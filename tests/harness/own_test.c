/* Milestone 4 (and review M03-04): resource ownership, an allocation/open failure
 * sweep over the whole CLI pipeline, and the signal policy.
 *
 *   own_test <stories15M.bin> <tokenizer.bin> <generated-models-dir>
 *
 * Links the production objects (real sys.o) with
 * -Wl,--wrap=sys_mmap,--wrap=sys_munmap,--wrap=sys_openat,--wrap=sys_close,
 *        --wrap=sys_clock_gettime,--wrap=sys_rt_sigaction,--wrap=sys_rt_sigprocmask.
 * Every mapping and fd the assembly creates goes into a live table. Every munmap must
 * name a live (addr, len) exactly, and every close a live fd. After each API pair the
 * tables must be empty again. The wrappers can also fail the Nth mmap or openat.
 * Every call into the assembly goes through abi_call_regs. */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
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
static void acall_d(const char *name, const void *fn, const uint64_t x[8], const double d[8]) {
    abi_violations = 0;
    abi_call_regs(fn, x, d, g_out);
    CHECK(abi_violations == 0, "%s violated AAPCS64 (mask 0x%llx)", name, (unsigned long long)abi_violations);
}
static uint64_t acall_x(const char *name, const void *fn, const uint64_t x[8]) {
    acall_d(name, fn, x, NOD);
    return g_out[0];
}
#define ACALL(fn, ...) acall_x(#fn, (const void *)fn, XA(__VA_ARGS__))
static double fbits(float f) { uint32_t u; memcpy(&u, &f, 4); double d; uint64_t b = u; memcpy(&d, &b, 8); return d; }

/* ------------------------------------------------------ ownership wrappers */

typedef struct { uint64_t addr, len; } Map;
static Map g_maps[256];
static int g_nmaps, g_nfds, g_bad_unmap, g_bad_close;
static int64_t g_fds[64];
static int g_mmap_calls, g_open_calls, g_mmap_fail_at, g_open_fail_at, g_clock_fail;

extern int64_t __real_sys_mmap(uint64_t, uint64_t, int64_t, int64_t, int64_t, int64_t);
extern int64_t __real_sys_munmap(uint64_t, uint64_t);
extern int64_t __real_sys_openat(int64_t, const char *, int64_t, int64_t);
extern int64_t __real_sys_close(int64_t);
extern int64_t __real_sys_clock_gettime(uint64_t, void *);
int64_t __wrap_sys_mmap(uint64_t a, uint64_t len, int64_t prot, int64_t fl, int64_t fd, int64_t off);
int64_t __wrap_sys_munmap(uint64_t a, uint64_t len);
int64_t __wrap_sys_openat(int64_t dirfd, const char *p, int64_t flags, int64_t mode);
int64_t __wrap_sys_close(int64_t fd);
int64_t __wrap_sys_clock_gettime(uint64_t clk, void *ts);

int64_t __wrap_sys_mmap(uint64_t a, uint64_t len, int64_t prot, int64_t fl, int64_t fd, int64_t off) {
    if (++g_mmap_calls == g_mmap_fail_at) return -ENOMEM;
    int64_t r = __real_sys_mmap(a, len, prot, fl, fd, off);
    if ((uint64_t)r < (uint64_t)-4095 && g_nmaps < 256) g_maps[g_nmaps++] = (Map){(uint64_t)r, len};
    return r;
}
int64_t __wrap_sys_munmap(uint64_t a, uint64_t len) {
    int i = 0;
    while (i < g_nmaps && !(g_maps[i].addr == a && g_maps[i].len == len)) i++;
    if (i == g_nmaps) g_bad_unmap++;
    else g_maps[i] = g_maps[--g_nmaps];
    return __real_sys_munmap(a, len);
}
int64_t __wrap_sys_openat(int64_t dirfd, const char *p, int64_t flags, int64_t mode) {
    if (++g_open_calls == g_open_fail_at) return -EACCES;
    int64_t r = __real_sys_openat(dirfd, p, flags, mode);
    if (r >= 0 && g_nfds < 64) g_fds[g_nfds++] = r;
    return r;
}
int64_t __wrap_sys_close(int64_t fd) {
    int i = 0;
    while (i < g_nfds && g_fds[i] != fd) i++;
    if (i == g_nfds) g_bad_close++;
    else g_fds[i] = g_fds[--g_nfds];
    return __real_sys_close(fd);
}
int64_t __wrap_sys_clock_gettime(uint64_t clk, void *ts) {
    return g_clock_fail ? -EIO : __real_sys_clock_gettime(clk, ts);
}

/* Signal-policy syscalls (review M04-01): count them, record the sigprocmask arguments,
 * and fail the Nth rt_sigaction or the rt_sigprocmask on request. */
static int g_sa_calls, g_sa_fail_at, g_spm_calls, g_spm_fail;
static int64_t g_spm_how = -1, g_spm_sz = -1;
static uint64_t g_spm_set;
static int g_spm_old_null;
extern int64_t __real_sys_rt_sigaction(int64_t, const void *, void *, uint64_t);
extern int64_t __real_sys_rt_sigprocmask(int64_t, const void *, void *, uint64_t);
int64_t __wrap_sys_rt_sigaction(int64_t sig, const void *act, void *old, uint64_t sz);
int64_t __wrap_sys_rt_sigprocmask(int64_t how, const void *set, void *old, uint64_t sz);
int64_t __wrap_sys_rt_sigaction(int64_t sig, const void *act, void *old, uint64_t sz) {
    if (++g_sa_calls == g_sa_fail_at) return -EINVAL;
    return __real_sys_rt_sigaction(sig, act, old, sz);
}
int64_t __wrap_sys_rt_sigprocmask(int64_t how, const void *set, void *old, uint64_t sz) {
    g_spm_calls++;
    g_spm_how = how;
    g_spm_sz = (int64_t)sz;
    g_spm_set = set ? *(const uint64_t *)set : 0;
    g_spm_old_null = old == NULL;
    if (g_spm_fail) return -EPERM;
    return __real_sys_rt_sigprocmask(how, set, old, sz);
}

static void arm(int mmap_at, int open_at) {
    g_mmap_calls = g_open_calls = 0;
    g_mmap_fail_at = mmap_at;
    g_open_fail_at = open_at;
}
/* true when nothing the assembly created is still live and no release was unmatched */
static int clean(void) { return g_nmaps == 0 && g_nfds == 0 && g_bad_unmap == 0 && g_bad_close == 0; }
static void report_dirty(const char *what) {
    if (!clean())
        fprintf(stderr, "    %s: %d live maps, %d live fds, %d unmatched munmaps, %d unmatched closes\n", what,
                g_nmaps, g_nfds, g_bad_unmap, g_bad_close);
    g_nmaps = g_nfds = g_bad_unmap = g_bad_close = 0; /* report each leak once */
}

/* ------------------------------------------------------------ the pipeline */

typedef struct { uint64_t status, err; int stage; } PR;
enum { ST_MODEL = 1, ST_STATE, ST_TOK, ST_SAMPLER, ST_GEN, ST_DONE };

/* As main.s does it: model, state, tokenizer, sampler (greedy), generate; then every
 * free in reverse, whatever happened. Generated text goes to out_fd. */
static PR pipeline(const char *model, const char *tok, const char *prompt, uint64_t ctx, uint64_t steps,
                   const char *out_path) {
    LlmModel m;
    LlmState s;
    LlmTok t;
    LlmSampler sp;
    memset(&m, 0, sizeof m);
    memset(&s, 0, sizeof s);
    memset(&t, 0, sizeof t);
    memset(&sp, 0, sizeof sp);
    PR r = {0, 0, ST_MODEL};
    llm_last_errno = 0;
    if ((r.status = ACALL(llm_model_open, P(model), P(&m)))) goto out;
    r.stage = ST_STATE;
    if ((r.status = ACALL(llm_state_alloc, P(&m), ctx ? ctx : m.seq_len, P(&s)))) goto out;
    r.stage = ST_TOK;
    if ((r.status = ACALL(llm_tok_load, P(tok), m.vocab_size, P(&t)))) goto out;
    r.stage = ST_SAMPLER;
    double din[8] = {fbits(0.0f), fbits(0.9f)};
    acall_d("llm_sampler_init", (const void *)llm_sampler_init, XA(P(&sp), m.vocab_size, 0, 1), din);
    if ((r.status = g_out[0])) goto out;
    r.stage = ST_GEN;
    {
        fflush(stdout);
        fflush(stderr);
        int so = dup(1), se = dup(2), fd = open(out_path, O_WRONLY), nul = open("/dev/null", O_WRONLY);
        dup2(fd, 1);
        dup2(nul, 2); /* tok/s line and clock warning */
        close(fd);
        close(nul);
        r.status = ACALL(llm_generate, P(&m), P(&s), P(&t), P(&sp), P(prompt), steps ? steps : s.ctx);
        dup2(so, 1);
        dup2(se, 2);
        close(so);
        close(se);
    }
    if (r.status == LLM_OK) r.stage = ST_DONE;
out:
    r.err = llm_last_errno;
    ACALL(llm_sampler_free, P(&sp));
    ACALL(llm_tok_free, P(&t));
    ACALL(llm_state_free, P(&s));
    ACALL(llm_model_close, P(&m));
    /* every free is idempotent */
    ACALL(llm_sampler_free, P(&sp));
    ACALL(llm_tok_free, P(&t));
    ACALL(llm_state_free, P(&s));
    ACALL(llm_model_close, P(&m));
    return r;
}

static char g_dir[4096], g_mqa[4200], g_mqatok[4200], g_gqa[4200], g_gqatok[4200];

static void test_pipeline_paths(const char *stories, const char *tok) {
    arm(0, 0);
    PR r = pipeline(stories, tok, "Once upon a time", 0, 8, "/dev/null");
    CHECK(r.status == LLM_OK && r.stage == ST_DONE && clean(), "stories15M healthy pipeline: status %llu",
          (unsigned long long)r.status);
    report_dirty("stories15M healthy");
    static const struct { const char *label; int which; const char *prompt; uint64_t ctx; const char *out;
                          uint64_t want; } c[] = {
        {"prompt longer than ctx", 0, "a b ab a b ab", 2, "/dev/null", LLM_E_PROMPT},
        {"out-of-vocabulary prompt byte", 1, "qqqq", 0, "/dev/null", LLM_E_TOKEN},
        {"stdout write fails (ENOSPC)", 0, "a b", 0, "/dev/full", LLM_E_WRITE},
    };
    for (size_t i = 0; i < sizeof c / sizeof c[0]; i++) {
        r = pipeline(c[i].which ? g_gqa : g_mqa, c[i].which ? g_gqatok : g_mqatok, c[i].prompt, c[i].ctx, 0, c[i].out);
        CHECK(r.status == c[i].want && r.stage == ST_GEN, "%s: status %llu stage %d", c[i].label,
              (unsigned long long)r.status, r.stage);
        CHECK(clean(), "%s: resources released", c[i].label);
        report_dirty(c[i].label);
    }
    CHECK(r.err == ENOSPC, "write failure keeps errno %llu", (unsigned long long)r.err);
    g_clock_fail = 1;
    r = pipeline(g_mqa, g_mqatok, "a b", 0, 0, "/dev/null");
    g_clock_fail = 0;
    CHECK(r.status == LLM_OK && clean(), "clock failure: status %llu, resources released", (unsigned long long)r.status);
    report_dirty("clock failure");
    printf("  pipeline: healthy, prompt too long, bad token, write failure, clock failure: all released\n");
}

/* Fail every mmap, then every openat, of a healthy run in turn. */
static void test_failure_sweep(void) {
    arm(0, 0);
    PR h = pipeline(g_mqa, g_mqatok, "a b", 0, 0, "/dev/null");
    int nmap = g_mmap_calls, nopen = g_open_calls;
    CHECK(h.status == LLM_OK && nmap >= 6 && nopen == 2, "healthy run: status %llu, %d mmaps, %d opens",
          (unsigned long long)h.status, nmap, nopen);
    report_dirty("sweep baseline");
    int stages_hit = 0, last_stage = 0, monotone = 1;
    for (int k = 1; k <= nmap; k++) {
        arm(k, 0);
        PR r = pipeline(g_mqa, g_mqatok, "a b", 0, 0, "/dev/null");
        CHECK((r.status == LLM_E_MMAP || r.status == LLM_E_NOMEM) && r.err == ENOMEM,
              "mmap #%d fails: status %llu errno %llu (stage %d)", k, (unsigned long long)r.status,
              (unsigned long long)r.err, r.stage);
        CHECK(clean(), "mmap #%d fails: resources released", k);
        report_dirty("mmap sweep");
        stages_hit |= 1 << r.stage;
        monotone &= r.stage >= last_stage;
        last_stage = r.stage;
    }
    CHECK(stages_hit == ((1 << ST_MODEL) | (1 << ST_STATE) | (1 << ST_TOK) | (1 << ST_SAMPLER) | (1 << ST_GEN)),
          "every stage's allocation failure was reached (mask 0x%x)", stages_hit);
    CHECK(monotone, "failure stages advance with the failing call");
    static const int open_stage[] = {ST_MODEL, ST_TOK};
    for (int k = 1; k <= nopen; k++) {
        arm(0, k);
        PR r = pipeline(g_mqa, g_mqatok, "a b", 0, 0, "/dev/null");
        CHECK(r.status == LLM_E_OPEN && r.err == EACCES && r.stage == open_stage[k - 1],
              "open #%d fails: status %llu errno %llu stage %d", k, (unsigned long long)r.status,
              (unsigned long long)r.err, r.stage);
        CHECK(clean(), "open #%d fails: resources released", k);
        report_dirty("open sweep");
    }
    arm(0, 0);
    printf("  failure sweep: %d mmaps and %d opens each failed in turn; every stage reached, all released\n", nmap,
           nopen);
}

/* Every manifest file, valid or malformed: open/close and load/free leave nothing. */
static void test_manifests(void) {
    char path[8400], line[512];
    int nm = 0, nt = 0;
    snprintf(path, sizeof path, "%s/manifest.tsv", g_dir);
    FILE *f = fopen(path, "r");
    while (f && fgets(line, sizeof line, f)) {
        char name[256];
        if (sscanf(line, "%255[^\t]", name) != 1) continue;
        snprintf(path, sizeof path, "%s/%s", g_dir, name);
        LlmModel m;
        memset(&m, 0x5a, sizeof m);
        ACALL(llm_model_open, P(path), P(&m));
        ACALL(llm_model_close, P(&m));
        if (!clean()) CHECK(0, "model %s leaks", name);
        report_dirty(name);
        nm++;
    }
    if (f) fclose(f);
    snprintf(path, sizeof path, "%s/tok_manifest.tsv", g_dir);
    f = fopen(path, "r");
    while (f && fgets(line, sizeof line, f)) {
        char name[256];
        unsigned long long vocab;
        if (sscanf(line, "%255[^\t]\t%llu", name, &vocab) != 2) continue;
        snprintf(path, sizeof path, "%s/%s", g_dir, name);
        LlmTok t;
        memset(&t, 0x5a, sizeof t);
        ACALL(llm_tok_load, P(path), vocab, P(&t));
        ACALL(llm_tok_free, P(&t));
        if (!clean()) CHECK(0, "tokenizer %s leaks", name);
        report_dirty(name);
        nt++;
    }
    if (f) fclose(f);
    CHECK(nm >= 20 && nt >= 15, "manifests read: %d models, %d tokenizers", nm, nt);
    printf("  manifests: %d model files and %d tokenizer files open/close cleanly\n", nm, nt);
}

/* ------------------------------------------------------------------ signals */

static const char *SIGBUS_MSG = "arm-llm: error: bus error (SIGBUS): a mapped model or tokenizer file was "
                                "truncated or became unreadable while in use\n";

/* Runs fn in a child with stderr captured; returns the wait status. A child still
 * running after 10 s is killed with SIGKILL and reported as such, so a hang fails an
 * assertion instead of stalling the suite. */
static int in_child(void (*fn)(void *), void *arg, char *err, size_t cap) {
    char tmpl[] = "/tmp/own_test_errXXXXXX";
    int efd = mkstemp(tmpl);
    unlink(tmpl);
    fflush(stdout);
    fflush(stderr);
    pid_t pid = fork();
    if (pid == 0) {
        dup2(efd, 2);
        fn(arg);
        _exit(42);
    }
    int status = 0;
    pid_t done = 0;
    for (int i = 0; i < 1000 && (done = waitpid(pid, &status, WNOHANG)) == 0; i++) usleep(10000);
    if (done == 0) {
        fprintf(stderr, "    child %d still running after 10 s: killed\n", (int)pid);
        kill(pid, SIGKILL);
        waitpid(pid, &status, 0);
    }
    lseek(efd, 0, SEEK_SET);
    ssize_t n = read(efd, err, cap - 1);
    err[n > 0 ? n : 0] = 0;
    close(efd);
    return status;
}

static void child_dispositions(void *arg) {
    (void)arg;
    if (ACALL(llm_signals_init) != LLM_OK) _exit(1);
    struct sigaction sa;
    sigaction(SIGPIPE, NULL, &sa);
    if (sa.sa_handler != SIG_IGN) _exit(2);
    sigaction(SIGBUS, NULL, &sa);
    if ((void *)sa.sa_handler != (void *)llm_sigbus_handler) _exit(3);
    sigaction(SIGSEGV, NULL, &sa);
    if (sa.sa_handler != SIG_DFL) _exit(4);
    _exit(abi_violations ? 5 : 0);
}

static void block(int sig) {
    sigset_t s;
    sigemptyset(&s);
    sigaddset(&s, sig);
    sigprocmask(SIG_BLOCK, &s, NULL);
}
static int is_blocked(int sig) {
    sigset_t s;
    sigprocmask(SIG_BLOCK, NULL, &s);
    return sigismember(&s, sig);
}

/* Review M04-01/M04-02: the launcher left SIGBUS and SIGUSR1 blocked and SIGINT
 * ignored. llm_signals_init must unblock SIGBUS alone, with exactly
 * rt_sigprocmask(SIG_UNBLOCK, {SIGBUS}, NULL, 8), and leave the rest as inherited. */
static void child_inherited(void *arg) {
    (void)arg;
    block(SIGBUS);
    block(SIGUSR1);
    signal(SIGINT, SIG_IGN);
    if (!is_blocked(SIGBUS) || !is_blocked(SIGUSR1)) _exit(10); /* setup */
    if (ACALL(llm_signals_init) != LLM_OK) _exit(1);
    if (is_blocked(SIGBUS)) _exit(2);
    if (!is_blocked(SIGUSR1)) _exit(3);
    struct sigaction sa;
    sigaction(SIGINT, NULL, &sa);
    if (sa.sa_handler != SIG_IGN) _exit(4);
    sigaction(SIGBUS, NULL, &sa);
    if ((void *)sa.sa_handler != (void *)llm_sigbus_handler) _exit(5);
    if (g_spm_calls != 1 || g_spm_how != SIG_UNBLOCK || g_spm_set != (1ull << (SIGBUS - 1)) ||
        !g_spm_old_null || g_spm_sz != 8)
        _exit(6);
    _exit(abi_violations ? 7 : 0);
}

/* fail_at 1 or 2: that rt_sigaction fails; 3: the rt_sigprocmask fails. */
static void child_init_fails(void *arg) {
    int at = (int)(uintptr_t)arg;
    g_sa_fail_at = at < 3 ? at : 0;
    g_spm_fail = at == 3;
    llm_last_errno = 0;
    uint64_t r = ACALL(llm_signals_init);
    if (r != LLM_E_SIGNAL) _exit(1);
    if (llm_last_errno != (uint64_t)(at < 3 ? EINVAL : EPERM)) _exit(2);
    if (g_sa_calls != (at < 3 ? at : 2)) _exit(3); /* stops at the first failure */
    if (g_spm_calls != (at == 3)) _exit(4);
    _exit(abi_violations ? 5 : 0);
}

static char g_trunc_path[64];
/* mode 0: no policy; 1: policy; 2: SIGBUS blocked before the policy is installed */
static void child_truncated_map(void *mode) {
    if (mode == (void *)2) block(SIGBUS);
    if (mode && ACALL(llm_signals_init) != LLM_OK) _exit(1);
    uint64_t mf[2] = {0, 0};
    if (ACALL(llm_map_file, P(g_trunc_path), 1, P(mf)) != LLM_OK) _exit(2);
    if (truncate(g_trunc_path, 0) != 0) _exit(3);
    volatile const uint8_t *p = (const uint8_t *)(uintptr_t)mf[0];
    (void)p[3 * 4096]; /* a page that is no longer backed: SIGBUS */
    _exit(4);
}

static void child_epipe(void *install) {
    if (install && ACALL(llm_signals_init) != LLM_OK) _exit(1);
    int p[2];
    if (pipe(p) != 0) _exit(2);
    close(p[0]);
    int64_t r = (int64_t)ACALL(llm_write_all, (uint64_t)p[1], P("x"), 1);
    _exit(r == -EPIPE ? 0 : 3);
}

static void make_trunc_file(void) {
    snprintf(g_trunc_path, sizeof g_trunc_path, "/tmp/own_test_mapXXXXXX");
    int fd = mkstemp(g_trunc_path);
    static char page[4096];
    memset(page, 'x', sizeof page);
    for (int i = 0; i < 8; i++) (void)!write(fd, page, sizeof page);
    close(fd);
}

static void test_signals(void) {
    char err[1024];
    int st = in_child(child_dispositions, NULL, err, sizeof err);
    CHECK(WIFEXITED(st) && WEXITSTATUS(st) == 0, "dispositions after llm_signals_init (child status 0x%x)", st);

    make_trunc_file();
    st = in_child(child_truncated_map, NULL, err, sizeof err);
    CHECK(WIFSIGNALED(st) && WTERMSIG(st) == SIGBUS,
          "control: a truncated mapping raises SIGBUS without the policy (status 0x%x)", st);
    make_trunc_file();
    st = in_child(child_truncated_map, (void *)1, err, sizeof err);
    CHECK(WIFEXITED(st) && WEXITSTATUS(st) == 1, "with the policy: exit 1, not a signal (status 0x%x)", st);
    CHECK(strcmp(err, SIGBUS_MSG) == 0, "SIGBUS message: '%s'", err);
    unlink(g_trunc_path);
    make_trunc_file();
    st = in_child(child_truncated_map, (void *)2, err, sizeof err);
    CHECK(WIFEXITED(st) && WEXITSTATUS(st) == 1,
          "SIGBUS blocked before the policy: exit 1, not a signal or a hang (status 0x%x)", st);
    CHECK(strcmp(err, SIGBUS_MSG) == 0, "SIGBUS message with an inherited block: '%s'", err);
    unlink(g_trunc_path);

    st = in_child(child_inherited, NULL, err, sizeof err);
    CHECK(WIFEXITED(st) && WEXITSTATUS(st) == 0,
          "inherited mask/dispositions: SIGBUS unblocked, SIGUSR1 still blocked, SIGINT still ignored "
          "(child status 0x%x)", st);
    for (uintptr_t at = 1; at <= 3; at++) {
        st = in_child(child_init_fails, (void *)at, err, sizeof err);
        CHECK(WIFEXITED(st) && WEXITSTATUS(st) == 0, "%s failure -> LLM_E_SIGNAL with its errno (child status 0x%x)",
              at == 1 ? "first rt_sigaction" : at == 2 ? "second rt_sigaction" : "rt_sigprocmask", st);
    }

    st = in_child(child_epipe, NULL, err, sizeof err);
    CHECK(WIFSIGNALED(st) && WTERMSIG(st) == SIGPIPE, "control: a closed pipe kills without the policy (0x%x)", st);
    st = in_child(child_epipe, (void *)1, err, sizeof err);
    CHECK(WIFEXITED(st) && WEXITSTATUS(st) == 0, "with the policy: write_all returns -EPIPE (status 0x%x)", st);
    printf("  signals: SIGPIPE ignored, SIGBUS reported with exit 1 (both with negative controls); an\n"
           "    inherited SIGBUS block is cleared, the rest of the mask and SIGINT=ignore are kept; each\n"
           "    of the 3 policy syscalls failed in turn\n");
}

int main(int argc, char **argv) {
    if (argc != 4) { fprintf(stderr, "usage: %s <stories15M.bin> <tokenizer.bin> <models-dir>\n", argv[0]); return 2; }
    snprintf(g_dir, sizeof g_dir, "%s", argv[3]);
    snprintf(g_mqa, sizeof g_mqa, "%s/valid_mqa_shared.bin", g_dir);
    snprintf(g_mqatok, sizeof g_mqatok, "%s/tok_mqa20.bin", g_dir);
    snprintf(g_gqa, sizeof g_gqa, "%s/valid_gqa_unshared.bin", g_dir);
    snprintf(g_gqatok, sizeof g_gqatok, "%s/tok_gqa50.bin", g_dir);
    printf("ownership, failure sweep, signals\n");
    test_pipeline_paths(argv[1], argv[2]);
    test_failure_sweep();
    test_manifests();
    test_signals();
    printf("ownership/signal tests: %d passed, %d failed\n", g_pass, g_fail);
    return g_fail ? 1 : 0;
}
