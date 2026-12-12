#!/bin/bash
# Runs ON the Raspberry Pi 3 Model A+ (Milestone 6; PLAN.md, Milestone 6). One benchmark
# cell: every listed build on one workload, in one cache state, for a number of rounds.
#
#   pi_m6_bench.sh <out-dir> <cell> <mode> <cache> <prompt-file> <steps> <rounds> <label>...
#
#   mode    run      each run under /usr/bin/time (wall, RSS, faults, CPU, switches)
#           perf:G1  each run under perf stat with event group G1 (or perf:G2)
#   cache   warm     one untimed warm-up run first; the model stays in the page cache
#           cold     the page cache is dropped before every run
#   label   an executable bin/<label> next to this script
#
# Board protocol (PLAN.md): governor "performance" for the cell, read back on every CPU;
# restored and read back before the CSV is published (and tried again on any other exit);
# a cool-down to below 48 C (at most 180 s) before every run; clock, temperature and
# get_throttled before and after every run. A clock change of 1 MHz or more
# (clock-changed), a clock 1 MHz or more off 1.4 GHz (clock-not-nominal) or throttle
# bits flag the run; tools/m6_summary.py re-derives each flag from these probes.
# A failed wall-clock read or a non-positive wall time stops the cell (review M06-02).
# Order: round r runs the labels rotated by r-1 (a Latin square), so drift favours none.
#
# Output: <out-dir>/<cell>.csv (written as .part, renamed only when the cell completes),
# and per run <out-dir>/<cell>/<label>-rNN.err (the engine's stderr: tok/s, or the trace)
# plus .perf for perf mode. Any failure of the protocol itself (governor, cache drop,
# a probe) stops the cell with exit 1 and leaves no .csv. An engine that exits non-zero
# is recorded with its status and flagged; tools/m6_summary.py refuses such a cell.
#
# The prompt is a FILE read byte for byte (review M05-11), never shell text. Every name
# is validated before anything runs.
#
# Overridable only for the fake-board checks (tools/check_pi_m6.sh): TIME_CMD,
# CPUFREQ_DIR, DROP_CACHES. vcgencmd, sudo and perf are found on PATH.
set -u
TIME_CMD=${TIME_CMD:-/usr/bin/time}
CPUFREQ_DIR=${CPUFREQ_DIR:-/sys/devices/system/cpu}
DROP_CACHES=${DROP_CACHES:-/proc/sys/vm/drop_caches}
die() { echo "pi_m6_bench.sh: $*" >&2; exit 1; }
[ $# -ge 8 ] || die "usage: <out-dir> <cell> <mode> <cache> <prompt-file> <steps> <rounds> <label>..."
OUT=$1; CELL=$2; MODE=$3; CACHE=$4; PFILE=$5; STEPS=$6; ROUNDS=$7; shift 7
LABELS=("$@")
NAME='^[A-Za-z0-9._-]+$'
[[ $CELL =~ $NAME ]] || die "bad cell name '$CELL'"
[[ $STEPS =~ ^[0-9]+$ ]] && [ "$STEPS" -ge 1 ] || die "bad steps '$STEPS'"
[[ $ROUNDS =~ ^[0-9]+$ ]] && [ "$ROUNDS" -ge 1 ] && [ "$ROUNDS" -le 99 ] || die "bad rounds '$ROUNDS'"
case $CACHE in warm|cold) ;; *) die "bad cache state '$CACHE'";; esac
G1="cycles:u,instructions:u,armv8_cortex_a53/l1d_cache_refill/u,armv8_cortex_a53/l1d_cache/u,armv8_cortex_a53/l2d_cache/u,armv8_cortex_a53/l2d_cache_refill/u"
G2="cycles:u,armv8_cortex_a53/bus_access/u,armv8_cortex_a53/mem_access/u,armv8_cortex_a53/l1d_tlb_refill/u,armv8_cortex_a53/br_mis_pred/u,armv8_cortex_a53/l1i_cache_refill/u"
case $MODE in run) EVENTS=;; perf:G1) EVENTS=$G1;; perf:G2) EVENTS=$G2;; *) die "bad mode '$MODE'";; esac
HERE=$(cd "$(dirname "$0")" && pwd) || die "cannot find the script directory"
MODEL=$HERE/stories15M.bin; TOK=$HERE/tokenizer.bin
[ -f "$MODEL" ] && [ -f "$TOK" ] || die "model or tokenizer missing in $HERE"
for l in "${LABELS[@]}"; do
  [[ $l =~ $NAME ]] || die "bad label '$l'"
  [ -x "$HERE/bin/$l" ] || die "no executable bin/$l"
done
[ -f "$PFILE" ] || die "prompt file $PFILE not found"
PROMPT=
IFS= read -r -d '' PROMPT < "$PFILE"   # the whole file; status 1 at EOF is expected
[ -n "$PROMPT" ] || die "empty prompt in $PFILE"
mkdir -p "$OUT/$CELL" || die "cannot create $OUT/$CELL"
CSV=$OUT/$CELL.csv
[ ! -e "$CSV" ] || die "$CSV already exists (the cell is complete; remove it to rerun)"
PART=$CSV.part

COOL_BELOW=48; COOL_MAX=180
num() { [[ $1 =~ ^[0-9]+(\.[0-9]+)?$ ]]; }
clock() { local v; v=$(vcgencmd measure_clock arm) || return 1; v=${v#*=}; num "$v" || return 1; echo "$v"; }
temp()  { local v; v=$(vcgencmd measure_temp) || return 1; v=${v#temp=}; v=${v%\'C}; num "$v" || return 1; echo "$v"; }
thr()   { local v; v=$(vcgencmd get_throttled) || return 1; v=${v#throttled=}; [[ $v =~ ^0x[0-9a-fA-F]+$ ]] || return 1; echo "$v"; }

NOMINAL_HZ=1400000000   # BCM2837B0 (CLAUDE.md); a run off it by 1 MHz or more is flagged
now() { local v; v=$(date +%s.%N) || return 1; [[ $v =~ ^[0-9]+\.[0-9]+$ ]] || return 1; echo "$v"; }
off_nominal() { # clock-before clock-after: true if either is 1 MHz or more off NOMINAL_HZ
  awk -v a="$1" -v b="$2" -v n="$NOMINAL_HZ" 'BEGIN{d=a-n; if (d<0) d=-d; e=b-n; if (e<0) e=-e; exit !(d >= 1000000 || e >= 1000000)}'
}

ORIG_GOV=$(cat "$CPUFREQ_DIR"/cpu0/cpufreq/scaling_governor) || die "cannot read the governor"
[[ $ORIG_GOV =~ ^[a-z]+$ ]] || die "unexpected governor '$ORIG_GOV'"
govs_are() { # governor: every CPU's governor reads back as it
  local g v
  for g in "$CPUFREQ_DIR"/cpu*/cpufreq/scaling_governor; do v=$(cat "$g") && [ "$v" = "$1" ] || return 1; done
}
set_gov() { echo "$1" | sudo -n tee "$CPUFREQ_DIR"/cpu*/cpufreq/scaling_governor > /dev/null && govs_are "$1"; }
# The normal path restores the governor (and checks it) before the CSV is published
# (review M06-02). On any other exit the trap tries again, keeps a failure status, and
# turns an otherwise successful exit into a failure if the restore fails.
RESTORED=0
on_exit() {
  local rc=$?
  if [ $RESTORED = 0 ] && ! set_gov "$ORIG_GOV"; then
    echo "pi_m6_bench.sh: restoring the governor to $ORIG_GOV failed" >&2
    [ $rc != 0 ] || rc=1
  fi
  exit $rc
}
trap on_exit EXIT
set_gov performance \
  || die "cannot set the performance governor"

engine() { # label -> runs the engine once with the workload; stdout and stderr to files
  "$HERE/bin/$1" "$MODEL" -z "$TOK" -t 0 -n "$STEPS" -i "$PROMPT"
}

if [ "$CACHE" = warm ]; then   # one untimed run warms the shared model file for every build
  engine "${LABELS[0]}" > /dev/null 2>&1 || die "warm-up run of ${LABELS[0]} failed"
fi

echo "cell,mode,cache,round,label,clock_before,clock_after,temp_before,temp_after,throttled_before,throttled_after,exit,tok_s,wall_s,max_rss_kb,major_faults,minor_faults,user_s,sys_s,cpu_pct,vol_cs,invol_cs,stdout_sha256,flag" \
  > "$PART" || die "cannot write $PART"

K=${#LABELS[@]}
for ((r = 1; r <= ROUNDS; r++)); do
  for ((i = 0; i < K; i++)); do
    l=${LABELS[$(( (i + r - 1) % K ))]}
    rr=$(printf '%02d' "$r")
    waited=0
    while t=$(temp) && awk -v t="$t" -v lim="$COOL_BELOW" 'BEGIN{exit !(t > lim)}' && [ $waited -lt $COOL_MAX ]; do
      sleep 5; waited=$((waited + 5))
    done
    temp > /dev/null || die "temperature probe failed"
    if [ "$CACHE" = cold ]; then
      sync || die "sync failed"
      echo 3 | sudo -n tee "$DROP_CACHES" > /dev/null || die "cannot drop the page cache"
    fi
    cb=$(clock) && tb=$(temp) && hb=$(thr) || die "board probe failed before $l round $r"
    ERR=$OUT/$CELL/$l-r$rr.err; TF=$OUT/$CELL/$l-r$rr.time; PF=$OUT/$CELL/$l-r$rr.perf
    t0=$(now) || die "wall-clock read failed before $l round $r"
    if [ "$MODE" = run ]; then
      $TIME_CMD -o "$TF" -f "%e %U %S %P %M %F %R %w %c" "$HERE/bin/$l" "$MODEL" -z "$TOK" -t 0 -n "$STEPS" -i "$PROMPT" \
        > "$OUT/$CELL/stdout.tmp" 2> "$ERR"
      rc=$?
    else
      perf stat -x, -o "$PF" -e "{$EVENTS}" -- "$HERE/bin/$l" "$MODEL" -z "$TOK" -t 0 -n "$STEPS" -i "$PROMPT" \
        > "$OUT/$CELL/stdout.tmp" 2> "$ERR"
      rc=$?
    fi
    t1=$(now) || die "wall-clock read failed after $l round $r"
    ca=$(clock) && ta=$(temp) && ha=$(thr) || die "board probe failed after $l round $r"
    sha=$(sha256sum < "$OUT/$CELL/stdout.tmp") || die "sha256sum failed"
    sha=${sha%% *}
    # Exactly one rate line, or NA (which tools/m6_summary.py refuses); never a guess.
    tps=$(sed -n 's/^achieved tok\/s: *\([0-9][0-9.]*\)$/\1/p' "$ERR")
    [[ $tps =~ ^[0-9.]+$ ]] || tps=
    wall=$(awk -v a="$t1" -v b="$t0" 'BEGIN{printf "%.4f", a - b}') || die "wall time computation failed"
    awk -v w="$wall" 'BEGIN{exit !(w > 0)}' || die "non-positive wall time '$wall' for $l round $r"
    e=; U=; S=; P=; M=; F=; R=; w=; c=
    if [ "$MODE" = run ]; then
      # GNU time prints "Command exited with non-zero status N" first on a failure.
      read -r e U S P M F R w c < <(tail -n 1 "$TF") || die "no /usr/bin/time record for $l round $r"
      P=${P%\%}
    fi
    flag=ok
    [ "$rc" = 0 ] || flag="$flag;exit=$rc"
    awk -v a="$cb" -v b="$ca" 'BEGIN{d=a-b; if (d<0) d=-d; exit !(d >= 1000000)}' && flag="$flag;clock-changed"
    off_nominal "$cb" "$ca" && flag="$flag;clock-not-nominal"
    (( hb != 0 || ha != 0 )) && flag="$flag;throttled=$hb/$ha"
    [ "$flag" = ok ] || flag=${flag#ok;}
    echo "$CELL,$MODE,$CACHE,$r,$l,$cb,$ca,$tb,$ta,$hb,$ha,$rc,${tps:-NA},$wall,${M:-NA},${F:-NA},${R:-NA},${U:-NA},${S:-NA},${P:-NA},${w:-NA},${c:-NA},$sha,$flag" \
      >> "$PART" || die "cannot append to $PART"
  done
done
rm -f -- "$OUT/$CELL/stdout.tmp"
set_gov "$ORIG_GOV" || die "restoring the governor to $ORIG_GOV failed; $PART left incomplete"
RESTORED=1
mv -- "$PART" "$CSV" || die "cannot finish $CSV"
echo "done: cell $CELL ($MODE, $CACHE), $ROUNDS rounds x $K builds, governor restored to $ORIG_GOV"
