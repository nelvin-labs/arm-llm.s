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
c_end_to_end() {
  world e2e || return 1
  cat > "$FAKE/sched" <<'EOF'
# fake session
a run warm w1.txt 8 3 c-acc asm-neon
c run cold w1.txt 8 2 c-acc asm-neon
t run warm w1.txt 8 2 c-acc-trace asm-neon-trace
p perf:G1 warm w1.txt 8 2 c-acc asm-neon
EOF
  bash "$T/pi_m6_run.sh" stage "$FAKE/sched" s1 > /dev/null || { echo "stage failed"; return 1; }
  touch "$FAKE/cfg/slow"                         # each fake run takes 0.3 s: about 8 s in all
  bash "$T/pi_m6_run.sh" start s1 > /dev/null || { echo "start failed"; return 1; }
  # start must detach: it returns while the session is still running.
  [ ! -e "$FAKE/home/m6/s1/SESSION_DONE" ] || { echo "start waited for the whole session"; return 1; }
  local i=0
  while [ ! -e "$FAKE/home/m6/s1/SESSION_DONE" ] && [ $i -lt 120 ]; do sleep 1; i=$((i + 1)); done
  [ "$(cat "$FAKE/home/m6/s1/SESSION_DONE" 2>/dev/null)" = ok ] \
    || { echo "session did not complete ok ($(cat "$FAKE/home/m6/s1/SESSION_DONE" 2>/dev/null || echo 'no SESSION_DONE' )):" \
              "$(tail -n 4 "$FAKE/home/m6/s1/session.log" "$FAKE/home/m6/s1.out" 2>/dev/null | tr '\n' ' ')"; return 1; }
  bash "$T/pi_m6_run.sh" fetch s1 "$FAKE/out" > /dev/null || { echo "fetch failed"; return 1; }
  qemu_file
  python3 "$T/m6_summary.py" "$FAKE/out/s1" "$FAKE/qemu.txt" > "$FAKE/summary.txt" || { echo "summary refused the session"; return 1; }
  grep -q 'asm-neon/c-acc 1.000x' "$FAKE/summary.txt" || { echo "summary lacks the ratio"; return 1; }
  [ "$(cat "$FAKE/sys/cpu0/cpufreq/scaling_governor")" = ondemand ] || { echo "governor not restored"; return 1; }
  local drops; drops=$(grep -cxF "sudo tee $FAKE/drop <<< 3" "$FAKE/sudo.log")
  [ "$drops" = 4 ] || { echo "cold cell dropped the cache $drops times, expected 4"; return 1; }
  grep -q 'performance' "$FAKE/sudo.log" || { echo "performance governor never set"; return 1; }
}

c_prompts() {
  world prompts && board || return 1
  local M=$FAKE/marks; mkdir -p "$M"
  local -a P=(
    "Once upon a time"
    "Lily's little dog"
    "two  spaces	and a tab"
    $'two lines\nending in a newline\n'
    "\$(touch $M/dollar)"
    "\`touch $M/backtick\`"
    "'; touch $M/single; '"
    "\"; touch $M/double; \""
    "a ; b | c & d > $M/redir < e \\"
  )
  local i=0 p
  for p in "${P[@]}"; do
    i=$((i + 1))
    printf '%s' "$p" > "$FAKE/home/m6/prompts/h$i.txt"
    B "$FAKE/home/m6/out" "h$i" run warm "$FAKE/home/m6/prompts/h$i.txt" 8 1 a > /dev/null 2> "$FAKE/h$i.err" \
      || { echo "prompt $i: cell failed: $(tail -n 2 "$FAKE/h$i.err")"; return 1; }
    cmp -s "$FAKE/cfg/prompt.a" "$FAKE/home/m6/prompts/h$i.txt" || { echo "prompt $i did not arrive byte for byte"; return 1; }
  done
  [ -z "$(ls -A "$M")" ] || { echo "a prompt executed: $(ls "$M")"; return 1; }
}

expect_refused() { # what, then the bench arguments; must fail and leave no CSV
  local what=$1; shift
  if B "$@" > /dev/null 2>&1; then echo "$what: accepted"; return 1; fi
  [ ! -e "$1/$2.csv" ] || { echo "$what: left a CSV"; return 1; }
}

c_bench_failures() {
  world bfail && board || return 1
  local O=$FAKE/home/m6/out PF=$FAKE/home/m6/prompts/w1.txt
  touch "$FAKE/cfg/gov-fail"
  expect_refused "governor failure" "$O" g run warm "$PF" 8 1 a || return 1
  # Only the switch to "performance" fails; restoring would work. The cell must still stop.
  rm "$FAKE/cfg/gov-fail"; touch "$FAKE/cfg/gov-set-fail"
  expect_refused "performance governor not set" "$O" g2 run warm "$PF" 8 1 a || return 1
  rm "$FAKE/cfg/gov-set-fail"; touch "$FAKE/cfg/drop-fail"
  expect_refused "cache-drop failure" "$O" d run cold "$PF" 8 1 a || return 1
  rm "$FAKE/cfg/drop-fail"; touch "$FAKE/cfg/vcgencmd-fail"
  expect_refused "board probe failure" "$O" v run warm "$PF" 8 1 a || return 1
  rm "$FAKE/cfg/vcgencmd-fail"; touch "$FAKE/cfg/date-fail"           # review M06-02
  expect_refused "wall-clock read failure" "$O" t run warm "$PF" 8 1 a || return 1
  rm "$FAKE/cfg/date-fail"
  ondemand() { echo ondemand > "$FAKE/sys/cpu0/cpufreq/scaling_governor" && echo ondemand > "$FAKE/sys/cpu1/cpufreq/scaling_governor"; }
  ondemand && touch "$FAKE/cfg/gov-restore-fail" || return 1
  expect_refused "governor restore failure" "$O" r1 run warm "$PF" 8 1 a || return 1
  rm "$FAKE/cfg/gov-restore-fail"; ondemand && touch "$FAKE/cfg/gov-restore-silent" || return 1
  expect_refused "governor restore not taking effect" "$O" r2 run warm "$PF" 8 1 a || return 1
  rm "$FAKE/cfg/gov-restore-silent"; ondemand || return 1
  : > "$FAKE/sudo.log"
  expect_refused "label with a path" "$O" l1 run warm "$PF" 8 1 ../bin/a || return 1
  expect_refused "label with a quote" "$O" l2 run warm "$PF" 8 1 "a'b" || return 1
  expect_refused "bad cell name" "$O" 'x;y' run warm "$PF" 8 1 a || return 1
  expect_refused "bad mode" "$O" m perf:G3 warm "$PF" 8 1 a || return 1
  expect_refused "bad cache state" "$O" k run tepid "$PF" 8 1 a || return 1
  expect_refused "bad steps" "$O" n run warm "$PF" 8x 1 a || return 1
  expect_refused "missing executable" "$O" x run warm "$PF" 8 1 zz || return 1
  [ ! -s "$FAKE/sudo.log" ] || { echo "a refused cell touched the system: $(cat "$FAKE/sudo.log")"; return 1; }
  # An engine that fails is recorded and the summary refuses the cell.
  touch "$FAKE/cfg/fail-b"
  B "$O" ef run warm "$PF" 8 2 a b > /dev/null 2>&1 || { echo "engine failure aborted the cell"; return 1; }
  grep -q ',b,.*,3,.*exit=3$' "$O/ef.csv" || { echo "engine failure not recorded"; return 1; }
  mkdir -p "$FAKE/s"; cp "$O/ef.csv" "$FAKE/s/"; echo "ef run warm w1.txt 8 2 a b" > "$FAKE/s/schedule.txt"
  qemu_file
  if python3 "$T/m6_summary.py" "$FAKE/s" "$FAKE/qemu.txt" > /dev/null 2> "$FAKE/s.err"; then
    echo "summary accepted a failed engine run"; return 1
  fi
  grep -q 'exited 3' "$FAKE/s.err" || { echo "summary refused for another reason: $(cat "$FAKE/s.err")"; return 1; }
  # Two rate lines are ambiguous: recorded as NA, and the summary refuses the run.
  rm "$FAKE/cfg/fail-b"; touch "$FAKE/cfg/two-rates"
  B "$O" tr run warm "$PF" 8 2 a b > /dev/null 2>&1 || { echo "two-rate cell aborted"; return 1; }
  [ "$(cut -d, -f13 "$O/tr.csv" | sort -u | tr '\n' ' ')" = "NA tok_s " ] || { echo "an ambiguous rate was recorded"; return 1; }
  mkdir -p "$FAKE/s2"; cp "$O/tr.csv" "$FAKE/s2/"; echo "tr run warm w1.txt 8 2 a b" > "$FAKE/s2/schedule.txt"
  if python3 "$T/m6_summary.py" "$FAKE/s2" "$FAKE/qemu.txt" > /dev/null 2> "$FAKE/s2.err"; then
    echo "summary accepted runs without a rate"; return 1
  fi
  grep -q 'no valid rate' "$FAKE/s2.err" || { echo "summary refused for another reason: $(cat "$FAKE/s2.err")"; return 1; }
}

# Review M06-05: throttled and down-clocked runs are flagged by the board script exactly as
# their probes imply, and the summary excludes them (refusing the cell for too few
# unflagged runs) without finding any flag inconsistent with its probes.
c_flags() {
  world flags && board || return 1
  local O=$FAKE/home/m6/out PF=$FAKE/home/m6/prompts/w1.txt
  qemu_file
  touch "$FAKE/cfg/throttled"
  B "$O" th run warm "$PF" 8 2 a b > /dev/null 2>&1 || { echo "throttled cell aborted"; return 1; }
  rm "$FAKE/cfg/throttled"; touch "$FAKE/cfg/clock-drop"
  B "$O" ck run warm "$PF" 8 2 a b > /dev/null 2>&1 || { echo "down-clocked cell aborted"; return 1; }
  rm "$FAKE/cfg/clock-drop"
  local cell want
  for cell in th:'throttled=0x50005/0x50005' ck:'clock-changed;clock-not-nominal'; do
    want=${cell#*:}; cell=${cell%%:*}
    mkdir -p "$FAKE/s-$cell"; cp "$O/$cell.csv" "$FAKE/s-$cell/"
    echo "$cell run warm w1.txt 8 2 a b" > "$FAKE/s-$cell/schedule.txt"
    if python3 "$T/m6_summary.py" "$FAKE/s-$cell" "$FAKE/qemu.txt" > /dev/null 2> "$FAKE/s-$cell.err"; then
      echo "$cell: summary accepted flagged runs as results"; return 1
    fi
    if grep -q 'does not match its probes' "$FAKE/s-$cell.err"; then
      echo "$cell: the board script's flags disagree with its probes: $(head -c 300 "$FAKE/s-$cell.err")"; return 1
    fi
    grep -q 'unflagged runs, needs 2' "$FAKE/s-$cell.err" || { echo "$cell: refused for another reason: $(cat "$FAKE/s-$cell.err")"; return 1; }
    [ "$(cut -d, -f24 "$O/$cell.csv" | sed 1d | sort -u)" = "$want" ] || { echo "$cell: flags are not '$want'"; return 1; }
  done
}

c_session() {
  world sess && board || return 1
  printf 'good run warm w1.txt 8 1 a\nbad perf:G9 warm w1.txt 8 1 a\n' > "$FAKE/home/m6/x.sched"
  if (cd "$FAKE/home/m6" && bash pi_m6_session.sh x.sched sx > /dev/null 2>&1); then echo "session hid a failed cell"; return 1; fi
  grep -q '^failed: bad$' "$FAKE/home/m6/sx/SESSION_DONE" || { echo "SESSION_DONE does not name the failed cell"; return 1; }
  [ -e "$FAKE/home/m6/sx/good.csv" ] || { echo "the good cell is missing"; return 1; }
  printf 'good run warm w1.txt 8 1 a\nbad run warm w1.txt 8 1 a\n' > "$FAKE/home/m6/x.sched"
  (cd "$FAKE/home/m6" && bash pi_m6_session.sh x.sched sx > /dev/null 2>&1) || { echo "resumed session failed"; return 1; }
  grep -q 'skip good (complete)' "$FAKE/home/m6/sx/session.log" || { echo "a complete cell was rerun"; return 1; }
}

c_launcher() {
  world launch || return 1
  echo "a run warm w1.txt 8 1 a" > "$FAKE/sched"
  if bash "$T/pi_m6_run.sh" stage "$FAKE/sched" 'x;touch' > /dev/null 2>&1; then echo "bad session name accepted"; return 1; fi
  echo "a run warm w1.txt 8 1 a;b" > "$FAKE/bad.sched"
  if bash "$T/pi_m6_run.sh" stage "$FAKE/bad.sched" s2 > /dev/null 2>&1; then echo "bad schedule label accepted"; return 1; fi
  [ ! -s "$FAKE/remote.log" ] || { echo "a refused request reached the board: $(cat "$FAKE/remote.log")"; return 1; }
  touch "$FAKE/cfg/corrupt"
  if bash "$T/pi_m6_run.sh" stage "$FAKE/sched" s3 > /dev/null 2>&1; then echo "a corrupted copy was accepted"; return 1; fi
  rm "$FAKE/cfg/corrupt"
  bash "$T/pi_m6_run.sh" stage "$FAKE/sched" s3 > /dev/null || { echo "a clean stage failed"; return 1; }
  # Review M06-03: start launches only when pgrep says "no match" (status 1).
  local cfg
  for cfg in ssh-fail-pgrep pgrep-missing pgrep-match; do
    touch "$FAKE/cfg/$cfg"
    if bash "$T/pi_m6_run.sh" start s3 > /dev/null 2>&1; then echo "start launched with $cfg"; return 1; fi
    rm "$FAKE/cfg/$cfg"
    ! grep -q nohup "$FAKE/remote.log" || { echo "start sent the launch command with $cfg"; return 1; }
  done
  mkdir -p "$FAKE/home/m6/s3"; echo "x" > "$FAKE/home/m6/s3/session.log"
  bash "$T/pi_m6_run.sh" fetch s3 "$FAKE/f" > /dev/null 2>&1
  [ $? = 3 ] || { echo "fetch of an incomplete session did not exit 3"; return 1; }
}

# Review M06-08: tools/m6_qemu_check.sh with a fake QEMU (it runs the fake engines
# directly). Healthy: 12 well-formed rows; a failing hash command must fail the check.
c_qemu_check() {
  world qemu || return 1
  local Q=$FAKE/q b w
  mkdir -p "$Q" || return 1
  for b in c-acc c-fast asm-scalar asm-neon; do
    cp "$FAKE/fakebin/engine" "$Q/$b" && cp "$FAKE/fakebin/engine" "$Q/$b-trace" || return 1
  done
  for w in w1 w2 w3; do printf 'prompt %s' "$w" > "$FAKE/prompts/$w.txt"; done
  printf 'story 64\n' > "$FAKE/fixture"
  QEMU=$FAKE/fakebin/fakeqemu bash "$T/m6_qemu_check.sh" "$Q" "$MODEL" "$TOKEN" "$FAKE/prompts" "$FAKE/fixture" \
    > "$FAKE/qc.out" 2>&1 || { echo "healthy QEMU check failed: $(tail -n 3 "$FAKE/qc.out")"; return 1; }
  [ "$(grep -cE '^w[123] [a-z-]+ 8 3 [0-9a-f]{64}$' "$Q/qemu-outputs.txt")" = 12 ] || { echo "healthy QEMU record malformed"; return 1; }
  touch "$FAKE/cfg/sha-fail"
  if QEMU=$FAKE/fakebin/fakeqemu bash "$T/m6_qemu_check.sh" "$Q" "$MODEL" "$TOKEN" "$FAKE/prompts" "$FAKE/fixture" \
       > "$FAKE/qc2.out" 2>&1; then
    echo "a failed hash command passed the QEMU check"; return 1
  fi
  grep -q 'hashing the c-acc stdout failed' "$FAKE/qc2.out" || { echo "refused for another reason: $(tail -n 3 "$FAKE/qc2.out")"; return 1; }
}

run_all() { # prints failures; returns the number of failed controls
  local n=0 c msg
  for c in c_end_to_end c_prompts c_bench_failures c_flags c_session c_launcher c_qemu_check; do
    if msg=$( $c 2>&1 ); then
      [ -n "${QUIET:-}" ] || echo "  pass: ${c#c_}"
    else
      [ -n "${QUIET:-}" ] || echo "  FAIL: ${c#c_}: $msg"
      n=$((n + 1))
    fi
  done
  return $n
}

BASE_PATH=$PATH
if [ "${1:-}" != --mutants ]; then
  T=$ROOT/tools
  if run_all; then echo "pi_m6 controls passed: end to end, 9 prompts, 10 refusals before action, clock-read and governor-restore failures refused, engine failure refused, throttle and clock flags, session resume, launcher checks (incl. 3 unsafe start states), QEMU checker hash failure"; exit 0; fi
  echo "pi_m6 controls FAILED" >&2; exit 1
fi

# --mutants: each planted defect must make at least one control fail.
mutant() { # name, file, sed expression
  local name=$1 file=$2 expr=$3
  T=$W/mut-$name; mkdir -p "$T" && cp "$ROOT"/tools/*.sh "$ROOT"/tools/*.py "$T/" || return 1
  sed -i "$expr" "$T/$file" || return 1
  if cmp -s "$T/$file" "$ROOT/tools/$file"; then echo "  ERROR: mutant '$name' changed nothing"; return 1; fi
  local out
  if out=$(run_all); then echo "  SURVIVED: $name"; return 1; fi
  echo "  killed: $name, by: $(sed -n 's/^  FAIL: //p' <<< "$out" | tr '\n' ';')"
}
bad=0
mutant governor-unchecked pi_m6_bench.sh 's/^  || die "cannot set the performance governor"$/  || true/' || bad=1
mutant prompt-unquoted    pi_m6_bench.sh 's/-i "\$PROMPT" \\$/-i $PROMPT \\/' || bad=1
mutant label-unchecked    pi_m6_bench.sh 's/^  \[\[ \$l =~ \$NAME \]\] || die "bad label/  true || die "bad label/' || bad=1
mutant no-cache-drop      pi_m6_bench.sh '/drop_caches\|DROP_CACHES" >/s/echo 3 | sudo -n tee "\$DROP_CACHES"/true/' || bad=1
mutant no-latin-square    pi_m6_bench.sh 's/l=\${LABELS\[\$(( (i + r - 1) % K ))\]}/l=${LABELS[$i]}/' || bad=1
mutant session-hides-fail pi_m6_session.sh 's/failed="\$failed \$cell"/:/' || bad=1
mutant no-hash-check      pi_m6_run.sh 's/if ! cmp -s "\$want.s" "\$got.s"; then/if false; then/' || bad=1
mutant session-unchecked  pi_m6_run.sh '0,/\[\[ \$SESSION =~ \$NAME \]\] || die/s//true || die/' || bad=1
mutant start-holds-ssh    pi_m6_run.sh 's/cd m6 \&\& { nohup \(.*\) \& }"/cd m6 \&\& nohup \1 \&"/' || bad=1
# Round 1 review (M06-02, M06-03, M06-05, M06-08): each original defect planted back.
mutant clock-unchecked    pi_m6_bench.sh 's/^now() {.*$/now() { date +%s.%N; true; }/; /non-positive wall time/d' || bad=1
mutant restore-unchecked  pi_m6_bench.sh 's/^set_gov "\$ORIG_GOV" || die "restoring/true || die "restoring/' || bad=1
mutant pgrep-status-ignored pi_m6_run.sh 's/^    \*) die "cannot tell whether/    *) true "cannot tell whether/' || bad=1
mutant no-throttle-flag   pi_m6_bench.sh '/flag="\$flag;throttled=/d' || bad=1
mutant no-clock-flag      pi_m6_bench.sh '/flag="\$flag;clock-changed"/d' || bad=1
mutant no-nominal-flag    pi_m6_bench.sh '/flag="\$flag;clock-not-nominal"/d' || bad=1
mutant qemu-hash-unchecked m6_qemu_check.sh 's/"\$W\/\$name.\$b.out"); then bad "\$name: hashing/"$W\/$name.$b.out" | cat); then bad "$name: hashing/; /is malformed/d' || bad=1
[ $bad = 0 ] && { echo "pi_m6 mutants: all 16 planted defects are caught"; exit 0; }
echo "pi_m6 mutants: a planted defect survived" >&2; exit 1
