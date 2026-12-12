#!/usr/bin/env bash
# Builds the pinned llama2.c reference (native x86_64, accuracy-oriented: -O3, no
# fast-math) and runs a deterministic greedy generation, after checking every input's
# identity: model and tokenizer SHA-256, and the reference submodule commit. run.c is
# compiled from the pinned commit's git blob, not the working tree, so local edits or
# CRLF conversion cannot change the oracle.
#
#   reference_fixture.sh            verify: regenerate into a temp dir and require stdout
#                                   to match the committed fixture byte for byte (default)
#   reference_fixture.sh --update   deliberately rewrite tests/fixtures/reference/
#
# stderr holds only timing (tok/s), which varies between runs; it is recorded but never
# compared.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REF="$ROOT/reference/llama2.c"
MODEL="${ARM_LLM_MODEL:-$ROOT/reference/stories15M.bin}"   # override exists for negative tests
FIXTURE="$ROOT/tests/fixtures/reference"

REF_COMMIT="350e04fe35433e6d2941dce5a1f53308f87058eb"
MODEL_SHA256="cd590644d963867a2b6e5a1107f51fad663c41d79c149fbecbbb1f95fa81f49a"
TOKENIZER_SHA256="50a52ef822ee9e83de5ce9d0be0a025a773d019437f58b5ff9dcafb063ece361"
PROMPT="Once upon a time"
STEPS=64
TEMP=0.0
SEED=42

MODE="${1:-verify}"
case "$MODE" in verify | --verify) MODE=verify ;; --update) MODE=update ;;
    *) echo "usage: $0 [--verify | --update]" >&2; exit 2 ;; esac

fail() { echo "REFERENCE FIXTURE FAILED: $1" >&2; exit 1; }
sha() { sha256sum "$1" | awk '{print $1}'; }

[ -f "$MODEL" ] || fail "missing $MODEL; run tools/fetch_stories15m.sh"
[ "$(sha "$MODEL")" = "$MODEL_SHA256" ] || fail "stories15M.bin SHA-256 is $(sha "$MODEL"), expected $MODEL_SHA256"
[ "$(sha "$REF/tokenizer.bin")" = "$TOKENIZER_SHA256" ] || fail "tokenizer.bin SHA-256 mismatch"
head="$(git -C "$REF" rev-parse HEAD)" || fail "reference/llama2.c is not a git checkout"
[ "$head" = "$REF_COMMIT" ] || fail "reference/llama2.c is at $head, expected pinned $REF_COMMIT"

# Compile the pinned commit's run.c blob, not the working-tree file. A Windows checkout
# with core.autocrlf=true rewrites the submodule's text files to CRLF, and a local edit
# would silently change the oracle. The blob is byte-exact upstream source either way.
mkdir -p "$ROOT/build/ref"
git -C "$REF" show "$REF_COMMIT:run.c" >"$ROOT/build/ref/run.c" ||
    fail "cannot extract run.c from pinned commit $REF_COMMIT"
cc -O3 -o "$ROOT/build/run_ref" "$ROOT/build/ref/run.c" -lm

OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT
"$ROOT/build/run_ref" "$MODEL" -z "$REF/tokenizer.bin" \
    -t "$TEMP" -s "$SEED" -n "$STEPS" -i "$PROMPT" \
    >"$OUT/greedy_stdout.txt" 2>"$OUT/greedy_stderr.txt"
{
    echo "llama2.c commit: $head"
    echo "compiler: $(cc --version | head -1)"
    echo "build: cc -O3 -o build/run_ref reference/llama2.c/run.c -lm  (run.c taken from the pinned commit's blob)"
    echo "run: build/run_ref reference/stories15M.bin -z reference/llama2.c/tokenizer.bin -t $TEMP -s $SEED -n $STEPS -i \"$PROMPT\""
    echo "stories15M.bin sha256: $MODEL_SHA256"
    echo "tokenizer.bin sha256: $TOKENIZER_SHA256"
} >"$OUT/greedy_meta.txt"

if [ "$MODE" = update ]; then
    mkdir -p "$FIXTURE"
    cp "$OUT"/greedy_*.txt "$FIXTURE/"
    echo "reference fixture rewritten in $FIXTURE"
    cat "$FIXTURE/greedy_meta.txt"
else
    cmp -s "$OUT/greedy_stdout.txt" "$FIXTURE/greedy_stdout.txt" ||
        fail "greedy stdout differs from committed fixture"
    echo "reference fixture verified: inputs pinned, greedy stdout identical ($(sha "$FIXTURE/greedy_stdout.txt"))"
fi
