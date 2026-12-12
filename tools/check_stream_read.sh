#!/bin/bash
# Review M05-06: bounded cases for the dev-only roofline probe tests/bench/stream_read.c.
# Builds it with bounds checking (UBSan, trap on error) and runs it under QEMU on 1 MiB:
# repeats 1 and 64 must work; 0, 65, -1, "7x" and sizes 0 / 1025 / huge must be rejected
# with status 2 (never run). Run from WSL in the repository root (make devtools).
set -u
OUT=build/bench/stream_read_checked
mkdir -p build/bench
aarch64-linux-gnu-gcc -static -O1 -g -mcpu=cortex-a53 -fsanitize=undefined,bounds \
  -fno-sanitize-recover=all -o "$OUT" tests/bench/stream_read.c || { echo "FAIL: build" >&2; exit 1; }
rc=0
run() { # want-status, args...
  local want=$1; shift
  timeout 300 qemu-aarch64 -cpu cortex-a53 "$OUT" "$@" >/dev/null 2>/tmp/stream_read_err.txt
  local got=$?
  if [ $got -ne "$want" ] || grep -q 'runtime error' /tmp/stream_read_err.txt; then
    echo "FAIL: stream_read $* gave status $got (want $want)" >&2; head -3 /tmp/stream_read_err.txt >&2; rc=1
  fi
}
run 0 1 1
run 0 1 64
run 2 1 65
run 2 1 0
run 2 1 -1
run 2 1 7x
run 2 0 7
run 2 1025 7
run 2 99999999999999999999 7
run 2 1 7 extra
[ $rc -eq 0 ] && echo "stream_read input checks: 1 and 64 repeats run clean under UBSan; 8 invalid inputs rejected"
exit $rc
