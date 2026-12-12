#!/bin/bash
# Runs ON the Pi (Milestone 6): every cell of a schedule, in order, with
# pi_m6_bench.sh. Started detached by tools/pi_m6_run.sh, so the host can disconnect and
# the network stays idle while cells run.
#
#   pi_m6_session.sh <schedule-file> <out-dir>
#
# Schedule lines (blank lines and # comments ignored):
#   <cell> <mode> <cache> <prompt-file> <steps> <rounds> <label>...
# prompt files are relative to prompts/ next to this script.
#
# A cell whose <cell>.csv already exists is complete and skipped, so a session that was
# interrupted (a reboot, a lost connection) is resumed by starting it again; a partial
# cell is rerun from its start. Progress goes to <out-dir>/session.log. At the end
# <out-dir>/SESSION_DONE holds "ok" or the cells that failed, and the exit status is 0
# only if every cell completed.
set -u
die() { echo "pi_m6_session.sh: $*" >&2; exit 1; }
[ $# = 2 ] || die "usage: <schedule-file> <out-dir>"
SCHED=$1; OUT=$2
HERE=$(cd "$(dirname "$0")" && pwd) || die "cannot find the script directory"
[ -f "$SCHED" ] || die "schedule $SCHED not found"
mkdir -p "$OUT" || die "cannot create $OUT"
rm -f -- "$OUT/SESSION_DONE"
LOG=$OUT/session.log
log() { echo "$(date -u +%H:%M:%S) $*" >> "$LOG"; }
log "session start: $SCHED"
failed=
while read -r cell mode cache pfile steps rounds labels; do
  case $cell in ''|'#'*) continue;; esac
  if [ -e "$OUT/$cell.csv" ]; then log "skip $cell (complete)"; continue; fi
  log "start $cell"
  # $labels is split into words on purpose: pi_m6_bench.sh validates each one.
  # shellcheck disable=SC2086
  if bash "$HERE/pi_m6_bench.sh" "$OUT" "$cell" "$mode" "$cache" "$HERE/prompts/$pfile" "$steps" "$rounds" $labels \
       < /dev/null >> "$LOG" 2>&1; then
    log "done $cell"
  else
    log "FAILED $cell (status $?)"
    failed="$failed $cell"
  fi
done < "$SCHED"
# SESSION_DONE appears complete or not at all (written, then renamed), so a reader never
# sees it created but still empty.
done_as() { echo "$1" > "$OUT/SESSION_DONE.tmp" && mv -f -- "$OUT/SESSION_DONE.tmp" "$OUT/SESSION_DONE"; }
if [ -z "$failed" ]; then
  done_as ok || die "cannot write $OUT/SESSION_DONE"; log "session complete"; exit 0
fi
done_as "failed:$failed" || die "cannot write $OUT/SESSION_DONE"; log "session finished with failures:$failed"; exit 1
