// Raw Linux AArch64 syscall wrappers. Arguments arrive in x0-x5 per AAPCS64 and are
// passed straight to the kernel; the result (or -errno) is returned in x0. No retry
// logic here: callers decide how to treat EINTR and partial transfers.

.include "defs.inc"

.text

.macro SYSCALL name, nr
FUNC \name
    mov     x8, #\nr
    svc     #0
    ret
ENDFUNC \name
.endm

SYSCALL sys_openat,     SYS_openat      // (dirfd, path, flags, mode)
SYSCALL sys_close,      SYS_close       // (fd)
SYSCALL sys_read,       SYS_read        // (fd, buf, count)
SYSCALL sys_write,      SYS_write       // (fd, buf, count)
SYSCALL sys_fstat,      SYS_fstat       // (fd, struct stat *)
SYSCALL sys_mmap,       SYS_mmap        // (addr, len, prot, flags, fd, off)
SYSCALL sys_munmap,     SYS_munmap      // (addr, len)
SYSCALL sys_clock_gettime, SYS_clock_gettime  // (clockid, struct timespec *)
SYSCALL sys_ppoll,      SYS_ppoll       // (fds, nfds, timeout, sigmask, sigsetsize)
SYSCALL sys_rt_sigaction, SYS_rt_sigaction    // (sig, act, oldact, sigsetsize)
SYSCALL sys_rt_sigprocmask, SYS_rt_sigprocmask // (how, set, oldset, sigsetsize)

// sys_exit_group(status): never returns.
FUNC sys_exit_group
    mov     x8, #SYS_exit_group
    svc     #0
    b       sys_exit_group
ENDFUNC sys_exit_group

// Last syscall errno recorded by higher-level modules (0 = none).
.bss
.p2align 3
.global llm_last_errno
llm_last_errno:
    .skip   8
