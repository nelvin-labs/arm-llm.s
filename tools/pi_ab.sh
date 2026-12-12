#!/bin/bash
# Runs ON the Pi, in ~/m5 (copied there by tools/pi_ab_run.sh). Interleaved A/B timing of
# two engine binaries on the same workload, following the board protocol (PLAN.md,
# Milestone 6): governor fixed for the session and restored afterwards, a cool-down
# before every run, clock / temperature / get_throttled around every run.
#
#   pi_ab.sh <csv-out> <steps> <pairs> <labelA> <binA> <labelB> <binB> [prompt-file]
#
# Pairs alternate A,B then B,A (ABBA), so a slow drift does not favour either side.
# CSV columns as in pi_bench.sh, plus the pair number. Generation stops at BOS, so
# <steps> is only a maximum; tools/count_engine_calls.sh gives the positions a workload
# really executes (reviews M05-04, M05-10).
#
# Review M05-11: the prompt arrives as a FILE, read byte for byte, never as shell text,
# so apostrophes, newlines and shell metacharacters are passed to the engine as data.
# Without a prompt file the prompt is "Once upon a time".
#
# Cool-down: wait for < 48 C before each run (at most 180 s). PLAN.md's step-0 protocol
# said 45 C; the bare board idles at about 45 C, so that wait always ran to its limit.
# The deviation is recorded in PROGRESS.md (review M05-07).
set -u
OUT=$1; STEPS=$2; PAIRS=$3; LA=$4; BA=$5; LB=$6; BB=$7
PROMPT="Once upon a time"
if [ $# -ge 8 ]; then
  [ -f "$8" ] || { echo "pi_ab.sh: prompt file $8 not found" >&2; exit 2; }
  IFS= read -r -d '' PROMPT < "$8" || true   # whole file, trailing newlines included
fi
MODEL=stories15M.bin; TOK=tokenizer.bin
COOL_BELOW=48; COOL_MAX=180

ORIG_GOV=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor)
trap 'echo "$ORIG_GOV" | sudo tee /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor >/dev/null' EXIT
echo performance | sudo tee /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor >/dev/null

clock() { vcgencmd measure_clock arm | sed 's/.*=//'; }
temp()  { vcgencmd measure_temp | sed "s/temp=//; s/'C//"; }
thr()   { vcgencmd get_throttled | sed 's/.*=//'; }

echo "pair,label,clock_before,clock_after,temp_before,temp_after,throttled_before,throttled_after,tok_s,wall_s,stdout_sha256,flag" > "$OUT"
one() { # pair label binary
  local waited=0
  while awk -v t="$(temp)" -v lim="$COOL_BELOW" 'BEGIN{exit !(t > lim)}' && [ $waited -lt $COOL_MAX ]; do
    sleep 5; waited=$((waited + 5))
  done
  local cb tb hb ca ta ha t0 t1 rc tps wall sha flag
  cb=$(clock); tb=$(temp); hb=$(thr)
  t0=$(date +%s.%N)
  "$3" "$MODEL" -z "$TOK" -t 0 -n "$STEPS" -i "$PROMPT" > /tmp/ab_out.txt 2> /tmp/ab_err.txt
  rc=$?
  t1=$(date +%s.%N)
  ca=$(clock); ta=$(temp); ha=$(thr)
  tps=$(sed -n 's/.*achieved tok\/s: *//p' /tmp/ab_err.txt)
  wall=$(awk -v a="$t1" -v b="$t0" 'BEGIN{printf "%.3f", a - b}')
  sha=$(sha256sum /tmp/ab_out.txt | cut -d' ' -f1)
  flag=ok
  [ "$rc" != 0 ] && flag="$flag;exit=$rc"
  awk -v a="$cb" -v b="$ca" 'BEGIN{d=a-b; if (d<0) d=-d; exit !(d >= 1000000)}' && flag="$flag;clock-changed"
  { [ "$hb" != "0x0" ] || [ "$ha" != "0x0" ]; } && flag="$flag;throttled=$hb/$ha"
  [ "$flag" != ok ] && flag=${flag#ok;}
  echo "$1,$2,$cb,$ca,$tb,$ta,$hb,$ha,${tps:-NA},$wall,$sha,$flag" >> "$OUT"
}
for p in $(seq 1 "$PAIRS"); do
  if [ $((p % 2)) = 1 ]; then one "$p" "$LA" "$BA"; one "$p" "$LB" "$BB"
  else one "$p" "$LB" "$BB"; one "$p" "$LA" "$BA"; fi
done
echo "done: $PAIRS pairs, $LA vs $LB, up to $STEPS steps, prompt \"$PROMPT\" -> $OUT (governor restored to $ORIG_GOV)"
