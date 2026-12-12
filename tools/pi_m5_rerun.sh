#!/bin/bash
# Milestone 5, review M05-04 (WSL, repository root): the long-context A/B runs again on a
# workload that really executes every position 0..254.
#
# "Once upon a time" with -n 255 stops at BOS after 222 forward calls. For "Lily and Tom
# went to the big forest" the engine makes all 255 (counted directly by
# tools/count_engine_calls.sh; the pinned run.c also makes 255, tools/count_positions.sh).
# The launcher records both counts and whether every Pi run printed the same bytes as
# the counted engine run (reviews M05-04, M05-10).
#
# Binaries, all built from git in scratch trees (the repository's build/ is not used):
#   m4scalar : the approved Milestone 4 engine (a7a12af)
#   m5neon   : this milestone's engine (HEAD)
#   m5att    : HEAD with the archived AdvSIMD attention variant (bench/m5/variants/)
# Runs: the attention decision (m5neon vs m5att) and the final comparison (m4scalar vs
# m5neon), 10 interleaved pairs each, up to 255 steps.
set -eu
ST=/tmp/m5rerun
PROMPT="Lily and Tom went to the big forest"
mkdir -p "$ST"
for f in pi_ab_run.sh build_variant.sh count_positions.sh count_engine_calls.sh pi_ab.sh; do
  tr -d '\r' < "tools/$f" > "$ST/$f"
done
build_at() { # commit out
  local t; t=$(mktemp -d /tmp/arm-llm-src.XXXXXX)
  git archive "$1" src Makefile | tar -x -C "$t"
  make -s -C "$t" build/arm-llm
  cp "$t/build/arm-llm" "$2"; rm -rf "$t"
}
build_at a7a12af "$ST/arm-llm-m4"
build_at HEAD "$ST/arm-llm-m5"
bash "$ST/build_variant.sh" bench/m5/variants/attention_neon.s attention "$ST/arm-llm-att" >/dev/null
sha256sum "$ST"/arm-llm-m4 "$ST"/arm-llm-m5 "$ST"/arm-llm-att
export STAGE=$ST
bash "$ST/pi_ab_run.sh" rerun-att-full255 m5neon "$ST/arm-llm-m5" m5att "$ST/arm-llm-att" 10 255 "$PROMPT"
bash "$ST/pi_ab_run.sh" rerun-final-full255 m4scalar "$ST/arm-llm-m4" m5neon "$ST/arm-llm-m5" 10 255 "$PROMPT"
