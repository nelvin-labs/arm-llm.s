#!/bin/bash
# Review M05-10: how many forward calls does the ENGINE make on a workload?
#
#   tools/count_engine_calls.sh <steps> <prompt>...
#   tools/count_engine_calls.sh --self-test
#
# Runs build/test/arm-llm-count (the production objects with every llm_forward call
# counted, tests/bench/count_forward.s) under QEMU with -t 0 -n <steps> -i <prompt>, and
# prints the engine's own forward-call count and the SHA-256 of its stdout, which is
# byte-identical to build/arm-llm's. This is a direct count, not an inference from output.
# A non-zero engine exit, or a missing or non-numeric count, is an error (status 1).
# Run from WSL in the repository root; builds the counter if needed.
set -u
QEMU_CMD=${QEMU_CMD:-qemu-aarch64 -cpu cortex-a53}
COUNT_BIN=${COUNT_BIN:-build/test/arm-llm-count}

count_one() { # steps prompt -> prints "engine_calls=N steps=S sha=H prompt=..." or fails
  local steps=$1 prompt=$2 out err rc calls
  out=$(mktemp); err=$(mktemp)
  $QEMU_CMD "$COUNT_BIN" reference/stories15M.bin -z reference/llama2.c/tokenizer.bin \
    -t 0 -n "$steps" -i "$prompt" > "$out" 2> "$err"
  rc=$?
  calls=$(sed -n 's/^engine forward calls: \([0-9][0-9]*\)$/\1/p' "$err" | tail -1)
  if [ $rc -ne 0 ]; then
    echo "ERROR: engine exited with status $rc for prompt \"$prompt\"" >&2; rm -f "$out" "$err"; return 1
  fi
  if [ -z "$calls" ]; then
    echo "ERROR: no engine forward-call count for prompt \"$prompt\"" >&2; rm -f "$out" "$err"; return 1
  fi
  echo "engine_calls=$calls steps=$steps sha=$(sha256sum "$out" | cut -c1-16) prompt=\"$prompt\""
  rm -f "$out" "$err"
}

self_test() { # controls: a fake engine that misbehaves in each way must be rejected
  local d rc=0
  d=$(mktemp -d)
  mk() { printf '#!/bin/bash\n%s\n' "$2" > "$d/$1"; chmod +x "$d/$1"; }
  mk ok    'printf "text\n"; echo "engine forward calls: 7" >&2; exit 0'
  mk exit37 'printf "text\n"; echo "engine forward calls: 7" >&2; exit 37'
  mk nocount 'printf "text\n"; exit 0'
  mk badcount 'printf "text\n"; echo "engine forward calls: 7x" >&2; exit 0'
  QEMU_CMD=env COUNT_BIN="$d/ok" count_one 5 p >/dev/null 2>&1 || { echo "SELF-TEST FAILED: valid run rejected" >&2; rc=1; }
  for bad in exit37 nocount badcount; do
    QEMU_CMD=env COUNT_BIN="$d/$bad" count_one 5 p >/dev/null 2>&1 && { echo "SELF-TEST FAILED: $bad accepted" >&2; rc=1; }
  done
  rm -rf "$d"
  [ $rc -eq 0 ] && echo "count_engine_calls self-test passed (non-zero exit, missing and malformed counts rejected)"
  return $rc
}

if [ "${1:-}" = "--self-test" ]; then self_test; exit $?; fi
[ $# -ge 2 ] || { echo "usage: $0 <steps> <prompt>... | --self-test" >&2; exit 2; }
STEPS=$1; shift
if [ -z "${COUNT_BIN_PREBUILT:-}" ]; then make -s "$COUNT_BIN" || exit 1; fi
rc=0
for p in "$@"; do count_one "$STEPS" "$p" || rc=1; done
exit $rc
