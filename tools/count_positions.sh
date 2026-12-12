#!/bin/bash
# Milestone 5 (review M05-04): how many positions does the REFERENCE (the pinned run.c)
# execute on a greedy workload?
#
#   tools/count_positions.sh <steps> <prompt>...
#   tools/count_positions.sh --self-test
#
# Generation stops early at BOS, so "-n 255" need not reach position 254. This builds a
# copy of the pinned run.c (test-only) for AArch64 that also prints its final `pos` (=
# the number of forward calls), runs it under QEMU with -t 0 -n <steps> for each prompt,
# and prints "reference_calls=N steps=S sha=<stdout SHA-256 prefix> prompt=...".
#
# Review M05-10: this is the REFERENCE count only. Equal output text does NOT prove that
# an engine made the same number of forward calls: decoding is not one-to-one, since
# unprintable pieces are suppressed and different token sequences can print the same
# bytes. The engine's own count comes from tools/count_engine_calls.sh (a direct counter).
#
# Review M05-09: a non-zero reference exit, or a missing or non-numeric count, is an
# error (status 1); nothing is printed for that prompt.
# Run from WSL in the repository root.
set -u
QEMU_CMD=${QEMU_CMD:-qemu-aarch64 -cpu cortex-a53}
REF_BIN=${REF_BIN:-build/ref/run_count_a64}

build_ref() {
  local src=build/ref/run.c
  [ -f "$src" ] || make -s "$src" || return 1
  grep -q 'report achieved tok/s' "$src" || { echo "ERROR: run.c layout changed" >&2; return 1; }
  sed '/report achieved tok\/s/i\    fprintf(stderr, "forward calls: %d\\n", pos);' "$src" > build/ref/run_count.c || return 1
  aarch64-linux-gnu-gcc -static -O2 -w -mcpu=cortex-a53 -o "$REF_BIN" build/ref/run_count.c -lm
}

count_one() { # steps prompt
  local steps=$1 prompt=$2 out err rc calls
  out=$(mktemp); err=$(mktemp)
  $QEMU_CMD "$REF_BIN" reference/stories15M.bin -z reference/llama2.c/tokenizer.bin \
    -t 0 -n "$steps" -i "$prompt" > "$out" 2> "$err"
  rc=$?
  calls=$(sed -n 's/^forward calls: \([0-9][0-9]*\)$/\1/p' "$err" | tail -1)
  if [ $rc -ne 0 ]; then
    echo "ERROR: reference exited with status $rc for prompt \"$prompt\"" >&2; rm -f "$out" "$err"; return 1
  fi
  if [ -z "$calls" ]; then
    echo "ERROR: no reference forward-call count for prompt \"$prompt\"" >&2; rm -f "$out" "$err"; return 1
  fi
  echo "reference_calls=$calls steps=$steps sha=$(sha256sum "$out" | cut -c1-16) prompt=\"$prompt\""
  rm -f "$out" "$err"
}

self_test() { # a fake reference that misbehaves in each way must be rejected
  local d rc=0
  d=$(mktemp -d)
  mk() { printf '#!/bin/bash\n%s\n' "$2" > "$d/$1"; chmod +x "$d/$1"; }
  mk ok       'printf "text\n"; echo "forward calls: 255" >&2; exit 0'
  mk exit37   'printf "text\n"; echo "forward calls: 255" >&2; exit 37'
  mk nocount  'printf "text\n"; exit 0'
  mk badcount 'printf "text\n"; echo "forward calls: many" >&2; exit 0'
  QEMU_CMD=env REF_BIN="$d/ok" count_one 255 p >/dev/null 2>&1 || { echo "SELF-TEST FAILED: valid run rejected" >&2; rc=1; }
  for bad in exit37 nocount badcount; do
    QEMU_CMD=env REF_BIN="$d/$bad" count_one 255 p >/dev/null 2>&1 && { echo "SELF-TEST FAILED: $bad accepted" >&2; rc=1; }
  done
  rm -rf "$d"
  [ $rc -eq 0 ] && echo "count_positions self-test passed (right output with exit 37, missing and malformed counts rejected)"
  return $rc
}

if [ "${1:-}" = "--self-test" ]; then self_test; exit $?; fi
[ $# -ge 2 ] || { echo "usage: $0 <steps> <prompt>... | --self-test" >&2; exit 2; }
STEPS=$1; shift
build_ref || exit 1
rc=0
for p in "$@"; do count_one "$STEPS" "$p" || rc=1; done
exit $rc
