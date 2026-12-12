/* Fault-injection tests (dev-only). Links the production io/str/arith/model/arena/state
 * objects against the fake sys_* functions below instead of src/asm/sys.s, so EINTR,
 * partial writes, zero-progress writes and syscall failures can be injected
 * deterministically. Each fake passes through to the real kernel unless an injection
 * is armed.
 *   fault_test <stories15M.bin> <generated-models-dir> */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <unistd.h>

#include "llm_api.h"

uint64_t llm_last_errno; /* normally defined in sys.s */

static int g_pass, g_fail;
#define CHECK(cond, ...)                                                          \
    do {                                                                          \
        if (cond) g_pass++;                                                       \
        else { g_fail++; fprintf(stderr, "FAIL %s:%d: ", __FILE__, __LINE__);      \
               fprintf(stderr, __VA_ARGS__); fputc('\n', stderr); }               \
    } while (0)

static int64_t kret(long r) { return r < 0 ? -errno : r; }

/* write script: >0 caps the byte count passed through, 0 returns 0, <0 returns -errno */
static int64_t w_script[32];
static int w_len, w_pos, w_calls;
/* ppoll script: entries are returned in order (0 = pass through to the kernel). */
static int64_t pp_script[16];
static int pp_len, pp_pos, pp_calls, w_eagain_seen;
static int openat_eintr, openat_calls, fstat_eintr, fstat_calls;
static int misaligned_calls; /* syscall wrappers entered with sp not 16-byte aligned */

/* Our frame pointer is the call-time sp minus a multiple of 16, so a misaligned caller
 * shows up as a misaligned x29 here. */
#define CHECK_SP_ALIGNED() \
    do { if ((uintptr_t)__builtin_frame_address(0) & 15) misaligned_calls++; } while (0)
static int64_t fstat_inject, mmap_inject;
static int close_calls, munmap_calls, mmap_calls;
static int64_t last_closed_fd, last_opened_fd, last_mmap_ret, munmap_addr, munmap_len;

static void reset(void) {
    w_len = w_pos = w_calls = openat_eintr = openat_calls = fstat_eintr = fstat_calls = 0;
    pp_len = pp_pos = pp_calls = w_eagain_seen = 0;
    fstat_inject = mmap_inject = 0;
    close_calls = munmap_calls = mmap_calls = 0;
    last_closed_fd = last_opened_fd = last_mmap_ret = munmap_addr = munmap_len = -1;
    llm_last_errno = 0;
}

int64_t sys_write(int64_t fd, const void *buf, uint64_t n) {
    CHECK_SP_ALIGNED();
    w_calls++;
    if (w_pos < w_len) {
        int64_t a = w_script[w_pos++];
        if (a <= 0) return a;
        if ((uint64_t)a < n) n = (uint64_t)a;
    }
    int64_t r = kret(syscall(SYS_write, fd, buf, n));
    if (r == -EAGAIN) w_eagain_seen++;
    return r;
}
int64_t sys_read(int64_t fd, void *buf, uint64_t n) {
    CHECK_SP_ALIGNED();
    return kret(syscall(SYS_read, fd, buf, n));
}
int64_t sys_openat(int64_t dirfd, const char *p, int64_t flags, int64_t mode) {
    CHECK_SP_ALIGNED();
    openat_calls++;
    if (openat_eintr > 0) { openat_eintr--; return -EINTR; }
    int64_t r = kret(syscall(SYS_openat, dirfd, p, flags, mode));
    last_opened_fd = r;
    return r;
}
int64_t sys_close(int64_t fd) {
    CHECK_SP_ALIGNED();
    close_calls++;
    last_closed_fd = fd;
    return kret(syscall(SYS_close, fd));
}
int64_t sys_fstat(int64_t fd, void *st) {
    CHECK_SP_ALIGNED();
    fstat_calls++;
    if (fstat_eintr > 0) { fstat_eintr--; return -EINTR; }
    if (fstat_inject) return fstat_inject;
    return kret(syscall(SYS_fstat, fd, st));
}
int64_t sys_mmap(uint64_t a, uint64_t len, int64_t prot, int64_t fl, int64_t fd, int64_t off) {
    CHECK_SP_ALIGNED();
    mmap_calls++;
    if (mmap_inject) return mmap_inject;
    long r = syscall(SYS_mmap, a, len, prot, fl, fd, off);
    last_mmap_ret = r == -1 ? -errno : r;
    return last_mmap_ret;
}
int64_t sys_clock_gettime(int64_t clk, void *ts) {
    CHECK_SP_ALIGNED();
    return kret(syscall(SYS_clock_gettime, clk, ts));
}
int64_t sys_ppoll(void *fds, uint64_t n, void *tmo, void *mask, uint64_t sz) {
    CHECK_SP_ALIGNED();
    pp_calls++;
    if (pp_pos < pp_len) {
        int64_t a = pp_script[pp_pos++];
        if (a != 0) return a;
    }
    return kret(syscall(SYS_ppoll, fds, n, tmo, mask, sz));
}
int64_t sys_rt_sigaction(int64_t sig, const void *act, void *old, uint64_t sz) {
    CHECK_SP_ALIGNED();
    return kret(syscall(SYS_rt_sigaction, sig, act, old, sz));
}
int64_t sys_rt_sigprocmask(int64_t how, const void *set, void *old, uint64_t sz) {
    CHECK_SP_ALIGNED();
    return kret(syscall(SYS_rt_sigprocmask, how, set, old, sz));
}
int64_t sys_munmap(uint64_t a, uint64_t len) {
    CHECK_SP_ALIGNED();
    munmap_calls++;
    munmap_addr = (int64_t)a;
    munmap_len = (int64_t)len;
    return kret(syscall(SYS_munmap, a, len));
}

static void arm_writes(const int64_t *s, int n) {
    reset();
    memcpy(w_script, s, sizeof(int64_t) * (size_t)n);
    w_len = n;
}

static void test_write_faults(void) {
    static uint8_t out[1000], in[2000];
    int p[2];
    for (size_t i = 0; i < sizeof out; i++) out[i] = (uint8_t)(i * 13 + 1);
    if (pipe2(p, O_CLOEXEC) != 0) { CHECK(0, "pipe2"); return; }

    const int64_t mix[] = {-EINTR, 3, -EINTR, 5, 1, -EINTR, 200};
    arm_writes(mix, 7);
    CHECK(llm_write_all(p[1], out, sizeof out) == 0, "EINTR + short writes complete");
    CHECK(read(p[0], in, sizeof in) == (ssize_t)sizeof out && memcmp(in, out, sizeof out) == 0,
          "bytes resumed at the right offsets after short writes");
    CHECK(w_calls == 8, "write calls: %d (7 scripted + 1 final)", w_calls);

    const int64_t zero[] = {0};
    arm_writes(zero, 1);
    CHECK(llm_write_all(p[1], out, 10) == -EIO, "zero-progress write -> -EIO");
    CHECK(w_calls == 1, "zero-progress does not retry (calls %d)", w_calls);

    const int64_t pipe_err[] = {7, -EPIPE};
    arm_writes(pipe_err, 2);
    CHECK(llm_write_all(p[1], out, sizeof out) == -EPIPE, "error after partial write is returned");
    CHECK(read(p[0], in, sizeof in) == 7 && memcmp(in, out, 7) == 0, "7 bytes delivered first");

    const int64_t bytewise[] = {1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1};
    arm_writes(bytewise, 20);
    CHECK(llm_put_u64(p[1], UINT64_MAX) == 0, "put_u64 one byte per write");
    ssize_t n = read(p[0], in, sizeof in);
    CHECK(n == 20 && memcmp(in, "18446744073709551615", 20) == 0, "put_u64 bytewise output");

    const int64_t eintr_only[] = {-EINTR, -EINTR, -EINTR};
    arm_writes(eintr_only, 3);
    CHECK(llm_puts(p[1], "ok") == 0, "puts survives repeated EINTR");
    CHECK(read(p[0], in, sizeof in) == 2 && memcmp(in, "ok", 2) == 0, "puts output after EINTR");
    close(p[0]);
    close(p[1]);
}

static void test_open_faults(const char *model, const char *dir) {
    LlmModel m;

    reset();
    openat_eintr = 3;
    CHECK(llm_model_open(model, &m) == LLM_OK, "open retries EINTR");
    CHECK(openat_calls == 4, "openat called %d times", openat_calls);
    CHECK(close_calls == 1 && last_closed_fd == last_opened_fd, "fd closed once after success");
    CHECK(m.map_base != NULL && m.dim == 288, "model usable after EINTR retries");
    llm_model_close(&m);

    reset();
    fstat_eintr = 2;
    CHECK(llm_model_open(model, &m) == LLM_OK, "open retries fstat EINTR");
    CHECK(fstat_calls == 3 && close_calls == 1, "fstat called %d times, close %d", fstat_calls,
          close_calls);
    llm_model_close(&m);

    reset();
    fstat_inject = -EIO;
    CHECK(llm_model_open(model, &m) == LLM_E_FSTAT, "fstat failure -> FSTAT");
    CHECK(llm_last_errno == EIO, "fstat errno recorded (%llu)", (unsigned long long)llm_last_errno);
    CHECK(close_calls == 1 && last_closed_fd == last_opened_fd, "fd closed after fstat failure");
    CHECK(mmap_calls == 0 && m.map_base == NULL, "no mmap after fstat failure");

    reset();
    mmap_inject = -ENOMEM;
    memset(&m, 0x5a, sizeof m);
    CHECK(llm_model_open(model, &m) == LLM_E_MMAP, "mmap failure -> MMAP");
    CHECK(m.dim == 0 && m.tok_emb == NULL && m.wcls == NULL, "no stale fields after mmap failure");
    CHECK(llm_last_errno == ENOMEM, "mmap errno recorded");
    CHECK(close_calls == 1 && last_closed_fd == last_opened_fd, "fd closed after mmap failure");
    CHECK(munmap_calls == 0 && m.map_base == NULL, "nothing unmapped or left mapped");

    char path[4096];
    if (snprintf(path, sizeof path, "%s/truncated_by_4.bin", dir) >= (int)sizeof path) return;
    reset();
    CHECK(llm_model_open(path, &m) == LLM_E_TRUNCATED, "parse failure -> TRUNCATED");
    CHECK(munmap_calls == 1 && munmap_addr == last_mmap_ret, "the failed mapping is unmapped");
    CHECK(munmap_len == (int64_t)m.file_size, "munmap length = file size (%lld)",
          (long long)munmap_len);
    CHECK(close_calls == 1 && m.map_base == NULL, "fd closed, map_base cleared");

    reset();
    CHECK(llm_model_open("/nonexistent/x.bin", &m) == LLM_E_OPEN, "open failure");
    CHECK(close_calls == 0 && mmap_calls == 0, "no close/mmap when open fails");
}

static void test_alloc_faults(const char *model) {
    LlmModel m;
    LlmState s;
    reset();
    if (llm_model_open(model, &m) != LLM_OK) { CHECK(0, "open"); return; }
    reset();
    mmap_inject = -ENOMEM;
    memset(&s, 0x5a, sizeof s);
    CHECK(llm_state_alloc(&m, m.seq_len, &s) == LLM_E_NOMEM, "state arena mmap failure");
    CHECK(llm_last_errno == ENOMEM && s.arena.base == NULL, "errno recorded, no arena");
    static const LlmState zero_state;
    CHECK(memcmp(&s, &zero_state, sizeof s) == 0,
          "state fully zero after mmap failure (total_bytes=%llu)", (unsigned long long)s.total_bytes);
    reset();
    CHECK(llm_state_alloc(&m, m.seq_len, &s) == LLM_OK, "state alloc after failure");
    llm_state_free(&s);
    CHECK(munmap_calls == 1, "state_free unmaps once");
    llm_model_close(&m);
}

extern int64_t call_with_misaligned_sp(const void *fn, int64_t a0, const void *a1, uint64_t a2);

/* The detector must notice a misaligned caller. The kernel may instead kill the
 * process (SP alignment checking), which also counts as detection, so the probe runs
 * in a child process. */
static void test_alignment_detector(void) {
    pid_t pid = fork();
    if (pid == 0) {
        int fd = open("/dev/null", O_WRONLY);
        misaligned_calls = 0;
        reset();
        call_with_misaligned_sp((const void *)sys_write, fd, "x", 1);
        _exit(misaligned_calls > 0 ? 0 : 1);
    }
    int status = 0;
    waitpid(pid, &status, 0);
    int detected = (WIFEXITED(status) && WEXITSTATUS(status) == 0) || WIFSIGNALED(status);
    CHECK(detected, "misaligned-sp detector did not fire (status 0x%x)", status);
}

/* Milestone 4: EAGAIN on a non-blocking fd waits in ppoll, then resumes. */
static void arm_ppoll(const int64_t *s, int n) {
    memcpy(pp_script, s, sizeof(int64_t) * (size_t)n);
    pp_len = n;
}

static void test_eagain(void) {
    static uint8_t out[1000], in[2000];
    int p[2];
    for (size_t i = 0; i < sizeof out; i++) out[i] = (uint8_t)(i * 7 + 3);
    if (pipe2(p, O_CLOEXEC) != 0) { CHECK(0, "pipe2"); return; }
    /* Non-blocking read end: if write_all gives up early, the check below fails
     * instead of the read waiting forever for bytes that never come. */
    fcntl(p[0], F_SETFL, fcntl(p[0], F_GETFL) | O_NONBLOCK);

    const int64_t mix[] = {-EAGAIN, 4, -EAGAIN, -EINTR, 10, -EAGAIN};
    arm_writes(mix, 6); /* ppoll passes through: the pipe is writable at once */
    CHECK(llm_write_all(p[1], out, sizeof out) == 0, "EAGAIN + EINTR + short writes complete");
    CHECK(read(p[0], in, sizeof in) == (ssize_t)sizeof out && memcmp(in, out, sizeof out) == 0,
          "bytes intact and in order after EAGAIN waits");
    CHECK(pp_calls == 3, "one ppoll per EAGAIN (calls %d)", pp_calls);

    const int64_t once[] = {-EAGAIN};
    arm_writes(once, 1);
    const int64_t pp_eintr[] = {-EINTR, -EINTR, 0};
    arm_ppoll(pp_eintr, 3);
    CHECK(llm_write_all(p[1], out, 10) == 0 && pp_calls == 3, "ppoll EINTR retried (calls %d)", pp_calls);
    CHECK(read(p[0], in, sizeof in) == 10 && memcmp(in, out, 10) == 0, "output after ppoll EINTR");

    arm_writes(once, 1);
    const int64_t pp_err[] = {-EBADF};
    arm_ppoll(pp_err, 1);
    CHECK(llm_write_all(p[1], out, 10) == -EBADF && w_calls == 1, "ppoll error returned, write not retried");
    close(p[0]);
    close(p[1]);

    /* Real kernel: 256 KiB into a non-blocking pipe that a child starts draining only
     * after 300 ms, so the pipe fills and write really returns EAGAIN. */
    static uint8_t big[256 * 1024];
    for (size_t i = 0; i < sizeof big; i++) big[i] = (uint8_t)(i * 31 + (i >> 9));
    if (pipe2(p, O_CLOEXEC) != 0) { CHECK(0, "pipe2"); return; }
    fflush(stdout);
    pid_t pid = fork();
    if (pid == 0) {
        close(p[1]);
        usleep(300000);
        static uint8_t got[sizeof big];
        size_t have = 0;
        ssize_t r;
        while ((r = read(p[0], got + have, sizeof got - have)) > 0) have += (size_t)r;
        _exit(have == sizeof big && memcmp(got, big, sizeof big) == 0 ? 0 : 1);
    }
    close(p[0]);
    fcntl(p[1], F_SETFL, fcntl(p[1], F_GETFL) | O_NONBLOCK);
    reset();
    int64_t wr = llm_write_all(p[1], big, sizeof big);
    close(p[1]);
    int status = 0;
    waitpid(pid, &status, 0);
    CHECK(wr == 0, "real non-blocking pipe: write_all returned %lld", (long long)wr);
    CHECK(WIFEXITED(status) && WEXITSTATUS(status) == 0, "reader got all 256 KiB intact (status 0x%x)", status);
    CHECK(w_eagain_seen > 0 && pp_calls >= w_eagain_seen, "real EAGAIN observed and waited on (%d EAGAIN, %d ppoll)",
          w_eagain_seen, pp_calls);
}

int main(int argc, char **argv) {
    if (argc != 3) return 2;
    test_alignment_detector();
    misaligned_calls = 0;
    test_write_faults();
    test_eagain();
    test_open_faults(argv[1], argv[2]);
    test_alloc_faults(argv[1]);
    CHECK(misaligned_calls == 0, "%d syscall-wrapper calls made with a misaligned sp",
          misaligned_calls);
    printf("fault-injection tests: %d passed, %d failed\n", g_pass, g_fail);
    return g_fail ? 1 : 0;
}
