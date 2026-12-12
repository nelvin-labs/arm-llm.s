/* Reader disconnects while write_all is waiting on a genuinely full pipe. */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <sys/wait.h>
#include <unistd.h>
#include "llm_api.h"

extern int64_t __real_sys_write(uint64_t, const void *, uint64_t);
extern int64_t __real_sys_ppoll(struct pollfd *, uint64_t, const void *, const void *, uint64_t);
static unsigned writes, again, polls, bad;
static short revents;
int64_t __wrap_sys_write(uint64_t fd, const void *ptr, uint64_t n) {
    writes++;
    int64_t r = __real_sys_write(fd, ptr, n);
    if (r == -EAGAIN) again++;
    return r;
}
int64_t __wrap_sys_ppoll(struct pollfd *p, uint64_t n, const void *timeout, const void *mask, uint64_t size) {
    uintptr_t sp;
    __asm__ volatile("mov %0, sp" : "=r"(sp));
    polls++;
    if ((sp & 15) || n != 1 || timeout || mask || size || p->events != POLLOUT || p->revents) bad++;
    int64_t r = __real_sys_ppoll(p, n, timeout, mask, size);
    revents = p->revents;
    return r;
}
static uint64_t out[4];
static uint64_t acall(const void *fn, uint64_t a, uint64_t b, uint64_t c) {
    const uint64_t args[8] = {a,b,c};
    const double fp[8] = {0};
    abi_violations = 0;
    abi_call_regs(fn, args, fp, out);
    if (abi_violations) _exit(90);
    return out[0];
}
int main(void) {
    if (acall(llm_signals_init, 0, 0, 0) != LLM_OK) return 2;
    int p[2];
    if (pipe2(p, O_NONBLOCK)) return 2;
    static char bytes[4096];
    while (write(p[1], bytes, sizeof bytes) > 0) {}
    if (errno != EAGAIN) return 2;
    pid_t pid = fork();
    if (pid < 0) return 2;
    if (!pid) { close(p[1]); usleep(300000); close(p[0]); _exit(0); }
    close(p[0]);
    int64_t r = (int64_t)acall(llm_write_all, p[1], (uintptr_t)bytes, 1);
    close(p[1]);
    int st;
    if (waitpid(pid, &st, 0) != pid) return 2;
    int okay = r == -EPIPE && again >= 1 && polls == 1 && writes == 2 &&
        (revents & POLLERR) && !bad && WIFEXITED(st) && !WEXITSTATUS(st);
    printf("full nonblocking pipe, delayed reader disconnect: result=%lld writes=%u EAGAIN=%u ppoll=%u revents=0x%x layout/alignment-errors=%u ABI=preserved %s\n",
           (long long)r, writes, again, polls, (unsigned short)revents, bad, okay ? "PASS" : "FAIL");
    return !okay;
}
