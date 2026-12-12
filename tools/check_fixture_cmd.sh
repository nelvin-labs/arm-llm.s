#!/bin/bash
# Review M05-01: run a command and pass only if it exits 0 AND its stdout equals a file.
#
#   tools/check_fixture_cmd.sh <expected-stdout-file> <command> [args...]
#   tools/check_fixture_cmd.sh --self-test
#
# The old `cmd | cmp` form only saw cmp's status, so a command that printed the right
# bytes and then failed passed. Here stdout goes to a temporary file, the command's own
# status is checked, and then the bytes are compared.
set -u

check() {
  local want=$1; shift
  local out rc
  out=$(mktemp)
  "$@" > "$out" 2>/dev/null
  rc=$?
  if [ $rc -ne 0 ]; then
    echo "FAIL: command exited with status $rc: $*" >&2; rm -f "$out"; return 1
  fi
  if ! cmp -s "$out" "$want"; then
    echo "FAIL: stdout differs from $want: $*" >&2; rm -f "$out"; return 1
  fi
  rm -f "$out"
  return 0
}

self_test() {
  local d rc=0
  d=$(mktemp -d)
  printf 'expected text\n' > "$d/want"
  # only "right bytes, exit 0" may pass
  check "$d/want" sh -c "printf 'expected text\n'" 2>/dev/null || { echo "SELF-TEST FAILED: correct/0 rejected" >&2; rc=1; }
  check "$d/want" sh -c "printf 'expected text\n'; exit 37" 2>/dev/null && { echo "SELF-TEST FAILED: correct/37 accepted" >&2; rc=1; }
  check "$d/want" sh -c "printf 'other text\n'" 2>/dev/null && { echo "SELF-TEST FAILED: wrong/0 accepted" >&2; rc=1; }
  check "$d/want" sh -c "printf 'other text\n'; exit 1" 2>/dev/null && { echo "SELF-TEST FAILED: wrong/1 accepted" >&2; rc=1; }
  check "$d/want" sh -c "printf 'expected text\n'; kill -9 \$\$" 2>/dev/null && { echo "SELF-TEST FAILED: correct/killed accepted" >&2; rc=1; }
  rm -rf "$d"
  [ $rc -eq 0 ] && echo "fixture-check self-test passed (only correct stdout with exit 0 accepted; 5 controls)"
  return $rc
}

if [ "${1:-}" = "--self-test" ]; then self_test; exit $?; fi
[ $# -ge 2 ] || { echo "usage: $0 <expected-file> <command> [args...] | --self-test" >&2; exit 2; }
check "$@"
