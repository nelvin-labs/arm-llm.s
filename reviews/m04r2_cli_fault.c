/* Dev-only link substitution for the added startup syscall. No runtime library. */
long __wrap_sys_rt_sigprocmask(long how, const void *set, void *old, unsigned long size) {
    (void)how; (void)set; (void)old; (void)size;
    return -1; /* raw -EPERM */
}
