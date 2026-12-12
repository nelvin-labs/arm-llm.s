#!/bin/bash
# Runs ON the Raspberry Pi 3 Model A+ (copied there by tools/pi_m5_step0.sh).
# Repeated engine runs with the board state recorded around each one, following the
# target-board protocol in PLAN.md (Milestone 6): governor fixed, cool-down between runs,
# clock / temperature / get_throttled before and after, flagged runs marked.
#
#   pi_bench.sh <csv-out> <label> <runs> <binary> <model> <tokenizer> <steps> [governor]
#
# One CSV row per run:
#   label,run,clock_before,clock_after,temp_before,temp_after,throttled_before,
#   throttled_after,tok_s,wall_s,stdout_sha256,flag
# flag is "ok", or names why the run is not comparable (clock change, throttle bits).
set -u
OUT=$1; LABEL=$2; RUNS=$3; BIN=$4; MODEL=$5; TOK=$6; STEPS=$7; GOV=${8:-performance}
COOL_BELOW=48      # degrees C to wait for before each run (the bare board idles at ~45)
COOL_MAX=180       # seconds to wait at most

ORIG_GOV=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor)
restore() { echo "$ORIG_GOV" | sudo tee /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor >/dev/null; }
trap restore EXIT
echo "$GOV" | sudo tee /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor >/dev/null

clock() { vcgencmd measure_clock arm | sed 's/.*=//'; }
temp()  { vcgencmd measure_temp | sed "s/temp=//; s/'C//"; }
thr()   { vcgencmd get_throttled | sed 's/.*=//'; }

[ -f "$OUT" ] || echo "label,run,clock_before,clock_after,temp_before,temp_after,throttled_before,throttled_after,tok_s,wall_s,stdout_sha256,flag" > "$OUT"

for i in $(seq 1 "$RUNS"); do
  waited=0
  while awk -v t="$(temp)" -v lim="$COOL_BELOW" 'BEGIN{exit !(t > lim)}' && [ $waited -lt $COOL_MAX ]; do
    sleep 5; waited=$((waited + 5))
  done
  cb=$(clock); tb=$(temp); hb=$(thr)
  t0=$(date +%s.%N)
  "$BIN" "$MODEL" -z "$TOK" -t 0 -n "$STEPS" -i "Once upon a time" > /tmp/pi_bench_out.txt 2> /tmp/pi_bench_err.txt
  rc=$?
  t1=$(date +%s.%N)
  ca=$(clock); ta=$(temp); ha=$(thr)
  tps=$(sed -n 's/.*achieved tok\/s: *//p' /tmp/pi_bench_err.txt)
  wall=$(awk -v a="$t1" -v b="$t0" 'BEGIN{printf "%.3f", a - b}')
  sha=$(sha256sum /tmp/pi_bench_out.txt | cut -d' ' -f1)
  flag=ok
  [ "$rc" != 0 ] && flag="exit=$rc"
  # vcgencmd's reading jitters by a few kHz (1400002000 vs 1400000000); a real change is
  # a step of at least 100 MHz, so anything under 1 MHz is the same clock.
  awk -v a="$cb" -v b="$ca" 'BEGIN{d=a-b; if (d<0) d=-d; exit !(d >= 1000000)}' && flag="$flag;clock-changed"
  [ "$hb" != "0x0" ] || [ "$ha" != "0x0" ] && flag="$flag;throttled=$hb/$ha"
  [ "$flag" != ok ] && flag=${flag#ok;}
  echo "$LABEL,$i,$cb,$ca,$tb,$ta,$hb,$ha,${tps:-NA},$wall,$sha,$flag" >> "$OUT"
done
echo "done: $RUNS runs of $LABEL -> $OUT (governor restored to $ORIG_GOV)"
