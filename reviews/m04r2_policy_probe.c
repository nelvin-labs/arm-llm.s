/* Independent round-2 policy boundary tests. Dev-only; all state changes in children. */
#define _GNU_SOURCE
#include <errno.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>
#include "llm_api.h"

#define BUS_BIT (UINT64_C(1) << (SIGBUS - 1))
extern int64_t __real_sys_rt_sigaction(uint64_t, const void *, void *, uint64_t);
extern int64_t __real_sys_rt_sigprocmask(uint64_t, const uint64_t *, uint64_t *, uint64_t);
static unsigned sequence, sa_calls, spm_calls, fail_at, bad;
static int injected_errno;
int64_t __wrap_sys_rt_sigaction(uint64_t sig, const uint64_t *act, void *old, uint64_t size) {
    uintptr_t sp;
    __asm__ volatile("mov %0, sp" : "=r"(sp));
    sequence++;
    sa_calls++;
    unsigned slot = (sa_calls - 1) % 2;
    if ((sp & 15) || size != 8 || old || !act) bad++;
    if (act && (act[1] || act[2] || act[3])) bad++;
    if (sig != (uint64_t)(slot ? SIGBUS : SIGPIPE) ||
        (act && act[0] != (slot ? (uintptr_t)llm_sigbus_handler : 1))) bad++;
    if (sequence == fail_at) return -injected_errno;
    return __real_sys_rt_sigaction(sig, act, old, size);
}
int64_t __wrap_sys_rt_sigprocmask(uint64_t how, const uint64_t *set, uint64_t *old, uint64_t size) {
    uintptr_t sp;
    __asm__ volatile("mov %0, sp" : "=r"(sp));
    sequence++;
    spm_calls++;
    if ((sp & 15) || how != SIG_UNBLOCK || !set || (set && *set != BUS_BIT) || old || size != 8) bad++;
    if (sequence == fail_at) return -injected_errno;
    return __real_sys_rt_sigprocmask(how, set, old, size);
}
static uint64_t invoke(void) {
    uint64_t out[4];
    const uint64_t args[8] = {0};
    const double fp[8] = {0};
    abi_violations = 0;
    abi_call_regs(llm_signals_init, args, fp, out);
    if (abi_violations) _exit(90);
    return out[0];
}
static int child_case(unsigned mode) {
    const uint64_t masks[] = {0, BUS_BIT, BUS_BIT | (UINT64_C(1) << (SIGUSR1-1)),
                             BUS_BIT | (UINT64_C(1) << 48), UINT64_MAX};
    if (mode < 5) {
        uint64_t requested = masks[mode], before = 0, after = 0;
        if (__real_sys_rt_sigprocmask(SIG_SETMASK, &requested, NULL, 8) ||
            __real_sys_rt_sigprocmask(SIG_SETMASK, NULL, &before, 8) ||
            signal(SIGINT, SIG_IGN) == SIG_ERR) return 2;
        if (mode < 4 && before != requested) return 7; /* prove high-bit setup took effect */
        for (int repeat = 0; repeat < 2; repeat++) {
            if (invoke() != LLM_OK || __real_sys_rt_sigprocmask(SIG_SETMASK, NULL, &after, 8)) return 3;
            if (after != (before & ~BUS_BIT)) return 4;
        }
        struct sigaction sa;
        if (sigaction(SIGINT, NULL, &sa)) return 5;
        int okay = sa.sa_handler == SIG_IGN && sa_calls == 4 && spm_calls == 2 && !bad;
        printf("mask[%u] before=%016llx after=%016llx two initializations, exact preservation, SIGINT-ignore, arguments, ABI: %s\n",
               mode, (unsigned long long)before, (unsigned long long)after, okay ? "PASS" : "FAIL");
        return !okay;
    }
    if (mode == 5) {
        uint64_t set = BUS_BIT;
        if (__real_sys_rt_sigprocmask(SIG_BLOCK, &set, NULL, 8) || kill(getpid(), SIGBUS)) return 2;
        (void)invoke(); /* Must not return: pending SIGBUS delivered to installed handler. */
        return 6;
    }
    const int errors[] = {EACCES, EPERM, EINVAL, ENOMEM};
    unsigned index = mode - 6;
    fail_at = index / 4 + 1;
    injected_errno = errors[index % 4];
    llm_last_errno = 0;
    uint64_t r = invoke();
    unsigned expected_sa = fail_at == 1 ? 1 : 2;
    int okay = r == LLM_E_SIGNAL && llm_last_errno == (uint64_t)injected_errno &&
        sequence == fail_at && sa_calls == expected_sa && spm_calls == (fail_at == 3) && !bad;
    printf("policy failure call=%u injected=%d status=%llu errno=%llu stops-at-failure, arguments, ABI: %s\n",
           fail_at, injected_errno, (unsigned long long)r,
           (unsigned long long)llm_last_errno, okay ? "PASS" : "FAIL");
    return !okay;
}
int main(void) {
    static const char expected[] = "arm-llm: error: bus error (SIGBUS): a mapped model or tokenizer file was "
        "truncated or became unreadable while in use\n";
    unsigned passed = 0;
    for (unsigned mode = 0; mode < 18; mode++) {
        char path[] = "/tmp/m04r2-err-XXXXXX";
        int fd = mkstemp(path);
        if (fd < 0) return 2;
        unlink(path);
        fflush(NULL);
        pid_t pid = fork();
        if (pid < 0) return 2;
        if (!pid) {
            if (dup2(fd, 2) < 0) _exit(91);
            int r = child_case(mode);
            fflush(NULL);
            _exit(r);
        }
        int st = 0, timeout = 1;
        for (unsigned tick = 0; tick < 500; tick++) {
            pid_t done = waitpid(pid, &st, WNOHANG);
            if (done < 0) return 2;
            if (done == pid) { timeout = 0; break; }
            usleep(10000);
        }
        if (timeout && (kill(pid, SIGKILL) || waitpid(pid, &st, 0) != pid)) return 2;
        if (lseek(fd, 0, SEEK_SET) < 0) return 2;
        char err[2048] = {0};
        ssize_t n = read(fd, err, sizeof err - 1);
        if (n < 0) return 2;
        close(fd);
        int okay = !timeout && WIFEXITED(st) && WEXITSTATUS(st) == (mode == 5 ? 1 : 0) &&
            (mode != 5 || !strcmp(err, expected));
        if (!okay) fprintf(stderr, "FAIL mode=%u status=%x timeout=%d stderr=%s\n", mode, st, timeout, err);
        else passed++;
        if (mode == 5) printf("pending blocked SIGBUS: handler installed before unblock, exact diagnostic, exit 1: %s\n", okay ? "PASS" : "FAIL");
    }
    printf("INDEPENDENT_POLICY_CASES=%u/18\n", passed);
    return passed != 18;
}
