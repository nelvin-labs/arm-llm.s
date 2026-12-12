// Milestone 0 smoke test: direct Linux AArch64 syscalls only, no libc.
// write(1, msg, msg_len) then exit(0). AAPCS64-compliant entry point.

.global _start
.text

_start:
    mov  x0, 1              // fd = stdout
    adr  x1, msg            // buf
    mov  x2, msg_len        // count
    mov  x8, 64             // syscall: write
    svc  #0

    mov  x0, 0              // exit status
    mov  x8, 93             // syscall: exit
    svc  #0

.data
msg:
    .ascii "Milestone 0 smoke test: AArch64 syscalls OK\n"
msg_len = . - msg
