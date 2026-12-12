#!/bin/bash
# Review M05-03: changing the MM_* matmul parameters must rebuild what they affect, in the
# same build directory, and an illegal value must fail. Run from WSL in the repository
# root (make mm-params-test). Uses scratch build directories under /tmp only.
#
#   tools/check_mm_params.sh               -> the transition test
#   tools/check_mm_params.sh --self-test   -> its own controls (review M05-08)
#
# Fresh builds give the reference hashes. One reused directory then goes through:
#   A1U1 (valid) -> default -> A3U3 (invalid: must fail) -> default -> A4U8 -> default
# After each valid step its arm-llm must equal the fresh build of the same parameters
# and its kernel_test must report the same A.
#
# Review M05-08: a FAILED valid build is a failure of the test (it used to be skipped by
# `build && expect`), and the test passes only if all five valid comparisons were made.
# MAKE_CMD exists so --self-test can inject build failures.
set -u
MAKE_CMD=${MAKE_CMD:-make}
R=$(mktemp -d /tmp/arm-llm-mmparams.XXXXXX)
rc=0
compared=0
bin_hash() { sha256sum "$1/arm-llm" 2>/dev/null | cut -c1-16; }
kt_acc() { grep -ao 'AdvSIMD matmul, A=[0-9]' "$1/test/kernel_test" 2>/dev/null | head -1 | sed 's/.*A=//'; }
build() { # dir, then MM_* assignments; returns make's status
  local d=$1; shift
  $MAKE_CMD -s BUILD="$d" "$@" build "$d/test/kernel_test" >/dev/null 2>&1
}
valid_step() { # description, fresh-dir, expected A, MM_* assignments...
  local desc=$1 fresh=$2 want_a=$3 got want acc; shift 3
  if ! build "$R/reused" "$@"; then
    echo "  FAIL $desc: the build failed" >&2; rc=1; return
  fi
  got=$(bin_hash "$R/reused"); want=$(bin_hash "$fresh"); acc=$(kt_acc "$R/reused")
  if [ -n "$got" ] && [ "$got" = "$want" ] && [ "$acc" = "$want_a" ]; then
    echo "  ok   $desc: arm-llm $got, kernel_test A=$acc"; compared=$((compared + 1))
  else
    echo "  FAIL $desc: arm-llm $got (fresh $want), kernel_test A=$acc (want $want_a)" >&2; rc=1
  fi
}

run_test() {
  build "$R/fresh-default" || { echo "FAIL: fresh default build" >&2; return 1; }
  build "$R/fresh-a1" MM_ACC=1 MM_UNROLL=1 || { echo "FAIL: fresh A1 build" >&2; return 1; }
  build "$R/fresh-a4u8" MM_ACC=4 MM_UNROLL=8 || { echo "FAIL: fresh A4U8 build" >&2; return 1; }
  local def_a
  def_a=$(sed -n 's/^MM_ACC *?= *//p' Makefile)
  valid_step "A1U1 in a new directory" "$R/fresh-a1" 1 MM_ACC=1 MM_UNROLL=1
  valid_step "A1U1 -> default" "$R/fresh-default" "$def_a"
  if build "$R/reused" MM_ACC=3 MM_UNROLL=3; then echo "  FAIL default -> A3U3 (illegal) succeeded" >&2; rc=1
  else echo "  ok   default -> A3U3 (illegal): the build fails"; fi
  valid_step "A3U3 -> default" "$R/fresh-default" "$def_a"
  valid_step "default -> A4U8" "$R/fresh-a4u8" 4 MM_ACC=4 MM_UNROLL=8
  valid_step "A4U8 -> default" "$R/fresh-default" "$def_a"
  if [ $compared -ne 5 ]; then echo "  FAIL only $compared of 5 valid transitions were compared" >&2; rc=1; fi
  [ $rc -eq 0 ] && echo "matmul parameter transitions: all 5 reused-directory builds equal their fresh builds; the illegal one fails"
  return $rc
}

self_test() {
  # A fake make: writes arm-llm and kernel_test contents determined by the MM_* values
  # (so equal parameters give equal files), rejects MM_ACC=3, and can fail the Nth call
  # into the reused directory (FAKE_FAIL=N or all) or wrongly accept MM_ACC=3.
  local d src s want got
  d=$(mktemp -d /tmp/arm-llm-mmself.XXXXXX)
  cat > "$d/fake_make" <<'EOF'
#!/bin/bash
acc=2; un=2
for a; do case $a in BUILD=*) b=${a#BUILD=};; MM_ACC=*) acc=${a#MM_ACC=};; MM_UNROLL=*) un=${a#MM_UNROLL=};; esac; done
if [[ $b == */reused ]]; then
  n=$(( $(cat "$FAKE_COUNTER" 2>/dev/null || echo 0) + 1 )); echo $n > "$FAKE_COUNTER"
  [ "${FAKE_FAIL:-}" = all ] && [ "$acc" != 3 ] && exit 17
  [ "${FAKE_FAIL:-}" = "$n" ] && exit 17
fi
[ "$acc" = 3 ] && [ "${FAKE_INVALID_OK:-0}" != 1 ] && exit 2
mkdir -p "$b/test"
echo "binary A$acc U$un" > "$b/arm-llm"
printf 'AdvSIMD matmul, A=%s' "$acc" > "$b/test/kernel_test"
EOF
  chmod +x "$d/fake_make"
  local cases=("FAKE_HEALTHY=1|0" "FAKE_FAIL=1|1" "FAKE_FAIL=2|1" "FAKE_FAIL=4|1" "FAKE_FAIL=5|1" "FAKE_FAIL=6|1"
               "FAKE_FAIL=all|1" "FAKE_INVALID_OK=1|1")
  s=0
  for c in "${cases[@]}"; do
    rm -f "$d/counter"
    want=${c##*|}
    env ${c%%|*} FAKE_COUNTER="$d/counter" MAKE_CMD="$d/fake_make" bash "$0" >/dev/null 2>&1
    got=$(( $? == 0 ? 0 : 1 ))
    if [ $got -ne "$want" ]; then echo "SELF-TEST FAILED: ${c%%|*} gave status $got (want $want)" >&2; s=1; fi
  done
  rm -rf "$d"
  [ $s -eq 0 ] && echo "check_mm_params self-test passed (each valid transition failing, all failing, and an accepted illegal build are caught; ${#cases[@]} cases)"
  return $s
}

if [ "${1:-}" = "--self-test" ]; then rm -rf "$R"; self_test; exit $?; fi
run_test
st=$?
rm -rf "$R"
exit $st
