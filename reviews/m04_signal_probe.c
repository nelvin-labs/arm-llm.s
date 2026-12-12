/* Independent dev-only reproduction: compile against the exact candidate objects.
 * All blocked signals and destructive fixture operations are confined to children.
 */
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

static const char expected[] = "arm-llm: error: bus error (SIGBUS): a mapped model or tokenizer file was "
    "truncated or became unreadable while in use\n";
static uint64_t result[4];
static const double fp[8];
static uint64_t call(const void *fn, const uint64_t args[8]) {
    abi_violations = 0;
    abi_call_regs(fn, args, fp, result);
    if (abi_violations) _exit(90);
    return result[0];
}
#define CALL(fn, ...) call((const void *)(fn), (const uint64_t[8]){__VA_ARGS__})
#define P(x) ((uint64_t)(uintptr_t)(x))

int main(void) {
    const char *names[] = {"no-policy", "normal-policy", "blocked-before-init", "unblock-after-init"};
    int observed_defect = 0;
    for (int mode = 0; mode < 4; mode++) {
        char path[] = "/tmp/m04-sigbus-XXXXXX", epath[] = "/tmp/m04-stderr-XXXXXX";
        int fd = mkstemp(path), efd = mkstemp(epath);
        long page = sysconf(_SC_PAGESIZE);
        if (fd < 0 || efd < 0 || page <= 0 || ftruncate(fd, 4 * page)) return 2;
        unlink(epath);
        fflush(NULL);
        pid_t pid = fork();
        if (pid < 0) return 2;
        if (!pid) {
            if (dup2(efd, STDERR_FILENO) < 0) _exit(91);
            sigset_t mask;
            sigemptyset(&mask);
            sigaddset(&mask, SIGBUS);
            if (mode >= 2 && sigprocmask(SIG_BLOCK, &mask, NULL)) _exit(92);
            if (mode && CALL(llm_signals_init) != LLM_OK) _exit(93);
            sigset_t actual;
            if (sigprocmask(SIG_SETMASK, NULL, &actual)) _exit(94);
            dprintf(STDOUT_FILENO, "%s: init=%s SIGBUS-blocked-after-init=%d ABI=preserved\n",
                    names[mode], mode ? "OK" : "not-called", sigismember(&actual, SIGBUS));
            if (mode == 3 && sigprocmask(SIG_UNBLOCK, &mask, NULL)) _exit(95);
            uint64_t mf[2] = {0};
            if (CALL(llm_map_file, P(path), 1, P(mf)) != LLM_OK) _exit(96);
            if (ftruncate(fd, 0)) _exit(97);
            volatile const unsigned char *ptr = (const void *)(uintptr_t)mf[0];
            (void)ptr[2 * page];
            _exit(98);
        }
        int st = 0, timed_out = 1;
        for (int ticks = 0; ticks < 500; ticks++) {
            pid_t done = waitpid(pid, &st, WNOHANG);
            if (done == pid) { timed_out = 0; break; }
            if (done < 0) return 2;
            usleep(10000);
        }
        if (timed_out) {
            if (kill(pid, SIGKILL) || waitpid(pid, &st, 0) != pid) return 2;
        }
        if (lseek(efd, 0, SEEK_SET) < 0) return 2;
        char err[2048] = {0};
        ssize_t n = read(efd, err, sizeof err - 1);
        if (n < 0) return 2;
        int exact = strcmp(err, expected) == 0;
        printf("%s: exit=%d signal=%d watchdog-timeout=%d exact-diagnostic=%d stderr=%s\n", names[mode],
               WIFEXITED(st) ? WEXITSTATUS(st) : -1,
               WIFSIGNALED(st) ? WTERMSIG(st) : 0, timed_out, exact, n ? err : "<empty>");
        int normal = WIFEXITED(st) && WEXITSTATUS(st) == 1 && exact;
        int died_bus = WIFSIGNALED(st) && WTERMSIG(st) == SIGBUS && !exact;
        if ((mode == 0 && !died_bus) || ((mode == 1 || mode == 3) && !normal)) return 3;
        if (mode == 2 && !normal) observed_defect = 1;
        close(fd);
        close(efd);
        unlink(path);
    }
    printf("BLOCKED_SIGBUS_POLICY_VIOLATION=%d\n", observed_defect);
    return observed_defect ? 1 : 0;
}
