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
#   vcgencmd         1.4 GHz, 40.0 C, 0x0 (fails if cfg/vcgencmd-fail exists)
#   sudo -n CMD      runs CMD, logged to sudo.log (fails for the governor or drop_caches
#                    if cfg/gov-fail or cfg/drop-fail exists)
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
# Like real ssh, return only when every process holding the channel's output has closed
# it (the "| cat" waits for EOF), with the remote command's own status.
set -o pipefail
cd "$FAKE/home" && HOME="$FAKE/home" bash -c "$1" | cat
EOF
  cat > "$F/pgrep" <<'EOF'
#!/bin/bash
# pgrep -f PATTERN, limited to this fake board's processes (FAKE=... in their
# environment), so real processes on the host never look like a running session.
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
  measure_clock) echo "frequency(48)=1400000000";;
  measure_temp) echo "temp=40.0'C";;
  get_throttled) echo "throttled=0x0";;
  *) exit 1;;
esac
EOF
  cat > "$F/sudo" <<'EOF'
#!/bin/bash
[ "$1" = -n ] && shift
input=
[ "$1" = tee ] && input=$(cat)            # what is written: logged with the command
echo "sudo $* <<< $input" >> "$FAKE/sudo.log"
case "$*" in
  *scaling_governor*) [ -e "$FAKE/cfg/gov-fail" ] && exit 1;;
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
{ [ $rc = 0 ] || echo "Command exited with non-zero status $rc"; echo "2.50 2.40 0.05 99% 63000 0 900 1 3"; } > "$out"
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
case $label in *-trace) python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import m6_trace; sys.stderr.write(m6_trace.synth(n=8, p=3).replace("achieved tok/s: 1.0\n", ""))' "$FAKE_TOOLS" >&2;; esac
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


BASE_PATH=$PATH
T=$ROOT/tools
world restore-fail && board || exit 1
cat > "$FAKE/fakebin/sudo" <<'SUDO'
#!/bin/bash
[ "$1" = -n ] && shift
if [ "$1" = tee ]; then
  input=$(cat)
  if [ "$input" = ondemand ]; then echo 'simulated restore failure' >&2; exit 1; fi
  printf '%s\n' "$input" | "$@"
else
  exec "$@"
fi
SUDO
chmod +x "$FAKE/fakebin/sudo"
B "$FAKE/home/m6/out" restore run warm "$FAKE/home/m6/prompts/w1.txt" 8 1 a > "$FAKE/cell.log" 2>&1
rc=$?
echo "PROBE restore-failure: exit=$rc governor=$(cat "$FAKE/sys/cpu0/cpufreq/scaling_governor") complete_csv=$(test -f "$FAKE/home/m6/out/restore.csv" && echo yes || echo no)"
tail -n 2 "$FAKE/cell.log"

world date-fail && board || exit 1
cat > "$FAKE/fakebin/date" <<'DATE'
#!/bin/bash
if [ "$1" = +%s.%N ]; then echo 'simulated wall clock failure' >&2; exit 1; fi
exec /usr/bin/date "$@"
DATE
chmod +x "$FAKE/fakebin/date"
B "$FAKE/home/m6/out" datefail run warm "$FAKE/home/m6/prompts/w1.txt" 8 1 a > "$FAKE/cell.log" 2>&1
rc=$?
echo "PROBE date-failure: exit=$rc complete_csv=$(test -f "$FAKE/home/m6/out/datefail.csv" && echo yes || echo no)"
tail -n 1 "$FAKE/home/m6/out/datefail.csv"
echo 'datefail run warm w1.txt 8 1 a' > "$FAKE/home/m6/out/schedule.txt"
qemu_file
python3 "$T/m6_summary.py" "$FAKE/home/m6/out" "$FAKE/qemu.txt" > "$FAKE/summary.txt" 2> "$FAKE/summary.err"
echo "PROBE date-failure-summary: exit=$?"
grep '^a ' "$FAKE/summary.txt"

world ssh-probe-fail || exit 1
echo 'a run warm w1.txt 8 1 a' > "$FAKE/sched"
bash "$T/pi_m6_run.sh" stage "$FAKE/sched" s1 > /dev/null || exit 1
mv "$FAKE/fakebin/ssh" "$FAKE/fakebin/ssh-original"
cat > "$FAKE/fakebin/ssh" <<'SSH'
#!/bin/bash
if [[ $2 == *'pgrep -f'* ]]; then echo 'simulated SSH transport failure (255)' >&2; exit 255; fi
exec "$(dirname "$0")/ssh-original" "$@"
SSH
chmod +x "$FAKE/fakebin/ssh"
bash "$T/pi_m6_run.sh" start s1 > "$FAKE/start.log" 2>&1
rc=$?
echo "PROBE failed-remote-process-check: start_exit=$rc"
cat "$FAKE/start.log"
for i in {1..30}; do [ -f "$FAKE/home/m6/s1/SESSION_DONE" ] && break; sleep 0.1; done
