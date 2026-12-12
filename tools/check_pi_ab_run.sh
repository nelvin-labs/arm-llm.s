#!/bin/bash
# Reviews M05-09 and M05-11: controls for tools/pi_ab_run.sh, run at its real entry point
# against a fake board. No network: SSH_CMD runs the remote command in a local shell whose
# HOME is a private directory (so ~/m5 is private), SCP_CMD copies with "pi:~" mapped there,
# and PI_AB_SRC is a fake board script that records the prompt it received (byte for byte)
# and writes a CSV with FAKE_PAIRS pairs. The count tools are fakes too.
#
# Must hold:
#   - ordinary and hostile prompts (apostrophe, spaces, newlines, $(...), backticks,
#     quote-breaking, ; | & > <) reach the board unchanged, and no injected command runs;
#   - an INVALID A/B record, a failed reference or engine count, a failed remote run and
#     an invalid label each make the launcher exit non-zero;
#   - a valid run exits 0.
# Run from WSL in the repository root (make devtools).
#
#   tools/check_pi_ab_run.sh            -> the controls against tools/pi_ab_run.sh
#   tools/check_pi_ab_run.sh --mutants  -> the controls must FAIL against copies of the
#                                          launcher with each round-2 defect planted back
set -u
REPO=$(pwd)
if [ "${1:-}" = "--mutants" ]; then
  M=$(mktemp -d /tmp/arm-llm-piabm.XXXXXX)
  src="$REPO/tools/pi_ab_run.sh"
  mrc=0
  mutant() { # description, sed expression
    sed "$2" "$src" > "$M/pi_ab_run.sh"
    if cmp -s "$src" "$M/pi_ab_run.sh"; then echo "MUTANT NOT APPLIED: $1" >&2; mrc=1; return; fi
    if PI_AB_RUN_UNDER_TEST="$M/pi_ab_run.sh" bash "$0" >/dev/null 2>&1; then
      echo "MUTANT SURVIVED: $1" >&2; mrc=1
    else echo "  killed: $1"; fi
  }
  mutant "INVALID summary ignored (M05-09)" 's/^\[ \$srs -eq 0 \] || die.*$/true/'
  mutant "reference count failure ignored (M05-09)" 's/^ref=\$(\$REF_COUNT_CMD "\$STEPS" "\$PROMPT") || die.*$/ref=$($REF_COUNT_CMD "$STEPS" "$PROMPT") || true/'
  mutant "prompt interpolated into the remote command (M05-11)" "s#ab/\$NAME.prompt\" \\\\#ab/\$NAME.prompt; echo '\$PROMPT'\" \\\\#"
  mutant "labels not validated (M05-11)" 's/^  \[\[ \$v =~ .*$/  true/'
  mutant "remote run failure ignored (M05-09)" 's/|| die "the remote A\/B run failed"/|| true/'
  rm -rf "$M"
  [ $mrc -eq 0 ] && echo "pi_ab_run control mutants: all 5 planted defects are caught"
  exit $mrc
fi
UNDER_TEST=${PI_AB_RUN_UNDER_TEST:-$REPO/tools/pi_ab_run.sh}
W=$(mktemp -d /tmp/arm-llm-piab.XXXXXX)
mkdir -p "$W/home" "$W/cwd/tools" "$W/bin"
cp "$UNDER_TEST" "$W/cwd/tools/pi_ab_run.sh"
cp "$REPO/tools/ab_summary.py" "$W/cwd/tools/"
printf 'A\n' > "$W/binA"; printf 'B\n' > "$W/binB"

cat > "$W/bin/fake_ssh" <<EOF
#!/bin/bash
echo "ssh \$*" >> "$W/remote.log"
shift                                   # the host
HOME="$W/home" bash -c "\$1"
EOF
cat > "$W/bin/fake_scp" <<EOF
#!/bin/bash
echo "scp \$*" >> "$W/remote.log"
[ "\$1" = -q ] && shift
src=\${1/#pi:~/$W/home}; dst=\${2/#pi:~/$W/home}
cp "\$src" "\$dst"
EOF
# The fake board script: same arguments as tools/pi_ab.sh. With FAKE_REMOTE_FAIL it still
# writes a complete, valid CSV and then fails, so only the launcher's check of the remote
# status can notice.
cat > "$W/bin/fake_pi_ab.sh" <<'EOF'
#!/bin/bash
cp "$8" "$HOME/received.prompt"
echo "pair,label,clock_before,clock_after,temp_before,temp_after,throttled_before,throttled_after,tok_s,wall_s,stdout_sha256,flag" > "$1"
for p in $(seq 1 "${FAKE_PAIRS:-10}"); do
  echo "$p,$4,1400000000,1400000000,45.0,47.0,0x0,0x0,10.0,2.0,abcdef0123456789aa,ok" >> "$1"
  echo "$p,$6,1400000000,1400000000,45.0,47.0,0x0,0x0,11.0,2.0,abcdef0123456789aa,ok" >> "$1"
done
[ "${FAKE_REMOTE_FAIL:-0}" = 1 ] && exit 3
exit 0
EOF
# The fake count tools print a complete, valid result; with *_FAIL they then exit 37
# (right output, non-zero status: the case from review M05-09).
cat > "$W/bin/fake_ref" <<'EOF'
#!/bin/bash
echo "reference_calls=255 steps=$1 sha=abcdef0123456789 prompt=x"
[ "${FAKE_REF_FAIL:-0}" = 1 ] && exit 37
exit 0
EOF
cat > "$W/bin/fake_eng" <<'EOF'
#!/bin/bash
echo "engine_calls=255 steps=$1 sha=abcdef0123456789 prompt=x"
[ "${FAKE_ENG_FAIL:-0}" = 1 ] && exit 37
exit 0
EOF
chmod +x "$W/bin/"*

launch() { # name labelA labelB prompt -> launcher status
  ( cd "$W/cwd" && STAGE="$W/stage" SSH_CMD="$W/bin/fake_ssh" SCP_CMD="$W/bin/fake_scp" \
      PI_AB_SRC="$W/bin/fake_pi_ab.sh" REF_COUNT_CMD="$W/bin/fake_ref" ENG_COUNT_CMD="$W/bin/fake_eng" \
      bash tools/pi_ab_run.sh "$1" "$2" "$W/binA" "$3" "$W/binB" 10 255 "$4" >/dev/null 2>&1 )
}
rc=0
fail() { echo "CONTROL FAILED: $*" >&2; rc=1; }
injected() { find "$W" -name 'INJECTED*' | grep -q .; }

prompts=(
  "Lily and Tom went to the big forest"
  "Lily's little dog"
  "two  spaces and a	tab"
  $'first line\nsecond line\n'
  '$(touch "$HOME/INJECTED1")'
  '`touch "$HOME/INJECTED2"`'
  "'; touch \"\$HOME/INJECTED3\"; echo '"
  '"; touch "$HOME/INJECTED4"; echo "'
  'a; touch $HOME/INJECTED5 | cat & echo > /dev/null < /dev/null \\ end'
)
i=0
for p in "${prompts[@]}"; do
  i=$((i + 1))
  rm -f "$W/home/received.prompt"
  if ! launch "case$i" A B "$p"; then fail "prompt $i: valid run exited non-zero"; continue; fi
  printf '%s' "$p" > "$W/expected.prompt"
  cmp -s "$W/expected.prompt" "$W/home/received.prompt" || fail "prompt $i did not reach the board byte for byte"
done
injected && fail "a prompt was executed as shell code: $(find "$W" -name 'INJECTED*')"

FAKE_PAIRS=1 launch bad1 A B "x" && fail "a one-pair (INVALID) record did not fail the launcher"
FAKE_REF_FAIL=1 launch bad2 A B "x" && fail "a failed reference count did not fail the launcher"
FAKE_ENG_FAIL=1 launch bad3 A B "x" && fail "a failed engine count did not fail the launcher"
FAKE_REMOTE_FAIL=1 launch bad4 A B "x" && fail "a failed remote run did not fail the launcher"
# Invalid names/labels must be refused before ANY remote action (no ssh or scp at all).
refused_early() { # name labelA labelB description
  rm -f "$W/remote.log"
  launch "$1" "$2" "$3" "x" && { fail "$4 was accepted"; return; }
  [ -s "$W/remote.log" ] && fail "$4 reached the board before being refused: $(head -1 "$W/remote.log")"
}
refused_early 'bad;5' A B "a name with ';'"
refused_early bad6 'A B' B "a label with a space"
refused_early bad7 A 'B$(touch INJECTED6)' "a label with \$( )"
refused_early bad8 "A'" B "a label with a quote"
injected && fail "a label was executed as shell code"

rm -rf "$W"
[ $rc -eq 0 ] && echo "pi_ab_run controls passed: ${#prompts[@]} prompts reach the board unchanged and none executes; INVALID record, failed counts, failed remote run and bad labels all fail the launcher"
exit $rc
