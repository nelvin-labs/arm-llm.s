#!/bin/bash
# Milestone 5, step 2: build and check llm_matmul variants (WSL, repository root).
#
#   tools/mm_variants.sh build  A U R PF      -> build/mm/A<A>U<U>R<R>P<PF>/arm-llm
#   tools/mm_variants.sh check  A U R PF ...  -> quick kernel suite + ISA scan per variant
#   tools/mm_variants.sh selftest             -> the gate's own controls (review M05-02)
#
# Each variant is the production source assembled with different MM_* values (see
# src/asm/kernels.s) in its own build directory. "check" passes a variant only if its
# build, its quick kernel suite (bit-exact against the variant's exact model, guard pages,
# the forward-pass criteria) AND the ISA scan all succeed; the overall status is non-zero
# if any variant fails any of them. Every variant must pass before it is timed on the Pi.
#
# The commands are overridable (MAKE_CMD, QEMU_CMD, ISA_CMD) so that "selftest" can make
# exactly one of them fail and check that the gate fails.
set -u
MAKE_CMD=${MAKE_CMD:-make}
QEMU_CMD=${QEMU_CMD:-qemu-aarch64 -cpu cortex-a53}
ISA_CMD=${ISA_CMD:-bash tools/check_isa.sh}
dir() { echo "build/mm/A$1U$2R$3P$4"; }
build_one() {
  local d; d=$(dir "$@")
  $MAKE_CMD -s BUILD="$d" MM_ACC=$1 MM_UNROLL=$2 MM_ROWS=$3 MM_PF=$4 "$d/arm-llm" "$d/test/kernel_test" >/dev/null
}
check_one() { # A U R PF -> 0 only if build, kernel suite and ISA scan all pass
  local d krc irc out isa
  d=$(dir "$@")
  if ! build_one "$@"; then echo "$d: BUILD FAILED"; return 1; fi
  out=$(KTEST_QUICK=1 timeout 900 $QEMU_CMD "$d/test/kernel_test" reference/stories15M.bin \
        build/test/models reference/llama2.c/tokenizer.bin tests/fixtures/reference/greedy_stdout.txt 2>&1)
  krc=$?
  isa=$($ISA_CMD "$d/arm-llm" src/asm 2>&1)
  irc=$?
  echo "$d: kernel_test rc=$krc ($(echo "$out" | grep 'kernel tests:' | cut -c1-60)) | isa rc=$irc ($(echo "$isa" | tail -1 | cut -c1-40))"
  [ $krc -eq 0 ] && [ $irc -eq 0 ]
}
check_all() {
  local pids=() fail=0 p
  $MAKE_CMD -s build/test/models/.stamp >/dev/null || return 1
  while [ $# -ge 4 ]; do
    check_one "$1" "$2" "$3" "$4" &
    pids+=($!); shift 4
  done
  for p in "${pids[@]}"; do wait "$p" || fail=1; done
  return $fail
}
selftest() {
  # Fake tools (true/false): the build always succeeds; the kernel suite and the ISA scan
  # succeed or fail on demand. Only "both succeed" may pass the gate.
  local rc=0 k i want got
  for k in true false; do for i in true false; do
    want=1; [ $k = true ] && [ $i = true ] && want=0
    MAKE_CMD=true QEMU_CMD=$k ISA_CMD=$i bash "$0" check 2 2 1 0 >/dev/null 2>&1
    got=$(( $? == 0 ? 0 : 1 ))
    if [ $got -ne $want ]; then echo "SELF-TEST FAILED: kernel=$k isa=$i gave gate status $got" >&2; rc=1; fi
  done; done
  [ $rc -eq 0 ] && echo "mm_variants gate self-test passed (fails on a kernel failure, an ISA failure, or both)"
  return $rc
}
cmd=${1:-}; shift || true
case $cmd in
  build) build_one "$@" && echo "$(dir "$@")/arm-llm" ;;
  check) check_all "$@" ;;
  selftest) selftest ;;
  *) echo "usage: $0 build|check A U R PF [A U R PF ...] | selftest" >&2; exit 2 ;;
esac
