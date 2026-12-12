#!/bin/bash
# Milestone 6, step 1: functional checks of the benchmark executables under QEMU.
# QEMU proves function only; no time measured here is ever reported (CLAUDE.md).
#
#   m6_qemu_check.sh <bin-dir> <model> <tokenizer> <prompts-dir> <fixture>
#
# For each workload (W1 -n 64, W2 -n 255, W3 -n 255) and each build (c-acc, c-fast,
# asm-scalar, asm-neon):
#   - the unmodified and the traced executable both exit 0
#   - the traced stdout equals the unmodified stdout byte for byte
#   - the trace is complete and consistent (tools/m6_trace.py), so the first sampled
#     token is not BOS and P, N are known
#   - every build shows the same P, equal to the reference tokenizer's count (run.c's
#     own prompt_tokens line in c-acc-trace)
#   - c-acc, asm-scalar and asm-neon reproduce the pinned fixture on W1
#   - asm-scalar equals c-acc on every workload (the scalar engine is bit-exact with run.c)
# asm-neon against the others on W2/W3 and c-fast against c-acc are reported, not judged
# here: the kernel suites' replay covers asm-neon, and c-fast is recorded only.
# Writes <bin-dir>/qemu-outputs.txt (workload build N P stdout-sha256) for the board's
# determinism check. Exit 0 only if every check passes.
set -u
BIN=${1:?usage}; MODEL=${2:?usage}; TOK=${3:?usage}; PROMPTS=${4:?usage}; FIXTURE=${5:?usage}
QEMU=${QEMU:-qemu-aarch64 -cpu cortex-a53}
HERE=$(cd "$(dirname "$0")" && pwd)
BUILDS="c-acc c-fast asm-scalar asm-neon"
W=$(mktemp -d) || { echo "m6_qemu_check: mktemp failed" >&2; exit 1; }
trap 'rm -rf -- "$W"' EXIT
fail=0
bad() { echo "FAIL: $*" >&2; fail=1; }

python3 "$HERE/m6_trace.py" --self-test || exit 1
out="$BIN/qemu-outputs.txt"
echo "# workload build N P stdout_sha256 (QEMU, function only)" > "$out" || exit 1

for w in w1:64 w2:255 w3:255; do
  name=${w%%:*}; steps=${w#*:}
  [ -f "$PROMPTS/$name.txt" ] || { bad "$PROMPTS/$name.txt missing"; continue; }
  PROMPT=
  IFS= read -r -d '' PROMPT < "$PROMPTS/$name.txt"   # whole file; status 1 at EOF is expected
  [ -n "$PROMPT" ] || { bad "$name: empty prompt"; continue; }
  ptok=; refP=
  for b in $BUILDS; do
    for v in "$b" "$b-trace"; do
      $QEMU "$BIN/$v" "$MODEL" -z "$TOK" -t 0 -n "$steps" -i "$PROMPT" > "$W/$name.$v.out" 2> "$W/$name.$v.err"
      rc=$?
      [ "$rc" = 0 ] || bad "$name $v exited $rc: $(head -c 300 "$W/$name.$v.err")"
    done
    cmp -s "$W/$name.$b.out" "$W/$name.$b-trace.out" || bad "$name: $b-trace stdout differs from $b"
    if ! m=$(python3 "$HERE/m6_trace.py" "$W/$name.$b-trace.err"); then
      bad "$name: $b-trace trace rejected"; continue
    fi
    N=$(sed -n 's/^N=\([0-9]*\) .*/\1/p' <<< "$m"); P=$(sed -n 's/.* P=\([0-9]*\) .*/\1/p' <<< "$m")
    [ -n "$N" ] && [ -n "$P" ] || { bad "$name: $b-trace metrics unreadable: $m"; continue; }
    if [ "$b" = c-acc ]; then
      ptok=$(sed -n 's/^trace: prompt_tokens \([0-9]*\)$/\1/p' "$W/$name.$b-trace.err")
      [ -n "$ptok" ] || bad "$name: c-acc-trace printed no prompt_tokens line"
      refP=$P
    fi
    [ -z "$refP" ] || [ "$P" = "$refP" ] || bad "$name: $b shows P=$P, c-acc shows P=$refP"
    # The hash command's own status, and a well-formed hash (review M06-08).
    if ! sha=$(sha256sum < "$W/$name.$b.out"); then bad "$name: hashing the $b stdout failed"; continue; fi
    sha=${sha%% *}
    [[ $sha =~ ^[0-9a-f]{64}$ ]] || { bad "$name: $b stdout hash '$sha' is malformed"; continue; }
    echo "$name $b $N $P $sha" >> "$out" || exit 1
    printf '  %-3s %-10s N=%-3s P=%-3s stdout %s\n' "$name" "$b" "$N" "$P" "${sha:0:16}"
  done
  [ -n "$ptok" ] && [ "$ptok" = "$refP" ] || bad "$name: tokenizer count '$ptok' differs from traced P '$refP'"
  cmp -s "$W/$name.c-acc.out" "$W/$name.asm-scalar.out" || bad "$name: asm-scalar stdout differs from c-acc (run.c)"
  if [ "$name" = w1 ]; then
    for b in c-acc asm-scalar asm-neon; do
      cmp -s "$W/$name.$b.out" "$FIXTURE" || bad "w1: $b does not reproduce the pinned fixture"
    done
  fi
  cmp -s "$W/$name.asm-neon.out" "$W/$name.asm-scalar.out" \
    && echo "  $name: asm-neon stdout equals asm-scalar and c-acc" \
    || echo "  $name: NOTE asm-neon stdout differs from asm-scalar; the kernel suites' replay must explain the first difference"
  cmp -s "$W/$name.c-fast.out" "$W/$name.c-acc.out" \
    && echo "  $name: c-fast stdout equals c-acc" \
    || echo "  $name: NOTE c-fast stdout differs from c-acc (recorded, not judged)"
done

if [ "$fail" = 0 ]; then
  echo "bench-check passed: 8 executables x 3 workloads under QEMU (function only); outputs in $out"
fi
exit "$fail"
