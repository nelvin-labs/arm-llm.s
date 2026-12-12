#!/usr/bin/env bash
# Peak RSS under qemu-aarch64 user-mode emulation, via GNU time (max RSS of the QEMU
# host process). That figure includes QEMU's own footprint (translator, code cache), so
# it is an UPPER BOUND on guest memory and not a Raspberry Pi measurement. The smoke
# binary, which touches almost no memory, serves as the QEMU-overhead baseline.
#   measure_rss.sh <rss_probe> <arm-llm> <stories15M.bin>
set -euo pipefail
PROBE="$1" BIN="$2" MODEL="$3"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
QEMU=(qemu-aarch64 -cpu cortex-a53)

# Target: Raspberry Pi 3 Model A+, 512 MB RAM shared with the OS and the GPU split.
# Engine budget 128 MiB (CLAUDE.md, "Target hardware"); the QEMU figure includes ~8 MiB
# of QEMU itself, so passing here is necessary, not sufficient.
LIMIT_KIB=$((128 * 1024))

# rss_kib <out-file> <cmd...>: the command must exit 0; prints its peak RSS in KiB.
rss_kib() {
    local out="$1"; shift
    /usr/bin/time -f '%M' -o "$out" "${QEMU[@]}" "$@" >/dev/null 2>"$out.err" ||
        { echo "RSS MEASUREMENT FAILED: '$*' exited non-zero: $(cat "$out.err")" >&2; exit 1; }
    grep -qE '^[0-9]+$' "$out" || { echo "RSS MEASUREMENT FAILED: no figure for '$*'" >&2; exit 1; }
    cat "$out"
}

T="$(mktemp)"
trap 'rm -f "$T" "$T.err"' EXIT
make -s -C "$ROOT" build/smoke >/dev/null
TOK="$(cd "$(dirname "$MODEL")" && pwd)/llama2.c/tokenizer.bin"
base=$(rss_kib "$T" "$ROOT/build/smoke")
loader=$(rss_kib "$T" "$BIN" "$MODEL" --info)
probe=$(rss_kib "$T" "$PROBE" "$MODEL")
gen=$(rss_kib "$T" "$BIN" "$MODEL" -z "$TOK" -t 0 -n 32 -i "Once upon a time")

printf '%-58s %8s KiB (%6.1f MiB)\n' \
    "QEMU baseline (smoke binary)" "$base" "$(echo "$base/1024" | bc -l)" \
    "arm-llm --info: load+validate+alloc (weights untouched)" "$loader" "$(echo "$loader/1024" | bc -l)" \
    "rss_probe: every weight + state page touched" "$probe" "$(echo "$probe/1024" | bc -l)" \
    "arm-llm generating 32 tokens (ctx 256, real workload)" "$gen" "$(echo "$gen/1024" | bc -l)"
printf '%-58s %8s KiB (%6.1f MiB)\n' "generation working set above baseline (approx.)" \
    "$((gen - base))" "$(echo "($gen-$base)/1024" | bc -l)"
for v in "$probe" "$gen"; do
    if [ "$v" -ge "$LIMIT_KIB" ]; then
        echo "RSS GATE FAILED: peak $v KiB >= limit $LIMIT_KIB KiB (128 MiB)" >&2
        exit 1
    fi
done
echo "RSS gate passed: touched peak (incl. QEMU overhead) < 128 MiB. Native Pi 3 A+: measured separately on the board (PROGRESS.md)."
