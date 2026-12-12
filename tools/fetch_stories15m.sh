#!/usr/bin/env bash
# Downloads stories15M.bin from a pinned Hugging Face revision of karpathy/tinyllamas and
# verifies its SHA-256 before installing it. The download goes to a temporary file in
# the same directory and is renamed into place only after verification, so a failed or
# corrupted download never replaces a good model. Run from WSL (curl, sha256sum).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HF_REVISION="58e1696980dcbdf80b2dfe876819104a174f5e78"
URL="https://huggingface.co/karpathy/tinyllamas/resolve/${HF_REVISION}/stories15M.bin"
EXPECTED_SHA256="cd590644d963867a2b6e5a1107f51fad663c41d79c149fbecbbb1f95fa81f49a"
OUT="${ARM_LLM_MODEL:-$ROOT/reference/stories15M.bin}"   # override exists for negative tests

TMP="$(mktemp "$OUT.partial.XXXXXX")"
trap 'rm -f "$TMP"' EXIT

echo "Downloading stories15M.bin from pinned revision ${HF_REVISION} ..."
curl --fail --location --output "$TMP" "$URL"

ACTUAL_SHA256="$(sha256sum "$TMP" | awk '{print $1}')"
if [ "$ACTUAL_SHA256" != "$EXPECTED_SHA256" ]; then
    echo "CHECKSUM MISMATCH (download discarded; existing model left untouched)" >&2
    echo "  expected: $EXPECTED_SHA256" >&2
    echo "  actual:   $ACTUAL_SHA256" >&2
    exit 1
fi

chmod 644 "$TMP"
mv -f "$TMP" "$OUT"
trap - EXIT
echo "stories15M.bin checksum verified and installed: $ACTUAL_SHA256"
