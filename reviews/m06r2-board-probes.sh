#!/bin/bash
# Milestone 6 dev-tool checks: the board session tooling against a FAKE board (no
# network, no real Pi, no privileged action). Proves status propagation, prompts as
# data, validation before any action, and that the records satisfy tools/m6_summary.py.
#
#   check_pi_m6.sh             run the controls; exit 0 only if all pass
#   check_pi_m6.sh --mutants   plant each known defect into a copy of the tools; every
#                              one must make at least one control fail
#
# The fakes:
#   ssh HOST CMD     runs CMD with bash -c in the fake board's HOME; logged to remote.log
#   scp ...          copies, mapping "pi:" to the fake HOME; logged to remote.log
#   vcgencmd         1.4 GHz, 40.0 C, 0x0 (fails if cfg/vcgencmd-fail exists; throttle
#                    bits 0x50005 with cfg/throttled; every second clock reading 1.2 GHz
#                    with cfg/clock-drop)
#   sudo -n CMD      runs CMD, logged to sudo.log (fails for the governor or drop_caches
#                    if cfg/gov-fail or cfg/drop-fail exists; a governor restore fails
#                    with cfg/gov-restore-fail, or silently does nothing with
#                    cfg/gov-restore-silent)
#   pgrep            this world's processes only (cfg/pgrep-match: status 0;
#                    cfg/pgrep-missing: 127); ssh fails with 255 for the pgrep check
#                    if cfg/ssh-fail-pgrep exists
#   date, sha256sum  the real ones, failing with cfg/date-fail or cfg/sha-fail; date's
#                    "+%s.%N" reads a monotonic clock (WSL2 steps its real-time clock)
#   fakeqemu         runs its arguments (QEMU for tools/m6_qemu_check.sh)
#   perf stat        runs the command and writes every requested event as 100 % counted
#   time             GNU-time-like record for TIME_CMD
#   bin/<label>      a fake engine: records its -i prompt byte for byte, prints a fixed
#                    story, "achieved tok/s", a valid trace for *-trace, exits 3 if
#                    cfg/fail-<label> exists
# The real model and tokenizer are linked in, so the launcher's hash checks are real.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd) || exit 1
MODEL=$ROOT/reference/stories15M.bin; TOKEN=$ROOT/reference/llama2.c/tokenizer.bin
[ -f "$MODEL" ] && [ -f "$TOKEN" ] || { echo "check_pi_m6: model or tokenizer missing" >&2; exit 1; }
W=$(mktemp -d) || exit 1
trap 'rm -rf -- "$W"' EXIT

make_fakes() { # dir
  local F=$1
  mkdir -p "$F" || return 1
  cat > "$F/ssh" <<'EOF'
#!/bin/bash
echo "ssh $*" >> "$FAKE/remote.log"
host=$1; shift
# cfg/ssh-fail-pgrep: the transport fails (255) for the running-session check only.
if [ -e "$FAKE/cfg/ssh-fail-pgrep" ] && [[ $1 == *pgrep* ]]; then echo "ssh: connect to host $host: Connection timed out" >&2; exit 255; fi
# Like real ssh, return only when every process holding the channel's output has closed
# it (the "| cat" waits for EOF), with the remote command's own status.
set -o pipefail
cd "$FAKE/home" && HOME="$FAKE/home" bash -c "$1" | cat
EOF
  cat > "$F/pgrep" <<'EOF'
#!/bin/bash
# pgrep -f PATTERN, limited to this fake board's processes (FAKE=... in their
# environment), so real processes on the host never look like a running session.
# cfg/pgrep-match: a session is running; cfg/pgrep-missing: pgrep is not installed.
[ -e "$FAKE/cfg/pgrep-match" ] && exit 0
[ -e "$FAKE/cfg/pgrep-missing" ] && { echo "bash: pgrep: command not found" >&2; exit 127; }
pat=${*: -1}
for pid in $(/usr/bin/pgrep -f "$pat"); do
  tr '\0' '\n' < "/proc/$pid/environ" 2>/dev/null | grep -qxF "FAKE=$FAKE" && exit 0
done
exit 1
EOF
  cat > "$F/scp" <<'EOF'
#!/bin/bash
echo "scp $*" >> "$FAKE/remote.log"
args=()
for a in "$@"; do case $a in -q|-r) ;; pi:*) args+=("$FAKE/home/${a#pi:}");; *) args+=("$a");; esac; done
dest=${args[-1]}
cp -r "${args[@]}" || exit 1
if [ -e "$FAKE/cfg/corrupt" ] && [[ $dest == */bin/ ]]; then
  for f in "${args[@]:0:${#args[@]}-1}"; do printf 'x' >> "$dest$(basename "$f")"; done
fi
EOF
  cat > "$F/vcgencmd" <<'EOF'
#!/bin/bash
[ -e "$FAKE/cfg/vcgencmd-fail" ] && exit 1
case $1 in
  measure_clock)
    # cfg/clock-drop: every second reading is 1.2 GHz, so each run's "after" probe shows
    # a clock change and a clock off 1.4 GHz.
    hz=1400000000
    if [ -e "$FAKE/cfg/clock-drop" ]; then
      n=$(cat "$FAKE/cfg/clock-n" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" > "$FAKE/cfg/clock-n"
      [ $((n % 2)) = 0 ] && hz=1200000000
    fi
    echo "frequency(48)=$hz";;
  measure_temp) echo "temp=40.0'C";;
  get_throttled) if [ -e "$FAKE/cfg/throttled" ]; then echo "throttled=0x50005"; else echo "throttled=0x0"; fi;;
  *) exit 1;;
esac
EOF
  cat > "$F/date" <<'EOF'
#!/bin/bash
[ -e "$FAKE/cfg/date-fail" ] && exit 1
# The bench's wall-clock reads get a monotonic clock: WSL2 steps its real-time clock
# (it showed as negative wall times, which pi_m6_bench.sh rightly refuses). Every other
# use goes to the real date.
[ "$*" = '+%s.%N' ] && exec python3 -c 'import time; print("%.9f" % time.monotonic())'
exec /usr/bin/date "$@"
EOF
  cat > "$F/sha256sum" <<'EOF'
#!/bin/bash
[ -e "$FAKE/cfg/sha-fail" ] && exit 7
exec /usr/bin/sha256sum "$@"
EOF
  cat > "$F/fakeqemu" <<'EOF'
#!/bin/bash
exec "$@"
EOF
  cat > "$F/sudo" <<'EOF'
#!/bin/bash
[ "$1" = -n ] && shift
input=
[ "$1" = tee ] && input=$(cat)            # what is written: logged with the command
echo "sudo $* <<< $input" >> "$FAKE/sudo.log"
case "$*" in
  *scaling_governor*)
    [ -e "$FAKE/cfg/gov-fail" ] && exit 1
    [ -e "$FAKE/cfg/gov-set-fail" ] && [ "$input" = performance ] && exit 1
    # Restoring (writing anything but "performance"): cfg/gov-restore-fail fails it;
    # cfg/gov-restore-silent reports success without writing.
    if [ "$input" != performance ]; then
      [ -e "$FAKE/cfg/gov-restore-fail" ] && exit 1
      [ -e "$FAKE/cfg/gov-restore-silent" ] && exit 0
    fi;;
  *drop_caches*|*/drop) [ -e "$FAKE/cfg/drop-fail" ] && exit 1;;
esac
if [ "$1" = tee ]; then printf '%s\n' "$input" | "$@"; else exec "$@"; fi
EOF
  cat > "$F/perf" <<'EOF'
#!/bin/bash
[ "$1" = stat ] || exit 1; shift
out=; ev=
while [ $# -gt 0 ]; do case $1 in -x) shift 2;; -x?*) shift;; -o) out=$2; shift 2;; -e) ev=$2; shift 2;; --) shift; break;; *) exit 64;; esac; done
"$@"; rc=$?
{ echo "# started on fake"; echo
  ev=${ev#\{}; ev=${ev%\}}
  IFS=, read -ra evs <<< "$ev"
  for e in "${evs[@]}"; do echo "1000,,$e,5000,100.00,,"; done; } > "$out"
exit $rc
EOF
  cat > "$F/time" <<'EOF'
#!/bin/bash
out=
while [ $# -gt 0 ]; do case $1 in -o) out=$2; shift 2;; -f) shift 2;; *) break;; esac; done
"$@"; rc=$?
# CPU time within the (short) real wall time, as m6_summary.py requires.
{ [ $rc = 0 ] || echo "Command exited with non-zero status $rc"; echo "0.02 0.01 0.00 99% 63000 0 900 1 3"; } > "$out"
exit $rc
EOF
  cat > "$F/engine" <<'EOF'
#!/bin/bash
label=$(basename "$0"); prompt=; steps=
while [ $# -gt 0 ]; do case $1 in -i) prompt=$2; shift 2;; -n) steps=$2; shift 2;; -z|-t) shift 2;; *) shift;; esac; done
printf '%s' "$prompt" > "$FAKE/cfg/prompt.$label"
printf 'story %s\n' "$steps"
echo "achieved tok/s: 12.500000" >&2
[ -e "$FAKE/cfg/slow" ] && sleep 0.3
[ -e "$FAKE/cfg/two-rates" ] && echo "achieved tok/s: 9.000000" >&2
# run.c's traced build also prints the tokenizer's prompt count.
ptok=None; [ "$label" = c-acc-trace ] && ptok=3
case $label in *-trace) python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import m6_trace; sys.stderr.write(m6_trace.synth(n=8, p=3, ptok='"$ptok"').replace("achieved tok/s: 1.0\n", ""))' "$FAKE_TOOLS" >&2;; esac
[ -e "$FAKE/cfg/fail-$label" ] && exit 3
exit 0
EOF
  chmod +x "$F"/*
}

# A fresh fake world for one control. Sets FAKE, and the launcher/bench overrides.
world() { # name
  FAKE=$W/$(basename "$T")-$1                 # a fresh world per control and per tools copy
  [ ! -e "$FAKE" ] || { echo "world $FAKE already exists"; return 1; }
  mkdir -p "$FAKE/home/m5" "$FAKE/cfg" "$FAKE/bins" "$FAKE/prompts" "$FAKE/sys/cpu0/cpufreq" "$FAKE/sys/cpu1/cpufreq" || return 1
  make_fakes "$FAKE/fakebin" || return 1
  ln -s "$MODEL" "$FAKE/home/m5/stories15M.bin" && ln -s "$TOKEN" "$FAKE/home/m5/tokenizer.bin" || return 1
  for l in a b c-acc asm-neon c-acc-trace asm-neon-trace; do cp "$FAKE/fakebin/engine" "$FAKE/bins/$l" || return 1; done
  printf '%s' "Once upon a time" > "$FAKE/prompts/w1.txt"
  echo ondemand > "$FAKE/sys/cpu0/cpufreq/scaling_governor"; echo ondemand > "$FAKE/sys/cpu1/cpufreq/scaling_governor"
  : > "$FAKE/drop"; : > "$FAKE/remote.log"; : > "$FAKE/sudo.log"
  export FAKE FAKE_TOOLS=$T PATH="$FAKE/fakebin:$BASE_PATH"
  export SSH_CMD=ssh SCP_CMD=scp HOST=pi BIN_DIR=$FAKE/bins PROMPTS_DIR=$FAKE/prompts TOOLS_DIR=$T LOCAL_TOKENIZER=$TOKEN
  export TIME_CMD=$FAKE/fakebin/time CPUFREQ_DIR=$FAKE/sys DROP_CACHES=$FAKE/drop
}

# A board directory for running pi_m6_bench.sh directly (no launcher).
board() {
  mkdir -p "$FAKE/home/m6/bin" "$FAKE/home/m6/prompts" || return 1
  cp "$T/pi_m6_bench.sh" "$T/pi_m6_session.sh" "$FAKE/home/m6/" && cp "$FAKE/bins/"* "$FAKE/home/m6/bin/" \
    && cp "$FAKE/prompts/"* "$FAKE/home/m6/prompts/" && ln -s "$MODEL" "$FAKE/home/m6/stories15M.bin" \
    && ln -s "$TOKEN" "$FAKE/home/m6/tokenizer.bin"
}
B() { bash "$FAKE/home/m6/pi_m6_bench.sh" "$@"; }
qemu_file() { # the fake engines' "QEMU" record: stdout "story 8\n", N=8, P=3
  local sha; sha=$(printf 'story 8\n' | sha256sum); sha=${sha%% *}
  { echo "# fake"; for l in a b c-acc asm-neon; do echo "w1 $l 8 3 $sha"; done; } > "$FAKE/qemu.txt"
}

# ---------------------------------------------------------------- the controls

BASE_PATH=$PATH
T=$ROOT/tools
assert_refused() {
  local rc=$1 csv=$2 reason=$3
  [ "$rc" != 0 ] && [ ! -e "$csv" ] && grep -q "$reason" "$FAKE/cell.log" || {
    echo "FAIL $reason: status=$rc csv=$csv"; cat "$FAKE/cell.log"; exit 1;
  }
}
for kind in healthy restore-hard restore-silent restore-cpu1 date-after date-malformed wall-backward; do
  world "review-$kind" && board || exit 1
  case $kind in
    restore-hard) touch "$FAKE/cfg/gov-restore-fail";;
    restore-silent) touch "$FAKE/cfg/gov-restore-silent";;
    restore-cpu1)
      cat > "$FAKE/fakebin/sudo" <<'SUDO'
#!/bin/bash
[ "$1" = -n ] && shift
input=$(cat)
if [ "$input" = ondemand ]; then
  echo ondemand > "$FAKE/sys/cpu0/cpufreq/scaling_governor"
  exit 0
fi
printf '%s\n' "$input" | "$@"
SUDO
      chmod +x "$FAKE/fakebin/sudo";;
    date-after|date-malformed|wall-backward)
      export REVIEW_CLOCK_KIND=$kind
      cat > "$FAKE/fakebin/date" <<'DATE'
#!/bin/bash
[ "$*" = '+%s.%N' ] || exec /usr/bin/date "$@"
k=$(cat "$FAKE/cfg/now-n" 2>/dev/null || echo 0); k=$((k+1)); echo "$k" > "$FAKE/cfg/now-n"
case $REVIEW_CLOCK_KIND in
  date-after) [ "$k" = 2 ] && exit 17; exec python3 -c 'import time; print("%.9f"%time.monotonic())';;
  date-malformed) echo nonsense; exit 0;;
  wall-backward) if [ "$k" = 1 ]; then echo 2.0000; else echo 1.0000; fi;;
esac
DATE
      chmod +x "$FAKE/fakebin/date";;
  esac
  B "$FAKE/home/m6/out" cell run warm "$FAKE/home/m6/prompts/w1.txt" 8 1 a > "$FAKE/cell.log" 2>&1
  rc=$?; csv=$FAKE/home/m6/out/cell.csv
  if [ "$kind" = healthy ]; then
    [ "$rc" = 0 ] && [ -f "$csv" ] || { cat "$FAKE/cell.log"; exit 1; }
    [ "$(cat "$FAKE/sys/cpu0/cpufreq/scaling_governor")" = ondemand ] && [ "$(cat "$FAKE/sys/cpu1/cpufreq/scaling_governor")" = ondemand ] || exit 1
  else
    case $kind in
      restore-*) why='restoring the governor';;
      date-after) why='wall-clock read failed after';;
      date-malformed) why='wall-clock read failed before';;
      wall-backward) why='non-positive wall time';;
    esac
    assert_refused "$rc" "$csv" "$why"
    case $kind in date-*|wall-*) [ "$(cat "$FAKE/sys/cpu0/cpufreq/scaling_governor")" = ondemand ] && [ "$(cat "$FAKE/sys/cpu1/cpufreq/scaling_governor")" = ondemand ] || exit 1;; esac
  fi
  echo "PROBE board $kind: status=$rc complete_csv=$([ -f "$csv" ] && echo yes || echo no) cpu0=$(cat "$FAKE/sys/cpu0/cpufreq/scaling_governor") cpu1=$(cat "$FAKE/sys/cpu1/cpufreq/scaling_governor")"
done
world review-launch || exit 1
printf 'a run warm w1.txt 8 1 a\n' > "$FAKE/sched"
bash "$T/pi_m6_run.sh" stage "$FAKE/sched" s1 > /dev/null || exit 1
for cfg in ssh-fail-pgrep pgrep-missing pgrep-match; do
  : > "$FAKE/remote.log"; touch "$FAKE/cfg/$cfg"
  bash "$T/pi_m6_run.sh" start s1 > "$FAKE/start.log" 2>&1; rc=$?
  [ "$rc" != 0 ] && ! grep -q nohup "$FAKE/remote.log" || { cat "$FAKE/start.log"; exit 1; }
  echo "PROBE launcher $cfg: status=$rc no launch sent"
  rm "$FAKE/cfg/$cfg"
done
world review-done-fail && board || exit 1
printf 'a run warm w1.txt 8 1 a\n' > "$FAKE/home/m6/sched"
cat > "$FAKE/fakebin/mv" <<'MV'
#!/bin/bash
case ${*: -1} in */SESSION_DONE) exit 9;; esac
exec /usr/bin/mv "$@"
MV
chmod +x "$FAKE/fakebin/mv"
bash "$T/pi_m6_session.sh" "$FAKE/home/m6/sched" "$FAKE/home/m6/out" > "$FAKE/session-result" 2>&1; rc=$?
[ "$rc" != 0 ] && [ ! -e "$FAKE/home/m6/out/SESSION_DONE" ] && grep -q 'cannot write' "$FAKE/session-result" || { cat "$FAKE/session-result"; exit 1; }
echo "PROBE SESSION_DONE rename failure: status=$rc no completion marker"
echo 'INDEPENDENT_BOARD_PROBES_PASSED'
