/* Independent syscall-boundary checks; dev-only. */
#define _GNU_SOURCE
#include <errno.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/wait.h>
#include <unistd.h>
#include "llm_api.h"

extern int64_t __real_sys_rt_sigaction(uint64_t, const void *, void *, uint64_t);
static unsigned calls, fail_at, bad;
int64_t __wrap_sys_rt_sigaction(uint64_t sig, const uint64_t *act, void *old, uint64_t size) {
    uintptr_t sp;
    __asm__ volatile("mov %0, sp" : "=r"(sp));
    calls++;
    if ((sp & 15) || size != 8 || old || !act) bad++;
    if (act && (act[1] || act[2] || act[3])) bad++;
    if (calls == 1 && (sig != SIGPIPE || act[0] != 1)) bad++;
    if (calls == 2 && (sig != SIGBUS || act[0] != (uintptr_t)llm_sigbus_handler)) bad++;
    if (calls == fail_at) return -EACCES;
    return __real_sys_rt_sigaction(sig, act, old, size);
}

int main(void) {
    int failures = 0;
    for (unsigned mode = 0; mode <= 2; mode++) {
        fflush(NULL);
        pid_t pid = fork();
        if (pid < 0) return 2;
        if (!pid) {
            uint64_t out[4] = {0};
            const uint64_t args[8] = {0};
            const double fp[8] = {0};
            fail_at = mode;
            /* Model a launcher with ignored SIGINT; only children are changed. */
            if (signal(SIGINT, SIG_IGN) == SIG_ERR) _exit(2);
            llm_last_errno = 0;
            abi_violations = 0;
            abi_call_regs(llm_signals_init, args, fp, out);
            struct sigaction sa;
            if (sigaction(SIGINT, NULL, &sa)) _exit(3);
            int expected_calls = mode == 1 ? 1 : 2;
            int okay = out[0] == (mode ? LLM_E_SIGNAL : LLM_OK) &&
                llm_last_errno == (mode ? EACCES : 0) && calls == (unsigned)expected_calls &&
                !bad && !abi_violations && sa.sa_handler == SIG_IGN;
            printf("rt_sigaction fail-at=%u: status=%llu errno=%llu calls=%u argument/layout/alignment-errors=%u ABI-mask=%llu SIGINT-still-ignored=%d %s\n",
                   mode, (unsigned long long)out[0], (unsigned long long)llm_last_errno, calls,
                   bad, (unsigned long long)abi_violations, sa.sa_handler == SIG_IGN, okay ? "PASS" : "FAIL");
            fflush(NULL);
            _exit(!okay);
        }
        int st;
        if (waitpid(pid, &st, 0) != pid) return 2;
        if (!WIFEXITED(st) || WEXITSTATUS(st)) failures++;
    }
    printf("SYSCALL_BOUNDARY_FAILURES=%d\n", failures);
    return !!failures;
}
