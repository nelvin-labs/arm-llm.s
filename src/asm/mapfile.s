// Read-only file mapping shared by the model and tokenizer loaders.
//
// llm_map_file(path, min_size, out) -> status; out = {base, size} (MF_*)
//   Opens path with O_RDONLY|O_CLOEXEC|O_NONBLOCK|O_NOCTTY. O_NONBLOCK means a FIFO
//   cannot block the open before fstat rejects it; it does nothing for regular files.
//   EINTR is retried for openat and fstat. The file must be regular and at least
//   min_size (>= 1) bytes. The whole file is mapped PROT_READ, MAP_PRIVATE. The fd is
//   closed on every path after a successful open, exactly once (close is never
//   retried: on Linux the fd is gone even when close reports EINTR). On failure
//   out = {0, 0}. Syscall failures record errno in llm_last_errno.

.include "defs.inc"

.equ MF_FRAME, 48 + STAT_BYTES
.equ MF_STAT,  48

.text

FUNC llm_map_file
    stp     x29, x30, [sp, #-MF_FRAME]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    mov     x19, x0                 // path, later the status
    mov     x20, x2                 // out
    mov     x22, x1                 // min_size, later the file size
    LA      x9, llm_last_errno
    str     xzr, [x9]
    stp     xzr, xzr, [x20, #MF_BASE]

1:  mov     x0, #AT_FDCWD
    mov     x1, x19
    movz    x2, #((O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOCTTY) & 0xffff)
    movk    x2, #((O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOCTTY) >> 16), lsl #16
    mov     x3, #0
    bl      sys_openat
    cmn     x0, #EINTR
    b.eq    1b
    tbnz    x0, #63, .Lmf_open_fail
    mov     x21, x0                 // fd

    // fstat(2) does not document EINTR, but FUSE/NFS can return it; retrying is free.
    // mmap(2) has no EINTR case and is not retried.
2:  mov     x0, x21
    add     x1, sp, #MF_STAT
    bl      sys_fstat
    cmn     x0, #EINTR
    b.eq    2b
    tbnz    x0, #63, .Lmf_fstat_fail
    ldr     w9, [sp, #(MF_STAT + STAT_MODE)]
    and     w9, w9, #S_IFMT
    cmp     w9, #S_IFREG
    b.ne    .Lmf_not_regular
    ldr     x9, [sp, #(MF_STAT + STAT_SIZE)]
    cmp     x9, x22
    b.lt    .Lmf_too_small
    mov     x22, x9

    mov     x0, #0
    mov     x1, x22
    mov     x2, #PROT_READ
    mov     x3, #MAP_PRIVATE
    mov     x4, x21
    mov     x5, #0
    bl      sys_mmap
    cmn     x0, #4095
    b.hs    .Lmf_mmap_fail
    stp     x0, x22, [x20, #MF_BASE]
    mov     x19, #LLM_OK
    b       .Lmf_close

.Lmf_open_fail:
    neg     x0, x0
    LA      x9, llm_last_errno
    str     x0, [x9]
    mov     x0, #LLM_E_OPEN
    b       .Lmf_out
.Lmf_fstat_fail:
    neg     x0, x0
    LA      x9, llm_last_errno
    str     x0, [x9]
    mov     x19, #LLM_E_FSTAT
    b       .Lmf_close
.Lmf_not_regular:
    mov     x19, #LLM_E_NOT_REGULAR
    b       .Lmf_close
.Lmf_too_small:
    mov     x19, #LLM_E_TOO_SMALL
    b       .Lmf_close
.Lmf_mmap_fail:
    neg     x0, x0
    LA      x9, llm_last_errno
    str     x0, [x9]
    mov     x19, #LLM_E_MMAP
.Lmf_close:
    mov     x0, x21
    bl      sys_close
    mov     x0, x19
.Lmf_out:
    ldp     x21, x22, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #MF_FRAME
    ret
ENDFUNC llm_map_file
