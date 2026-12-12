#!/bin/bash
# Milestone 5 (WSL, repository root): a chain of A/B comparisons, each candidate
# against the best so far (PLAN.md, Milestone 5, step 2).
#
#   tools/pi_ab_chain.sh <prefix> <base-variant> <candidate-variant>...
#
# Variants are names like A4U8R2P512 (built by tools/mm_variants.sh under build/mm/).
# Each comparison is tools/pi_ab_run.sh <prefix>-<base>-vs-<cand>; a KEEP makes the
# candidate the new base. Prints the final base.
set -eu
PREFIX=$1; BASE=$2; shift 2
tr -d '\r' < tools/pi_ab_run.sh > build/bench/pi_ab_run.sh
for CAND in "$@"; do
  out=$(bash build/bench/pi_ab_run.sh "$PREFIX-$BASE-vs-$CAND" "$BASE" "build/mm/$BASE/arm-llm" \
        "$CAND" "build/mm/$CAND/arm-llm" 10 64)
  echo "$out" | tail -4
  echo "$out" | grep -q "keep rule: KEEP" && BASE=$CAND
  echo "-- best so far: $BASE"
done
echo "FINAL $BASE"
