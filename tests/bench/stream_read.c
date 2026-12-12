/* Milestone 5, step 0: roofline probe (test-only, never part of the production binary).
 *
 * How fast can one simple loop read a large block of memory on this core? It reads a
 * buffer far bigger than the caches with 128-bit NEON loads and sums it, with and
 * without software prefetch at several distances. The result is an indication of the
 * headroom for streaming the model's weights, not an absolute ceiling.
 *
 *   stream_read [mebibytes (default 64)] [repeats (default 7)]
 *
 * Build (in WSL):  aarch64-linux-gnu-gcc -static -O2 -mcpu=cortex-a53 \
 *                      -o build/bench/stream_read tests/bench/stream_read.c
 * The buffer start is deliberately 4 mod 16 to match the model's mapped weights,
 * which are only 4-byte aligned (an unaligned run is also reported). */
#define _GNU_SOURCE
#include <arm_neon.h>
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

static double now(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (double)t.tv_sec + 1e-9 * (double)t.tv_nsec;
}

#define KERNEL(NAME, PF)                                                                 \
    static float NAME(const float *p, size_t n) {                                        \
        float32x4_t a0 = vdupq_n_f32(0), a1 = a0, a2 = a0, a3 = a0;                      \
        for (size_t i = 0; i + 16 <= n; i += 16) {                                       \
            PF;                                                                          \
            a0 = vaddq_f32(a0, vld1q_f32(p + i));                                        \
            a1 = vaddq_f32(a1, vld1q_f32(p + i + 4));                                    \
            a2 = vaddq_f32(a2, vld1q_f32(p + i + 8));                                    \
            a3 = vaddq_f32(a3, vld1q_f32(p + i + 12));                                   \
        }                                                                                \
        return vaddvq_f32(vaddq_f32(vaddq_f32(a0, a1), vaddq_f32(a2, a3)));              \
    }

#define PREFETCH(BYTES) __builtin_prefetch((const char *)(p + i) + (BYTES), 0, 0)
KERNEL(rd_plain, (void)0)
KERNEL(rd_pf128, PREFETCH(128))
KERNEL(rd_pf256, PREFETCH(256))
KERNEL(rd_pf512, PREFETCH(512))
KERNEL(rd_pf1024, PREFETCH(1024))

typedef float (*Fn)(const float *, size_t);

#define MAX_REPS 64
#define MAX_MIB 1024

/* Review M05-06: both arguments are validated before any use. A count outside 1..64
 * repeats or 1..1024 MiB, or anything that is not a plain decimal number, is rejected
 * with status 2, so the sorting loop can never index past t[MAX_REPS - 1] and the size
 * arithmetic cannot overflow. */
static int parse_arg(const char *s, long lo, long hi, long *out) {
    char *end;
    errno = 0;
    long v = strtol(s, &end, 10);
    if (errno || end == s || *end || v < lo || v > hi) return 0;
    *out = v;
    return 1;
}

int main(int argc, char **argv) {
    long mib_l = 64, reps_l = 7;
    if (argc > 3 || (argc > 1 && !parse_arg(argv[1], 1, MAX_MIB, &mib_l)) ||
        (argc > 2 && !parse_arg(argv[2], 1, MAX_REPS, &reps_l))) {
        fprintf(stderr, "usage: %s [mebibytes 1..%d (default 64)] [repeats 1..%d (default 7)]\n", argv[0], MAX_MIB,
                MAX_REPS);
        return 2;
    }
    size_t mib = (size_t)mib_l;
    int reps = (int)reps_l;
    size_t n = mib * 1024 * 1024 / 4;
    char *raw = aligned_alloc(4096, mib * 1024 * 1024 + 8192);
    if (!raw) { perror("alloc"); return 1; }
    memset(raw, 1, mib * 1024 * 1024 + 8192);
    struct { const char *name; Fn fn; } v[] = {{"plain", rd_plain},  {"prefetch 128B", rd_pf128},
                                                {"prefetch 256B", rd_pf256}, {"prefetch 512B", rd_pf512},
                                                {"prefetch 1024B", rd_pf1024}};
    printf("buffer %zu MiB, %d repeats; GB/s = 1e9 bytes/s; best / median\n", mib, reps);
    for (int align = 0; align < 2; align++) {
        const float *base = (const float *)(raw + (align ? 4 : 0));
        printf("-- start address %s 16\n", align ? "4 mod" : "0 mod");
        for (size_t k = 0; k < sizeof v / sizeof v[0]; k++) {
            double t[MAX_REPS], sink = 0;
            for (int r = 0; r < reps; r++) {
                double t0 = now();
                sink += v[k].fn(base, n - 16);
                t[r] = now() - t0;
            }
            for (int a = 0; a < reps; a++)           /* sort ascending */
                for (int b = a + 1; b < reps; b++)
                    if (t[b] < t[a]) { double x = t[a]; t[a] = t[b]; t[b] = x; }
            double bytes = (double)(n - 16) * 4.0;
            printf("%-16s %6.3f / %6.3f   (checksum %g)\n", v[k].name, bytes / t[0] / 1e9,
                   bytes / t[reps / 2] / 1e9, sink);
        }
    }
    free(raw);
    return 0;
}
