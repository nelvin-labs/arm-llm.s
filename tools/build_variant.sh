#!/bin/bash
# Milestone 5: build an engine binary from the committed sources with one production
# module replaced by an archived variant (bench/m5/variants/), in a scratch tree.
#
#   tools/build_variant.sh <variant.s> <module> <out-binary>
#   e.g. tools/build_variant.sh bench/m5/variants/attention_neon.s attention /tmp/att/arm-llm
#
# Run from WSL in the repository root. The repository's own build/ is not touched.
set -eu
VAR=$1; MOD=$2; OUT=$3
T=$(mktemp -d /tmp/arm-llm-variant.XXXXXX)
git archive HEAD src Makefile | tar -x -C "$T"
cp "$VAR" "$T/src/asm/$MOD.s"
make -s -C "$T" build/arm-llm
mkdir -p "$(dirname "$OUT")"
cp "$T/build/arm-llm" "$OUT"
rm -rf "$T"
sha256sum "$OUT"
