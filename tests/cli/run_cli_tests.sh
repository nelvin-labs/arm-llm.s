#!/usr/bin/env bash
# CLI integration tests for the production binary under qemu-aarch64 -cpu cortex-a53.
# Every case asserts the exit status and that stdout stays empty (diagnostics belong on
# stderr), and that the process was not killed by a signal. Most cases also check the
# exact stderr text.
#   run_cli_tests.sh <arm-llm> <stories15M.bin> <generated-models-dir>
set -uo pipefail

BIN="$1" MODEL="$2" DIR="$3"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
QEMU=(timeout 60 qemu-aarch64 -cpu cortex-a53)
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
pass=0 fail=0

# expect <name> <exit> <exact|contains> <expected stderr> -- <args...>
expect() {
    local name="$1" want_rc="$2" mode="$3" want_err="$4"
    shift 5
    "${QEMU[@]}" "$BIN" "$@" >"$TMP/out" 2>"$TMP/err"
    local rc=$? err problems=()
    err="$(cat "$TMP/err")"
    [ "$rc" -eq "$want_rc" ] || problems+=("exit $rc, want $want_rc")
    [ "$rc" -lt 124 ] || problems+=("killed by signal or timeout (exit $rc)")
    [ -s "$TMP/out" ] && problems+=("stdout not empty: $(head -c 200 "$TMP/out")")
    if [ "$mode" = exact ]; then
        [ "$err" = "$want_err" ] || problems+=("stderr mismatch"$'\n'"    got:  $err"$'\n'"    want: $want_err")
    else
        [[ "$err" == *"$want_err"* ]] || problems+=("stderr lacks '$want_err'; got: $err")
    fi
    if [ ${#problems[@]} -eq 0 ]; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1))
        printf 'FAIL %s\n' "$name" >&2
        printf '    %s\n' "${problems[@]}" >&2
    fi
}

USAGE="usage: arm-llm <model.bin> [-n steps] [-i prompt] [-t temperature] [-p topp]
                           [-k topk] [-s seed] [-z tokenizer] [-c context] [--info]"
E="arm-llm: error:"
CTX_MSG="$E invalid context length: must be between 1 and the model's seq_len (at most 1048576)"
TOK="$(cd "$(dirname "$MODEL")" && pwd)/llama2.c/tokenizer.bin"
REF="$(dirname "$BIN")/test/run_ref_a64"   # pinned run.c, AArch64 build (make cli)
FIXTURE="$HERE/../fixtures/reference/greedy_stdout.txt"
TOKS_RE='^achieved tok/s: [0-9]+\.[0-9]{6}$'

# gen <name> <exit> <expected stdout file|-> <stderr ERE|exact:text> -- <args...>
gen() {
    local name="$1" want_rc="$2" want_out="$3" want_err="$4"
    shift 5
    "${QEMU[@]}" "$BIN" "$@" >"$TMP/out" 2>"$TMP/err"
    local rc=$? problems=()
    [ "$rc" -eq "$want_rc" ] || problems+=("exit $rc, want $want_rc")
    [ "$rc" -lt 124 ] || problems+=("killed by signal or timeout (exit $rc)")
    if [ "$want_out" != - ] && ! cmp -s "$TMP/out" "$want_out"; then
        problems+=("stdout differs from $(basename "$want_out"): $(head -c 160 "$TMP/out")")
    fi
    if [[ "$want_err" == exact:* ]]; then
        [ "$(cat "$TMP/err")" = "${want_err#exact:}" ] || problems+=("stderr: $(cat "$TMP/err")")
    elif ! grep -qE "$want_err" "$TMP/err"; then
        problems+=("stderr lacks /$want_err/: $(cat "$TMP/err")")
    fi
    if [ ${#problems[@]} -eq 0 ]; then pass=$((pass + 1)); else
        fail=$((fail + 1)); printf 'FAIL %s\n' "$name" >&2; printf '    %s\n' "${problems[@]}" >&2; fi
}

# The reference (pinned run.c, AArch64) is a trusted oracle only if it succeeded. Its
# stdout is used only after it exits 0; any other status (an error, a signal, a timeout)
# fails the case even when the bytes would match. Its stderr is kept for the report.
REF_CMD=("${QEMU[@]}" "$REF")

# same_as_ref_m <name> <model> <tokenizer> <ours args> <run.c args>: identical stdout.
# Arguments are split on '|' so prompts may contain spaces.
same_as_ref_m() {
    local name="$1" model="$2" tok="$3" a b rc
    IFS='|' read -ra a <<<"$4"
    IFS='|' read -ra b <<<"$5"
    "${REF_CMD[@]}" "$model" -z "$tok" "${b[@]}" >"$TMP/ref_out" 2>"$TMP/ref_err"
    rc=$?
    if [ "$rc" -ne 0 ]; then
        fail=$((fail + 1))
        printf 'FAIL %s\n    reference exited %d, so its output is not an oracle; stderr: %s\n' \
            "$name" "$rc" "$(head -c 300 "$TMP/ref_err")" >&2
        return
    fi
    gen "$name" 0 "$TMP/ref_out" "$TOKS_RE" -- "$model" -z "$tok" "${a[@]}"
}
same_as_ref() { same_as_ref_m "$1" "$MODEL" "$TOK" "$2" "$3"; }

# Negative control: with REF_CMD replaced by a failing wrapper, same_as_ref must record
# a failure. The case passes when it does. The inner FAIL text is suppressed.
#   ref_must_fail <name> <wrapper words...>
ref_must_fail() {
    local name="$1" p0=$pass f0=$fail
    shift
    local saved=("${REF_CMD[@]}")
    REF_CMD=("$@")
    same_as_ref "$name" "-t|1.0|-p|0.9|-s|42|-n|8|-i|Once" "-t|1.0|-p|0.9|-s|42|-n|8|-i|Once" 2>/dev/null
    local caught=$((fail - f0))
    REF_CMD=("${saved[@]}")
    pass=$p0 fail=$f0
    if [ "$caught" -eq 1 ]; then pass=$((pass + 1)); else
        fail=$((fail + 1)); printf 'FAIL %s: a failed reference run was accepted as an oracle\n' "$name" >&2; fi
}

# --- --info: the Milestone 1 summary mode (no tokenizer needed)
expect "stories15M summary" 0 exact "$(cat "$HERE/expected/stories15M.txt")" -- "$MODEL" --info
expect "stories15M -c 16" 0 exact "$(cat "$HERE/expected/stories15M_c16.txt")" -- "$MODEL" -c 16 --info
expect "stories15M -c 256 (max)" 0 contains "context=256 " -- "$MODEL" --info -c 256
expect "stories15M -c 1" 0 contains "context=1 kv_cache_bytes=13824 " -- "$MODEL" -c 1 --info
expect "last -c wins" 0 contains "context=8 " -- "$MODEL" -c 100 -c 8 --info
expect "synthetic GQA unshared" 0 contains "n_kv_heads=2 vocab_size=50 seq_len=16"$'\n'"  head_size=8 kv_dim=16 shared_classifier=0" -- "$DIR/valid_gqa_unshared.bin" --info
expect "synthetic MQA shared" 0 contains "kv_dim=8 shared_classifier=1" -- "$DIR/valid_mqa_shared.bin" --info

# --- context-length errors
expect "-c 0" 1 exact "$CTX_MSG" -- "$MODEL" -c 0
expect "-c 257" 1 exact "$CTX_MSG" -- "$MODEL" -c 257
expect "-c UINT64_MAX" 1 exact "$CTX_MSG" -- "$MODEL" -c 18446744073709551615

# --- usage errors
expect "no arguments" 2 exact "$USAGE" --
expect "option before path" 2 exact "$E the model path must be the first argument"$'\n'"$USAGE" -- -c 16 "$MODEL"
expect "unknown option" 2 exact "$E unknown option: -x"$'\n'"$USAGE" -- "$MODEL" -x 1
expect "long option" 2 exact "$E unknown option: -tt"$'\n'"$USAGE" -- "$MODEL" -tt 1
expect "missing -c value" 2 exact "$E missing value for -c"$'\n'"$USAGE" -- "$MODEL" -c
expect "missing -i value" 2 exact "$E missing value for -i"$'\n'"$USAGE" -- "$MODEL" -i
expect "non-numeric -c" 2 exact "$E invalid value for -c: 12x"$'\n'"$USAGE" -- "$MODEL" -c 12x
expect "negative -c" 2 exact "$E invalid value for -c: -1"$'\n'"$USAGE" -- "$MODEL" -c -1
expect "empty -c" 2 exact "$E invalid value for -c: "$'\n'"$USAGE" -- "$MODEL" -c ""
expect "-c overflows u64" 2 exact "$E invalid value for -c: 18446744073709551616"$'\n'"$USAGE" -- "$MODEL" -c 18446744073709551616
expect "stray positional" 2 exact "$E unknown option: extra"$'\n'"$USAGE" -- "$MODEL" extra
expect "--info then stray" 2 exact "$E unknown option: extra"$'\n'"$USAGE" -- "$MODEL" --info extra
expect "-t non-numeric" 2 exact "$E invalid value for -t: abc"$'\n'"$USAGE" -- "$MODEL" -t abc
expect "-t negative" 2 exact "$E invalid value for -t: -1"$'\n'"$USAGE" -- "$MODEL" -t -1
expect "-t exponent" 2 exact "$E invalid value for -t: 1e-3"$'\n'"$USAGE" -- "$MODEL" -t 1e-3
expect "-p above 1" 2 exact "$E invalid value for -p: 1.5"$'\n'"$USAGE" -- "$MODEL" -p 1.5
expect "-k non-numeric" 2 exact "$E invalid value for -k: x"$'\n'"$USAGE" -- "$MODEL" -k x
expect "-s negative" 2 exact "$E invalid value for -s: -3"$'\n'"$USAGE" -- "$MODEL" -s -3
expect "-n negative" 2 exact "$E invalid value for -n: -1"$'\n'"$USAGE" -- "$MODEL" -n -1

# --- model file-system errors
expect "nonexistent file" 1 exact "$E model: cannot open file (errno=2): $DIR/does_not_exist.bin" -- "$DIR/does_not_exist.bin"
expect "directory" 1 exact "$E model: not a regular file: $DIR" -- "$DIR"
expect "/dev/null" 1 exact "$E model: not a regular file: /dev/null" -- /dev/null
mkfifo "$TMP/model.fifo"
expect "fifo does not hang" 1 exact "$E model: not a regular file: $TMP/model.fifo" -- "$TMP/model.fifo"
expect "empty path" 1 exact "$E model: cannot open file (errno=2): " -- ""

# --- malformed checkpoints (realistic file: exact byte counts in the message)
expect "real truncated by 4" 1 exact "$E model: file is truncated (expected 60816028 bytes, file has 60816024 bytes): $DIR/real_truncated_by_4.bin" -- "$DIR/real_truncated_by_4.bin"
expect "real trailing 1" 1 exact "$E model: file has trailing data (expected 60816028 bytes, file has 60816029 bytes): $DIR/real_trailing_1.bin" -- "$DIR/real_trailing_1.bin"

# --- every malformed file in the generated manifest
while IFS=$'\t' read -r name status msg; do
    [ "$status" = 0 ] && continue
    expect "manifest $name" 1 contains "$E model: $msg" -- "$DIR/$name"
done <"$DIR/manifest.tsv"

# --- tokenizer errors (exit 1, stdout empty)
expect "tokenizer missing" 1 exact "$E tokenizer: cannot open file (errno=2): $DIR/none.bin" -- "$MODEL" -z "$DIR/none.bin" -t 0 -n 4
expect "tokenizer directory" 1 exact "$E tokenizer: not a regular file: $DIR" -- "$MODEL" -z "$DIR" -t 0 -n 4
expect "default tokenizer.bin missing" 1 exact "$E tokenizer: cannot open file (errno=2): tokenizer.bin" -- "$MODEL" -t 0 -n 4
while IFS=$'\t' read -r name vocab status msg; do
    [ "$status" = 0 ] && continue
    m="$MODEL"; [ "$vocab" = 50 ] && m="$DIR/valid_gqa_unshared.bin"
    expect "tokenizer $name" 1 contains "$E tokenizer: $msg: $DIR/$name" -- "$m" -z "$DIR/$name" -t 0 -n 4
done <"$DIR/tok_manifest.tsv"
expect "no \" \" token, non-empty prompt" 1 exact "$E vocabulary has no \" \" token, needed to encode a non-empty prompt" -- "$MODEL" -z "$DIR/tok_nospace.bin" -t 0 -n 4 -i "hi"
expect "prompt byte outside a 50-token vocabulary" 1 exact "$E token id out of range for the vocabulary" -- "$DIR/valid_gqa_unshared.bin" -z "$DIR/tok_gqa50.bin" -t 0 -n 4 -i "qqqq"
expect "long out-of-vocabulary prompt (was a crash)" 1 exact "$E token id out of range for the vocabulary" -- "$DIR/valid_gqa_unshared.bin" -z "$DIR/tok_gqa50.bin" -t 0 -n 4 -i "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
expect "prompt longer than the context" 1 exact "$E prompt does not fit in the context length" -- "$MODEL" -z "$TOK" -c 4 -t 0 -i "Once upon a time there was a girl"

# --- generation: the production binary alone
gen "greedy reproduces the committed fixture" 0 "$FIXTURE" "$TOKS_RE" -- "$MODEL" -z "$TOK" -t 0 -n 64 -i "Once upon a time"
same_as_ref "sampled t1.0 p0.9 s42 = run.c" "-t|1.0|-p|0.9|-s|42|-n|48|-i|Once upon a time" "-t|1.0|-p|0.9|-s|42|-n|48|-i|Once upon a time"
same_as_ref "sampled t0.8 p0 s7 = run.c" "-t|0.8|-p|0|-s|7|-n|40|-i|The little dog" "-t|0.8|-p|0|-s|7|-n|40|-i|The little dog"
same_as_ref "sampled t1 p0.5 s123 empty prompt = run.c" "-i||-t|1|-p|0.5|-s|123|-n|32" "-i||-t|1|-p|0.5|-s|123|-n|32"
same_as_ref "sampled non-ASCII prompt = run.c" "-t|0.5|-p|0.95|-s|99|-n|32|-i|Ünïcödé 🐱 café" "-t|0.5|-p|0.95|-s|99|-n|32|-i|Ünïcödé 🐱 café"
same_as_ref "defaults (t 1.0, p 0.9) = run.c" "-s|5|-n|24" "-s|5|-n|24"
same_as_ref "top-p 1 (plain sampling) = run.c" "-t|1|-p|1|-s|4|-n|16" "-t|1|-p|1|-s|4|-n|16"
same_as_ref "-c 16 -n 0 = run.c -n 16" "-c|16|-n|0|-t|0|-i|Once" "-n|16|-t|0|-i|Once"
same_as_ref "-n beyond ctx clamps to ctx" "-c|16|-n|1000|-t|0|-i|Once" "-n|16|-t|0|-i|Once"
# Seed 27 samples BOS (end of story) by step 112. Our run gets 256 steps and run.c only
# 120, so the outputs match only if both stop at that BOS.
same_as_ref "sampled BOS ends generation (s27)" "-t|1.0|-p|0.9|-s|27|-n|256|-i|Once upon a time" "-t|1.0|-p|0.9|-s|27|-n|120|-i|Once upon a time"
same_as_ref_m "synthetic GQA model + tokenizer = run.c" "$DIR/valid_gqa_unshared.bin" "$DIR/tok_gqa50.bin" \
    "-t|1.0|-s|3|-n|16" "-t|1.0|-s|3|-n|16"
same_as_ref_m "synthetic MQA model + tokenizer = run.c" "$DIR/valid_mqa_shared.bin" "$DIR/tok_mqa20.bin" \
    "-t|0.9|-p|0.8|-s|11|-n|8" "-t|0.9|-p|0.8|-s|11|-n|8"
gen "no \" \" token, empty prompt still generates" 0 - "$TOKS_RE" -- "$MODEL" -z "$DIR/tok_nospace.bin" -t 0 -n 8
gen "no -s: seed from the clock, generates" 0 - "$TOKS_RE" -- "$MODEL" -z "$TOK" -n 8
gen "top-k run (baseline)" 0 - "$TOKS_RE" -- "$MODEL" -z "$TOK" -t 1.0 -k 40 -s 9 -n 16
cp "$TMP/out" "$TMP/k1"
gen "top-k is reproducible for a fixed seed" 0 "$TMP/k1" "$TOKS_RE" -- "$MODEL" -z "$TOK" -t 1.0 -k 40 -s 9 -n 16

# --- the oracle gate itself (review M03-02). Positive control: a wrapper that passes
# the reference's status through is accepted. Negative controls: correct output
# followed by a non-zero exit, a signal, a timeout, and no output at all are each
# rejected.
pass_through=(sh -c '"$@"' sh "${QEMU[@]}" "$REF")
saved_ref=("${REF_CMD[@]}"); REF_CMD=("${pass_through[@]}")
same_as_ref "oracle control: pass-through wrapper accepted" "-t|1.0|-p|0.9|-s|42|-n|8|-i|Once" "-t|1.0|-p|0.9|-s|42|-n|8|-i|Once"
REF_CMD=("${saved_ref[@]}")
ref_must_fail "oracle control: correct output then exit 42 rejected" sh -c '"$@"; exit 42' sh "${QEMU[@]}" "$REF"
ref_must_fail "oracle control: correct output then SIGTERM rejected" sh -c '"$@"; kill -TERM $$' sh "${QEMU[@]}" "$REF"
ref_must_fail "oracle control: timeout rejected" timeout 1 sh -c 'sleep 5' sh
ref_must_fail "oracle control: failure with no output rejected" sh -c 'echo "simulated failure" >&2; exit 3' sh
gen "-n 1 prints no tok/s line" 0 - "exact:" -- "$MODEL" -z "$TOK" -t 0 -n 1

# --- writing generated text fails (stdout closed): message, exit 1, no signal
"${QEMU[@]}" "$BIN" "$MODEL" -z "$TOK" -t 0 -n 4 >&- 2>"$TMP/err"
rc=$?
if [ "$rc" -eq 1 ] && [ "$(cat "$TMP/err")" = "$E cannot write generated text to stdout (errno=9)" ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1)); echo "FAIL stdout closed: exit $rc, stderr: $(cat "$TMP/err")" >&2
fi

# --- Milestone 4: output failures give a message and exit 1, never a signal death
# raw_case <name> <want exit> <want stderr (exact)> <exit> <stderr file>
raw_case() {
    local name="$1" want_rc="$2" want_err="$3" rc="$4" errf="$5"
    if [ "$rc" -eq "$want_rc" ] && [ "$(cat "$errf")" = "$want_err" ]; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1)); printf 'FAIL %s: exit %s, stderr: %s\n' "$name" "$rc" "$(cat "$errf")" >&2
    fi
}
"${QEMU[@]}" "$BIN" "$MODEL" -z "$TOK" -t 0 -n 4 >/dev/full 2>"$TMP/err"
raw_case "stdout is /dev/full (ENOSPC)" 1 "$E cannot write generated text to stdout (errno=28)" $? "$TMP/err"

# A pipe whose reader has already gone: SIGPIPE is ignored, so the write fails with
# EPIPE and is reported. Without the policy this is a silent death by SIGPIPE (141).
python3 - "${QEMU[@]}" "$BIN" "$MODEL" -z "$TOK" -t 0 -n 4 >"$TMP/epipe" 2>"$TMP/err" <<'EOF'
import os, subprocess, sys
r, w = os.pipe()
os.close(r)
p = subprocess.run(sys.argv[1:], stdout=w, stderr=subprocess.PIPE)
os.close(w)
sys.stdout.write("%d\n" % p.returncode)
sys.stderr.write(p.stderr.decode())
EOF
raw_case "reader already closed: EPIPE reported, no SIGPIPE" 1 "$E cannot write generated text to stdout (errno=32)" \
    "$(head -n1 "$TMP/epipe")" "$TMP/err"

"${QEMU[@]}" "$BIN" "$DIR/does_not_exist.bin" >"$TMP/out" 2>&-
rc=$?
: >"$TMP/empty"
raw_case "stderr closed, model error: still exit 1" 1 "" "$rc" "$TMP/empty"
"${QEMU[@]}" "$BIN" "$MODEL" -z "$TOK" -t 0 -n 4 >&- 2>&-
raw_case "stdout and stderr both closed: exit 1" 1 "" $? "$TMP/empty"

total=$((pass + fail))
echo "cli tests: $pass passed, $fail failed ($total cases)"
[ "$fail" -eq 0 ]
