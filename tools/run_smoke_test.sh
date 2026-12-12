#!/usr/bin/env bash
# Milestone 0 gate: runs the smoke binary under qemu-aarch64 -cpu cortex-a53 and asserts
# its exact stdout bytes and exit status, that it is an AArch64 ELF, and that it has no
# dynamic section, NEEDED entries or INTERP segment. Missing evidence is a failure: if
# QEMU cannot provide the cortex-a53 model, or an inspection tool fails, the gate fails.
#   run_smoke_test.sh [binary]
set -euo pipefail
export LC_ALL=C

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="${1:-$ROOT/build/smoke}"
EXPECTED_EXIT=0
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
printf 'Milestone 0 smoke test: AArch64 syscalls OK\n' >"$TMP/expected"

fail() { echo "SMOKE TEST FAILED: $1" >&2; exit 1; }

command -v qemu-aarch64 >/dev/null || fail "qemu-aarch64 not found on PATH"
command -v readelf >/dev/null || fail "readelf not found on PATH"
[ -x "$BIN" ] || fail "binary not found or not executable: $BIN"

# QEMU linux-user exits 1 after printing its CPU list (QEMU 8.2), so the exit status of
# `-cpu help` says nothing either way. Require the listing itself. The binary is then
# always run with -cpu cortex-a53, so a QEMU without that model fails at execution.
# Output is captured before matching: piping into `grep -q` under pipefail can SIGPIPE
# the producer.
qemu-aarch64 -cpu help >"$TMP/cpus" 2>&1 || true
grep -q '^Available CPUs:' "$TMP/cpus" ||
    fail "qemu-aarch64 -cpu help produced no CPU list: $(head -c 300 "$TMP/cpus")"
grep -qE '^[[:space:]]*cortex-a53[[:space:]]*$' "$TMP/cpus" ||
    fail "this QEMU does not offer -cpu cortex-a53; refusing to test on another CPU model"

set +e
qemu-aarch64 -cpu cortex-a53 "$BIN" >"$TMP/stdout"
ACTUAL_EXIT=$?
set -e
[ "$ACTUAL_EXIT" -eq "$EXPECTED_EXIT" ] || fail "exit code: expected $EXPECTED_EXIT, got $ACTUAL_EXIT"
cmp -s "$TMP/stdout" "$TMP/expected" ||
    fail "stdout mismatch: got $(od -An -c "$TMP/stdout" | tr -s ' ' | head -c 300)"

inspect() { # inspect <flag> <output-file>: readelf must succeed; its output is checked after
    readelf "$1" "$BIN" >"$2" 2>&1 || fail "readelf $1 failed (exit $?): $(head -c 300 "$2")"
}
inspect -h "$TMP/hdr"
inspect -d "$TMP/dyn"
inspect -l "$TMP/phdr"
grep -qE '^[[:space:]]*Machine:[[:space:]]+AArch64$' "$TMP/hdr" || fail "readelf -h does not report AArch64"
grep -q 'There is no dynamic section in this file' "$TMP/dyn" ||
    fail "binary has a dynamic section: $(grep -m3 -E 'NEEDED|Dynamic' "$TMP/dyn" || true)"
if grep -qE '^[[:space:]]*INTERP[[:space:]]' "$TMP/phdr"; then
    fail "readelf -l reports an INTERP program header (dynamic loader present)"
fi
grep -qE '^[[:space:]]*LOAD[[:space:]]' "$TMP/phdr" || fail "readelf -l shows no LOAD segment"

echo "SMOKE TEST PASSED"
echo "  qemu cpu model : -cpu cortex-a53"
echo "  exit code      : $ACTUAL_EXIT"
echo "  stdout         : $(cat "$TMP/stdout")"
