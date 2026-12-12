#!/bin/bash
# Host side (WSL) of the Milestone 6 board session (PLAN.md, Milestone 6).
#
#   pi_m6_run.sh stage  <schedule-file> <session>   copy executables, prompts, scripts and
#                                                    the schedule to ~/m6; verify hashes
#   pi_m6_run.sh start  <session>                    start the session detached (nohup)
#   pi_m6_run.sh status <session>                    show progress
#   pi_m6_run.sh fetch  <session> <dest-dir>         copy the session's records back
#
# Overridable for the fake-board checks (tools/check_pi_m6.sh): SSH_CMD, SCP_CMD, HOST,
# BIN_DIR (build/bench/m6), PROMPTS_DIR (bench/m6/prompts), TOOLS_DIR (tools),
# LOCAL_TOKENIZER (reference/llama2.c/tokenizer.bin).
#
# Every step's status is checked, with no status-hiding pipelines (review M05-09). Every
# value placed in a remote command is validated first; prompts travel as files and are
# never shell text (review M05-11).
set -u
die() { echo "pi_m6_run.sh: $*" >&2; exit 1; }
SSH_CMD=${SSH_CMD:-ssh}; SCP_CMD=${SCP_CMD:-scp}; HOST=${HOST:-pi}
BIN_DIR=${BIN_DIR:-build/bench/m6}; PROMPTS_DIR=${PROMPTS_DIR:-bench/m6/prompts}; TOOLS_DIR=${TOOLS_DIR:-tools}
LOCAL_TOKENIZER=${LOCAL_TOKENIZER:-reference/llama2.c/tokenizer.bin}
MODEL_SHA=cd590644d963867a2b6e5a1107f51fad663c41d79c149fbecbbb1f95fa81f49a   # CLAUDE.md, tools/fetch_stories15m.sh
NAME='^[A-Za-z0-9._-]+$'
[[ $HOST =~ ^[A-Za-z0-9._@-]+$ ]] || die "bad host '$HOST'"
remote() { $SSH_CMD "$HOST" "$1"; }

# Prints the labels and prompt files a schedule uses; exits 1 on any invalid line.
check_schedule() {
  local f=$1 n=0 cell mode cache pfile steps rounds labels l
  while read -r cell mode cache pfile steps rounds labels; do
    case $cell in ''|'#'*) continue;; esac
    n=$((n + 1))
    [[ $cell =~ $NAME ]] || die "schedule: bad cell '$cell'"
    case $mode in run|perf:G1|perf:G2) ;; *) die "schedule: bad mode '$mode' in $cell";; esac
    case $cache in warm|cold) ;; *) die "schedule: bad cache '$cache' in $cell";; esac
    [[ $pfile =~ $NAME ]] || die "schedule: bad prompt file '$pfile' in $cell"
    [[ $steps =~ ^[0-9]+$ ]] && [[ $rounds =~ ^[0-9]+$ ]] || die "schedule: bad steps/rounds in $cell"
    [ -n "$labels" ] || die "schedule: no labels in $cell"
    for l in $labels; do [[ $l =~ $NAME ]] || die "schedule: bad label '$l' in $cell"; echo "label $l"; done
    echo "prompt $pfile"
  done < "$f"
  [ "$n" -gt 0 ] || die "schedule: no cells"
}

cmd=${1:-}
case $cmd in
stage)
  [ $# = 3 ] || die "usage: stage <schedule-file> <session>"
  SCHED=$2; SESSION=$3
  [[ $SESSION =~ $NAME ]] || die "bad session name '$SESSION'"
  [ -f "$SCHED" ] || die "schedule $SCHED not found"
  uses=$(check_schedule "$SCHED") || exit 1
  labels=$(sed -n 's/^label //p' <<< "$uses" | sort -u)
  prompts=$(sed -n 's/^prompt //p' <<< "$uses" | sort -u)
  files=()
  for l in $labels; do [ -x "$BIN_DIR/$l" ] || die "no executable $BIN_DIR/$l (make bench-bins)"; files+=("$BIN_DIR/$l"); done
  pfiles=()
  for p in $prompts; do [ -s "$PROMPTS_DIR/$p" ] || die "no prompt file $PROMPTS_DIR/$p"; pfiles+=("$PROMPTS_DIR/$p"); done
  tok_sha=$(sha256sum < "$LOCAL_TOKENIZER") || die "cannot hash $LOCAL_TOKENIZER"
  tok_sha=${tok_sha%% *}
  remote "mkdir -p m6/bin m6/prompts" || die "remote mkdir failed"
  $SCP_CMD -q "${files[@]}" "$HOST:m6/bin/" || die "copying executables failed"
  $SCP_CMD -q "${pfiles[@]}" "$HOST:m6/prompts/" || die "copying prompts failed"
  $SCP_CMD -q "$TOOLS_DIR/pi_m6_bench.sh" "$TOOLS_DIR/pi_m6_session.sh" "$TOOLS_DIR/pi_m6_env.sh" "$HOST:m6/" \
    || die "copying board scripts failed"
  $SCP_CMD -q "$SCHED" "$HOST:m6/$SESSION.sched" || die "copying the schedule failed"
  remote "cd m6 && { [ -f stories15M.bin ] || cp ../m5/stories15M.bin .; } && { [ -f tokenizer.bin ] || cp ../m5/tokenizer.bin .; }" \
    || die "placing the model and tokenizer on the board failed"
  # Verify every staged file on the board against the host's copy (or the pinned model hash).
  want=$(mktemp) && got=$(mktemp) || die "mktemp failed"
  trap 'rm -f -- "$want" "$got"' EXIT
  {
    echo "$MODEL_SHA  stories15M.bin"
    echo "$tok_sha  tokenizer.bin"
    for f in "${files[@]}"; do s=$(sha256sum < "$f") || exit 1; echo "${s%% *}  bin/$(basename "$f")"; done
    for f in "${pfiles[@]}"; do s=$(sha256sum < "$f") || exit 1; echo "${s%% *}  prompts/$(basename "$f")"; done
  } > "$want" || die "hashing local files failed"
  remote "cd m6 && sha256sum $(awk '{print $2}' "$want" | tr '\n' ' ')" > "$got" || die "hashing on the board failed"
  sort "$want" > "$want.s" && sort "$got" > "$got.s" || die "sort failed"
  if ! cmp -s "$want.s" "$got.s"; then
    diff "$want.s" "$got.s" >&2; rm -f -- "$want.s" "$got.s"; die "board files differ from the host's"
  fi
  rm -f -- "$want.s" "$got.s"
  echo "staged $SESSION: $(wc -w <<< "$labels") executables, $(wc -w <<< "$prompts") prompts, model and tokenizer verified"
  ;;
start)
  [ $# = 2 ] || die "usage: start <session>"
  SESSION=$2; [[ $SESSION =~ $NAME ]] || die "bad session name '$SESSION'"
  remote "cd m6 && [ -f $SESSION.sched ]" || die "session $SESSION is not staged"
  # "[p]i_..." matches a running session but not this remote shell's own command line,
  # which contains the pattern text itself.
  # pgrep exits 0 for a match and 1 for none; anything else (ssh's 255, a missing pgrep,
  # a failed remote shell) means the board's state is unknown, so nothing is launched
  # (review M06-03).
  remote "pgrep -f '[p]i_m6_session.sh' > /dev/null"; st=$?
  case $st in
    0) die "a session is already running on the board";;
    1) ;;
    *) die "cannot tell whether a session is running (status $st); nothing launched";;
  esac
  # Only the nohup command goes to the background, with all three descriptors
  # redirected. Backgrounding the whole "cd && nohup" list would leave a subshell holding
  # the ssh channel open, so ssh would wait for the entire session (pilot1, 2026-12-02).
  remote "cd m6 && { nohup bash pi_m6_session.sh $SESSION.sched $SESSION > $SESSION.out 2>&1 < /dev/null & }" \
    || die "starting the session failed"
  echo "started $SESSION on $HOST; progress: pi_m6_run.sh status $SESSION"
  ;;
status)
  [ $# = 2 ] || die "usage: status <session>"
  SESSION=$2; [[ $SESSION =~ $NAME ]] || die "bad session name '$SESSION'"
  remote "cd m6 && tail -n 4 $SESSION/session.log && { [ ! -f $SESSION/SESSION_DONE ] || echo \"SESSION_DONE: \$(cat $SESSION/SESSION_DONE)\"; }" \
    || die "reading the session status failed"
  ;;
fetch)
  [ $# = 3 ] || die "usage: fetch <session> <dest-dir>"
  SESSION=$2; DEST=$3; [[ $SESSION =~ $NAME ]] || die "bad session name '$SESSION'"
  mkdir -p "$DEST" || die "cannot create $DEST"
  $SCP_CMD -q -r "$HOST:m6/$SESSION" "$DEST/" || die "fetching the records failed"
  $SCP_CMD -q "$HOST:m6/$SESSION.sched" "$DEST/$SESSION/schedule.txt" || die "fetching the schedule failed"
  if [ "$(cat "$DEST/$SESSION/SESSION_DONE" 2>/dev/null)" = ok ]; then
    echo "fetched $SESSION (complete) into $DEST/$SESSION"
  else
    echo "fetched $SESSION into $DEST/$SESSION: NOT complete ($(cat "$DEST/$SESSION/SESSION_DONE" 2>/dev/null || echo running))"
    exit 3
  fi
  ;;
*) die "usage: stage|start|status|fetch ...";;
esac
