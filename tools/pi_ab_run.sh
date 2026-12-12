#!/bin/bash
# Milestone 5 (WSL, repository root): one A/B comparison on the Pi 3 A+.
#
#   tools/pi_ab_run.sh <name> <labelA> <binA> <labelB> <binB> [pairs=10] [steps=64] [prompt]
#
# Copies both binaries, the board script and the prompt to ~/m5/ab on the Pi, runs the
# interleaved pairs, fetches the CSV to bench/m5/<name>.csv and writes the keep-rule
# summary to bench/m5/<name>.txt. The model and tokenizer are already in ~/m5.
#
# Reviews M05-09/M05-11 (round 2):
#   - every step's status is checked; the launcher exits non-zero if a copy, the remote
#     run, a count or the summary fails, and an INVALID A/B record fails it (status 1);
#   - the prompt is sent as a file (scp), never interpolated into the remote shell
#     command; every other value in that command (name, labels, counts) must match
#     [A-Za-z0-9._-]+ or be digits, or the launcher refuses to run.
# Review M05-10: the summary states the ENGINE's own forward-call count (a direct count,
# tools/count_engine_calls.sh, on the current production build) and the reference's, and
# whether every Pi run printed the same bytes. Equal bytes alone prove nothing about
# the count; the direct count does.
#
# STAGE (default build/bench) is where files are staged; keep it outside build/ if a
# `make clean` may run meanwhile. SSH_CMD, SCP_CMD, PI_AB_SRC, REF_COUNT_CMD and
# ENG_COUNT_CMD exist for tools/check_pi_ab_run.sh (fake board, no network).
set -u
NAME=$1; LA=$2; BA=$3; LB=$4; BB=$5; PAIRS=${6:-10}; STEPS=${7:-64}; PROMPT=${8:-Once upon a time}
PI=${PI:-pi}
STAGE=${STAGE:-build/bench}
SSH_CMD=${SSH_CMD:-ssh}
SCP_CMD=${SCP_CMD:-scp}
PI_AB_SRC=${PI_AB_SRC:-tools/pi_ab.sh}
REF_COUNT_CMD=${REF_COUNT_CMD:-bash tools/count_positions.sh}
ENG_COUNT_CMD=${ENG_COUNT_CMD:-bash tools/count_engine_calls.sh}
die() { echo "pi_ab_run: $*" >&2; exit 1; }

for v in "$NAME" "$LA" "$LB"; do
  [[ $v =~ ^[A-Za-z0-9._-]+$ ]] || die "name/label '$v' must match [A-Za-z0-9._-]+"
done
[[ $PAIRS =~ ^[0-9]+$ && $STEPS =~ ^[0-9]+$ ]] || die "pairs and steps must be decimal numbers"
[[ $PI =~ ^[A-Za-z0-9._@-]+$ ]] || die "host '$PI' must match [A-Za-z0-9._@-]+"
[ -f "$BA" ] && [ -f "$BB" ] || die "binary not found: $BA or $BB"

mkdir -p "$STAGE" bench/m5 || die "cannot create $STAGE"
tr -d '\r' < "$PI_AB_SRC" > "$STAGE/pi_ab.sh" || die "cannot stage $PI_AB_SRC"
printf '%s' "$PROMPT" > "$STAGE/$NAME.prompt" || die "cannot stage the prompt"
$SSH_CMD "$PI" 'mkdir -p ~/m5/ab' || die "ssh: mkdir failed"
$SCP_CMD -q "$STAGE/pi_ab.sh" "$PI:~/m5/" || die "scp pi_ab.sh failed"
$SCP_CMD -q "$BA" "$PI:~/m5/ab/$LA" || die "scp $BA failed"
$SCP_CMD -q "$BB" "$PI:~/m5/ab/$LB" || die "scp $BB failed"
$SCP_CMD -q "$STAGE/$NAME.prompt" "$PI:~/m5/ab/$NAME.prompt" || die "scp prompt failed"
# Only validated tokens appear in this command; the prompt travels as ab/$NAME.prompt.
$SSH_CMD "$PI" "chmod +x ~/m5/pi_ab.sh ~/m5/ab/$LA ~/m5/ab/$LB && cd ~/m5 && ./pi_ab.sh ab/$NAME.csv $STEPS $PAIRS $LA ./ab/$LA $LB ./ab/$LB ab/$NAME.prompt" \
  || die "the remote A/B run failed"
$SCP_CMD -q "$PI:~/m5/ab/$NAME.csv" "bench/m5/$NAME.csv" || die "scp of the CSV failed"

ref=$($REF_COUNT_CMD "$STEPS" "$PROMPT") || die "reference count failed"
eng=$($ENG_COUNT_CMD "$STEPS" "$PROMPT") || die "engine count failed"
ref_calls=$(echo "$ref" | sed -n 's/^reference_calls=\([0-9][0-9]*\) .*/\1/p')
eng_calls=$(echo "$eng" | sed -n 's/^engine_calls=\([0-9][0-9]*\) .*/\1/p')
eng_sha=$(echo "$eng" | sed -n 's/.* sha=\([0-9a-f]*\) .*/\1/p')
[ -n "$ref_calls" ] && [ -n "$eng_calls" ] && [ -n "$eng_sha" ] || die "unusable count output"
pisha=$(tail -n +2 "bench/m5/$NAME.csv" | cut -d, -f11 | cut -c1-16 | sort -u | tr '\n' ' ')
same=no; [ "$pisha" = "$eng_sha " ] && same=yes

summary=$(python3 tools/ab_summary.py "bench/m5/$NAME.csv" "$LA" "$LB")
srs=$?
{ echo "A: $LA = $BA ($(sha256sum "$BA" | cut -c1-16))"
  echo "B: $LB = $BB ($(sha256sum "$BB" | cut -c1-16))"
  echo "$PAIRS pairs, up to $STEPS steps, prompt $(printf '%q' "$PROMPT"), greedy"
  echo "positions executed: $eng_calls (engine, direct count on the production build under QEMU; reference run.c: $ref_calls)"
  echo "every Pi run's stdout equals that engine run's stdout ($eng_sha): $same"
  echo "$summary"; } > "bench/m5/$NAME.txt" || die "cannot write the summary"
cat "bench/m5/$NAME.txt"
[ $srs -eq 0 ] || die "the A/B record is not valid (ab_summary status $srs)"
