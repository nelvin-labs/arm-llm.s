#!/bin/bash
# Runs ON the Pi, in ~/m5. Where does generation spend its time? Uses the debug build
# (same code as production, plus symbols) under perf, at a short and a long generation:
#   n=16:  positions 0..15, almost no attention work
#   n=255: positions 0..254, attention grows with the position
# Prints perf stat counters and a flat per-symbol profile for each.
set -u
ORIG=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor)
trap 'echo "$ORIG" | sudo tee /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor >/dev/null' EXIT
echo performance | sudo tee /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor >/dev/null
cd ~/m5
for n in 16 255; do
  echo "===== n=$n  $(vcgencmd measure_clock arm) $(vcgencmd measure_temp) $(vcgencmd get_throttled)"
  sudo perf stat -e cycles,instructions,cache-misses,cache-references,L1-dcache-load-misses,L1-dcache-loads \
    ./arm-llm-debug stories15M.bin -z tokenizer.bin -t 0 -n $n -i "Once upon a time" 2>&1 >/dev/null \
    | grep -Ev '^\s*$'
  sudo perf record -q -e cycles -F 4000 -o perf-n$n.data \
    ./arm-llm-debug stories15M.bin -z tokenizer.bin -t 0 -n $n -i "Once upon a time" >/dev/null 2>&1
  sudo perf report -q -i perf-n$n.data --stdio --sort symbol 2>/dev/null | grep -v '^#' | grep -v '^$' | head -15
  echo "   after: $(vcgencmd measure_clock arm) $(vcgencmd measure_temp) $(vcgencmd get_throttled)"
  sleep 30
done
