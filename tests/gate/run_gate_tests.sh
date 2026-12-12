#!/usr/bin/env bash
# Regression tests for the Milestone 0 gate (tools/run_smoke_test.sh), built from the
# false-pass cases in reviews/milestone-00.md. Every broken binary or broken tool must
# make the gate fail. The real smoke binary must pass.
#   run_gate_tests.sh <good-smoke-binary>
set -uo pipefail
export LC_ALL=C

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
GATE="$ROOT/tools/run_smoke_test.sh"
GOOD="$1"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
pass=0 fail=0

check() { # check <name> <want: pass|fail> <cmd...>
    local name="$1" want="$2"
    shift 2
    if "$@" >"$TMP/log" 2>&1; then got=pass; else got=fail; fi
    if [ "$got" = "$want" ]; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1))
        echo "FAIL $name: gate ${got}ed, expected it to ${want}" >&2
        sed 's/^/    /' "$TMP/log" >&2
    fi
}

# asm <name> <body>: assemble a variant that writes MSG (len LEN) and exits with STATUS.
variant() {
    local name="$1" msg="$2" status="$3" extra="${4:-}"
    cat >"$TMP/$name.s" <<EOF
.global _start
.text
_start:
    mov x0, 1
    adr x1, msg
    mov x2, msg_len
    mov x8, 64
    svc #0
$extra
    mov x0, $status
    mov x8, 93
    svc #0
.data
msg: $msg
msg_len = . - msg
EOF
    aarch64-linux-gnu-as -mcpu=cortex-a53 -o "$TMP/$name.o" "$TMP/$name.s" &&
        aarch64-linux-gnu-ld -static -o "$TMP/$name" "$TMP/$name.o"
}

OK_MSG='.ascii "Milestone 0 smoke test: AArch64 syscalls OK\n"'
variant wrong_text '.ascii "Milestone 0 smoke test: AArch64 syscalls XX\n"' 0
variant no_newline '.ascii "Milestone 0 smoke test: AArch64 syscalls OK"' 0
variant extra_newlines '.ascii "Milestone 0 smoke test: AArch64 syscalls OK\n\n\n"' 0
variant embedded_nul '.ascii "Milestone 0 smoke test: AArch64 syscalls OK\0\n"' 0
variant exit_3 "$OK_MSG" 3
printf '#include <stdio.h>\nint main(void){fputs("Milestone 0 smoke test: AArch64 syscalls OK\\n",stdout);return 0;}\n' >"$TMP/dyn.c"
aarch64-linux-gnu-gcc -o "$TMP/dyn" "$TMP/dyn.c"
# Executed SDOT: passes only if the gate runs it on a CPU model that has dot product.
printf '.global _start\n.text\n_start:\n.arch_extension dotprod\n    sdot v0.4s, v1.16b, v2.16b\n    mov x0, 1\n    adr x1, msg\n    mov x2, msg_len\n    mov x8, 64\n    svc #0\n    mov x0, 0\n    mov x8, 93\n    svc #0\n.data\nmsg: .ascii "Milestone 0 smoke test: AArch64 syscalls OK\\n"\nmsg_len = . - msg\n' >"$TMP/sdot.s"
aarch64-linux-gnu-as -mcpu=cortex-a53 -o "$TMP/sdot.o" "$TMP/sdot.s"
aarch64-linux-gnu-ld -static -o "$TMP/sdot" "$TMP/sdot.o"

# Tool shims. A QEMU whose CPU list lacks cortex-a53, but which still runs binaries
# (on the default CPU model), and readelf variants that fail -d / -l.
REAL_QEMU="$(command -v qemu-aarch64)" REAL_READELF="$(command -v readelf)"
mkdir -p "$TMP/shim_qemu" "$TMP/shim_readelf_d" "$TMP/shim_readelf_l"
cat >"$TMP/shim_qemu/qemu-aarch64" <<EOF
#!/usr/bin/env bash
if [ "\$1" = -cpu ] && [ "\$2" = help ]; then echo "Available CPUs:"; echo "  max"; exit 0; fi
[ "\$1" = -cpu ] && shift 2
exec "$REAL_QEMU" "\$@"
EOF
for f in d l; do
    cat >"$TMP/shim_readelf_$f/readelf" <<EOF
#!/usr/bin/env bash
[ "\$1" = -$f ] && exit 42
exec "$REAL_READELF" "\$@"
EOF
done
chmod +x "$TMP"/shim_*/*

check "good smoke binary" pass bash "$GATE" "$GOOD"
check "wrong text" fail bash "$GATE" "$TMP/wrong_text"
check "missing trailing newline" fail bash "$GATE" "$TMP/no_newline"
check "extra newlines" fail bash "$GATE" "$TMP/extra_newlines"
check "embedded NUL" fail bash "$GATE" "$TMP/embedded_nul"
check "exit status 3" fail bash "$GATE" "$TMP/exit_3"
check "dynamic binary" fail env QEMU_LD_PREFIX=/usr/aarch64-linux-gnu bash "$GATE" "$TMP/dyn"
check "executed SDOT on cortex-a53" fail bash "$GATE" "$TMP/sdot"
check "QEMU without cortex-a53 (SDOT binary)" fail env PATH="$TMP/shim_qemu:$PATH" bash "$GATE" "$TMP/sdot"
check "QEMU without cortex-a53 (good binary)" fail env PATH="$TMP/shim_qemu:$PATH" bash "$GATE" "$GOOD"
check "readelf -d fails" fail env PATH="$TMP/shim_readelf_d:$PATH" bash "$GATE" "$GOOD"
check "readelf -l fails" fail env PATH="$TMP/shim_readelf_l:$PATH" bash "$GATE" "$GOOD"
check "missing binary" fail bash "$GATE" "$TMP/does_not_exist"

# Reference-fixture integrity (M0-02): an altered model must be refused before the
# reference runs, even when the change (in the unused legacy RoPE table) leaves the
# greedy output unchanged.
FIX="$ROOT/tools/reference_fixture.sh"
check "fixture verify with pinned inputs" pass bash "$FIX"
cp "$ROOT/reference/stories15M.bin" "$TMP/altered.bin"
python3 - "$TMP/altered.bin" <<'EOF'
import sys
with open(sys.argv[1], "r+b") as f:
    f.seek(-1, 2); b = f.read(1); f.seek(-1, 2); f.write(bytes([b[0] ^ 1]))
EOF
check "fixture refuses altered model" fail env ARM_LLM_MODEL="$TMP/altered.bin" bash "$FIX"
check "fixture refuses missing model" fail env ARM_LLM_MODEL="$TMP/none.bin" bash "$FIX"

# Download integrity (M0-06): a failed or corrupted download must not replace a good
# model. Runs against a scratch copy, so the real model is never at risk.
FETCH="$ROOT/tools/fetch_stories15m.sh"
mkdir -p "$TMP/curl_fail" "$TMP/curl_bad"
cp "$ROOT/reference/stories15M.bin" "$TMP/model_copy.bin"
GOOD_SHA="$(sha256sum "$TMP/model_copy.bin" | awk '{print $1}')"
for kind in fail bad; do
    status=22; [ "$kind" = bad ] && status=0
    cat >"$TMP/curl_$kind/curl" <<EOF
#!/usr/bin/env bash
while [ \$# -gt 0 ]; do [ "\$1" = --output ] && { printf broken >"\$2"; }; shift; done
exit $status
EOF
    chmod +x "$TMP/curl_$kind/curl"
done
check "fetch: curl failure" fail env PATH="$TMP/curl_fail:$PATH" ARM_LLM_MODEL="$TMP/model_copy.bin" bash "$FETCH"
check "fetch: corrupt download" fail env PATH="$TMP/curl_bad:$PATH" ARM_LLM_MODEL="$TMP/model_copy.bin" bash "$FETCH"
check "fetch: good model left intact" pass test "$(sha256sum "$TMP/model_copy.bin" | awk '{print $1}')" = "$GOOD_SHA"
check "fetch: no partial files left" pass test -z "$(ls "$TMP"/model_copy.bin.partial.* 2>/dev/null)"

echo "gate regression tests: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
