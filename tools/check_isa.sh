#!/usr/bin/env bash
# Scans AArch64 code for instructions the Raspberry Pi 3 Model A+'s Cortex-A53 (BCM2837B0;
# same instruction set as the BCM2837, which the messages below name) does not
# implement. That core is ARMv8.0-A with AdvSIMD and CRC32, but no crypto extension.
#
#   check_isa.sh <elf-or-object> [src_dir]   scan one file (plus sources, if given)
#   check_isa.sh --self-test                 prove the scanner catches planted cases
#
# The checks:
#  1. Linked executables are judged the way the kernel loads them, by program header:
#     - every executable PT_LOAD segment must have memsz == filesz
#     - every byte of such a segment must belong to an executable (SHF_EXECINSTR)
#       section
#     - no non-executable section may overlap it
#     - its raw bytes are disassembled as AArch64 code, ignoring section names, flags
#       and mapping symbols
#     Section headers are only cross-checked; they never exempt a byte from the scan.
#  2. Relocatable objects: a symbol-stripped copy is disassembled (`$d` mapping symbols
#     removed), so data-encoded words in executable sections are decoded too.
#  3. Forbidden mnemonics and operand forms (denylist below). Undecodable words
#     (.inst / undefined), raw .word, and udf are rejected.
#  4. With src_dir: no .arch/.arch_extension/.cpu/.inst directives in the sources.
# Inspection-tool failures fail the check; missing evidence is never a pass.
set -euo pipefail
export LC_ALL=C

OBJDUMP=aarch64-linux-gnu-objdump
OBJCOPY=aarch64-linux-gnu-objcopy
READELF=readelf
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# Forbidden mnemonics (FEAT_DotProd, I8MM, BF16, FHM, crypto/SHA3/SM, LS64, LSE, RDM,
# FCMA, JSCVT, RCpc, FRINTTS, SME, raw words, permanently-undefined).
DENY_MNEMONIC='^(sdot|udot|usdot|sudot|smmla|ummla|usmmla|bfdot|bfmmla|bfmlal[bt]|bfcvtn?2?|fmlal2?|fmlsl2?|aes[ed]|aesi?mc|sha1[chmp]|sha1su[01]|sha256h2?|sha256su[01]|sha512h2?|sha512su[01]|sm3[a-z0-9]*|sm4[a-z]*|eor3|bcax|rax1|xar|ld64b|st64bv?0?|cas[a-z]*|swp[a-z]*|ld(add|clr|eor|set|smax|smin|umax|umin)[a-z]*|st(add|clr|eor|set|smax|smin|umax|umin)[a-z]*|sqrdml[as]h|fcmla|fcadd|fjcvtzs|ldapu?r[a-z]*|stlur[a-z]*|frint(32|64)[xz]|smstart|smstop|udf|[.]inst|[.]word)$'

err() { echo "ISA CHECK FAILED: $*" >&2; return 1; }

# deny_scan <objdump-output> <label>: applies the denylist to every decoded instruction.
# objdump must have run with -z: by default it collapses runs of zero words into "...",
# leaving them undecoded. Any "..." left in the output is itself a failure.
deny_scan() {
    local bad
    if grep -qE '^[[:space:]]*\.\.\.[[:space:]]*$' "$1"; then
        err "$2: objdump elided bytes (\"...\"), so not every byte was decoded"
        return 1
    fi
    bad="$(awk -v deny="$DENY_MNEMONIC" '
        /^ *[0-9a-f]+:\t/ {
            line = $0
            sub(/^ *[0-9a-f]+:\t/, "", line)
            mnem = line; sub(/[ \t].*$/, "", mnem)
            ops = line;  sub(/^[^ \t]*[ \t]*/, "", ops); sub(/\/\/.*$/, "", ops)
            reason = ""
            if (mnem ~ deny)                                   reason = "forbidden mnemonic or raw word"
            else if (ops ~ /(^|[^a-z0-9])[zp][0-9]+(\.[bhsdq]|\/[zm])/) reason = "SVE register"
            else if (ops ~ /(^|[^a-z0-9])za([^a-z0-9]|$)/)         reason = "SME register"
            else if (mnem ~ /^pmull2?$/ && ops ~ /\.1q/)       reason = "64-bit PMULL (crypto)"
            else if (mnem ~ /^f/ && mnem !~ /^fcvt/ && (ops ~ /\.[48]h/ || ops ~ /(^|[^a-z0-9])h[0-9]+([^0-9]|$)/))
                                                               reason = "FP16 arithmetic"
            if (reason != "") print "  " reason ": " $0
        }' "$1")"
    if [ -n "$bad" ]; then
        err "$2 contains instructions unavailable on Cortex-A53:"$'\n'"$bad"
        return 1
    fi
}

scan_object() {
    local file="$1"
    $OBJCOPY --strip-all "$file" "$WORK/stripped" 2>"$WORK/objcopy.err" ||
        { err "objcopy --strip-all failed: $(cat "$WORK/objcopy.err")"; return 1; }
    $OBJDUMP -d -z --no-show-raw-insn "$WORK/stripped" >"$WORK/dis" 2>"$WORK/objdump.err" ||
        { err "objdump failed: $(cat "$WORK/objdump.err")"; return 1; }
    [ ! -s "$WORK/objdump.err" ] || { err "objdump warnings: $(cat "$WORK/objdump.err")"; return 1; }
    grep -q '^Disassembly of section' "$WORK/dis" || { err "$file: no executable section found"; return 1; }
    deny_scan "$WORK/dis" "$file"
}

scan_executable() {
    local file="$1" layout off size n=0
    $READELF -lW "$file" >"$WORK/segs" 2>&1 || { err "readelf -lW failed: $(head -c 300 "$WORK/segs")"; return 1; }
    $READELF -SW "$file" >"$WORK/secs" 2>&1 || { err "readelf -SW failed: $(head -c 300 "$WORK/secs")"; return 1; }
    # Emits "SEG <offset> <filesz>" per executable LOAD segment, or "BAD <reason>".
    # Counters start at numeric 0: an unset awk variable used as a subscript is "".
    layout="$(awk '
        BEGIN { ns = 0; nc = 0; file = 0 }
        function hex(s,   i, v) { s = tolower(s); sub(/^0x/, "", s); v = 0
            for (i = 1; i <= length(s); i++) v = v * 16 + index("0123456789abcdef", substr(s, i, 1)) - 1
            return v }
        FNR == 1 { file++ }
        file == 1 && /^Program Headers:/ { ph = 1; next }
        file == 1 && ph && /^  LOAD +0x/ {
            flags = ""; for (i = 7; i < NF; i++) flags = flags $i
            if (flags ~ /E/) { so[ns] = hex($2); sf[ns] = hex($5); sm[ns] = hex($6); ns++ }
            next
        }
        file == 2 && /^ *\[ *[0-9]+\]/ {
            line = $0; sub(/^ *\[ *[0-9]+\] */, "", line); k = split(line, f, /[ \t]+/)
            if (k < 9 || f[2] == "NULL" || f[2] == "NOBITS") next
            flg = (k >= 10) ? f[7] : ""
            if (hex(f[5]) == 0) next
            name[nc] = f[1]; x[nc] = (flg ~ /X/); a[nc] = hex(f[4]); b[nc] = a[nc] + hex(f[5]); nc++
        }
        END {
            for (s = 0; s < ns; s++) {
                lo = so[s]; hi = so[s] + sf[s]
                if (sm[s] != sf[s]) { print "BAD executable segment at file offset " lo " has memsz != filesz (zero-filled executable memory)"; continue }
                for (c = 0; c < nc; c++)
                    if (!x[c] && a[c] < hi && b[c] > lo)
                        print "BAD non-executable section " name[c] " lies inside an executable segment"
                cur = lo
                do { moved = 0
                     for (c = 0; c < nc; c++) if (x[c] && a[c] <= cur && cur < b[c]) { cur = b[c]; moved = 1 }
                } while (moved && cur < hi)
                if (cur < hi) print "BAD executable segment bytes " cur ".." hi " are not covered by executable sections"
                print "SEG " lo " " sf[s]
            }
            if (ns == 0) print "BAD no executable LOAD segment"
        }' "$WORK/segs" "$WORK/secs")"
    if grep -q '^BAD' <<<"$layout"; then
        err "$file has an unsafe executable layout:"$'\n'"$(grep '^BAD' <<<"$layout" | sed 's/^BAD /  /')"
        return 1
    fi
    while read -r _ off size; do
        n=$((n + 1))
        # One dd, no pipe: `tail | head` SIGPIPEs under pipefail when the segment ends
        # before the file does.
        dd if="$file" of="$WORK/seg$n.bin" iflag=skip_bytes,count_bytes bs=65536 \
            skip="$off" count="$size" status=none || { err "dd of segment $n failed"; return 1; }
        [ "$(stat -c %s "$WORK/seg$n.bin")" -eq "$size" ] || { err "could not extract executable segment $n"; return 1; }
        $OBJDUMP -D -z -b binary -m aarch64 --no-show-raw-insn "$WORK/seg$n.bin" >"$WORK/seg$n.dis" 2>"$WORK/objdump.err" ||
            { err "objdump of segment $n failed: $(cat "$WORK/objdump.err")"; return 1; }
        deny_scan "$WORK/seg$n.dis" "$file (executable segment $n)" || return 1
    done < <(grep '^SEG' <<<"$layout")
}

scan_file() {
    local file="$1"
    [ -f "$file" ] || { err "$file not found"; return 1; }
    $READELF -h "$file" >"$WORK/hdr" 2>&1 || { err "readelf -h failed: $(head -c 300 "$WORK/hdr")"; return 1; }
    if grep -qE '^[[:space:]]*Type:[[:space:]]+EXEC' "$WORK/hdr"; then
        scan_executable "$file"
    elif grep -qE '^[[:space:]]*Type:[[:space:]]+REL' "$WORK/hdr"; then
        scan_object "$file"
    else
        err "$file: unsupported ELF type (only EXEC and REL are scanned)"
    fi
}

scan_sources() {
    local dir="$1" hits
    hits="$(grep -rnE '^[[:space:]]*\.(arch|arch_extension|cpu|inst)([[:space:]]|$)' "$dir" || true)"
    if [ -n "$hits" ]; then
        err "sources override the target CPU or emit raw instruction words:"$'\n'"$hits"
        return 1
    fi
}

self_test() {
    local t="$WORK/selftest" rc=0 insn
    mkdir -p "$t"
    local forbidden=(
        "sdot v0.4s, v1.16b, v2.16b" "udot v0.2s, v1.8b, v2.8b" "smmla v0.4s, v1.16b, v2.16b"
        "bfdot v0.4s, v1.8h, v2.8h" "fmlal v0.2s, v1.2h, v2.2h" "aese v0.16b, v1.16b"
        "sha256h q0, q1, v2.4s" "pmull v0.1q, v1.1d, v2.1d" "eor3 v0.16b, v1.16b, v2.16b, v3.16b"
        "ldadd x0, x1, [x2]" "casal x0, x1, [x2]" "swp w0, w1, [x2]" "stadd w0, [x1]"
        "sqrdmlah v0.4s, v1.4s, v2.4s" "fcmla v0.4s, v1.4s, v2.4s, #0" "fjcvtzs w0, d1"
        "ldapr x0, [x1]" "frint32x v0.4s, v1.4s" "fadd v0.8h, v1.8h, v2.8h" "fadd h0, h1, h2"
        "fmov h0, w1" "ld1w {z0.s}, p0/z, [x0]" "ptrue p0.s" "smstart" ".inst 0xffffffff"
        "udf #0" ".zero 64"
        # Milestone 5: by-element and FP16 look-alikes of the AdvSIMD forms the kernels use
        "sdot v0.4s, v1.16b, v2.4b[0]" "udot v0.4s, v1.16b, v2.4b[1]" "fmlal v0.4s, v1.4h, v2.h[0]"
        "fmlal2 v0.4s, v1.4h, v2.4h" "bfdot v0.4s, v1.8h, v2.2h[0]" "bfmmla v0.4s, v1.8h, v2.8h"
        "fmla v0.8h, v1.8h, v2.h[0]" "fmla v0.8h, v1.8h, v2.8h" "faddp v0.8h, v1.8h, v2.8h"
        "faddp h0, v1.2h" "usdot v0.4s, v1.16b, v2.16b")
    for insn in "${forbidden[@]}"; do
        printf '.text\n%s\n' "$insn" >"$t/t.s"
        aarch64-linux-gnu-as -march=armv9.4-a+sve2+sme+crypto+sha3+sm4+i8mm+bf16+fp16fml+ls64 \
            -o "$t/t.o" "$t/t.s"
        if (scan_file "$t/t.o") 2>/dev/null; then
            echo "SELF-TEST FAILED: not flagged: $insn" >&2; rc=1
        fi
    done

    # Executables that each plant exactly ONE defect, and the reason the scan must give.
    # The linker script reproduces reviews/round2-adversarial-evidence.txt: a section
    # named .text* but not flagged executable, placed in the R E segment without the
    # ELF header.
    printf 'SECTIONS { . = 0x400000; .text : { *(.text) } .text_payload : { *(.text_payload) } }\n' >"$t/payload.ld"
    local SEP="-z separate-code" LDS="-T $t/payload.ld"
    local exe=(
        "unreachable SDOT|_start: mov x8, 93\n svc #0\n.arch_extension dotprod\n sdot v0.4s, v1.16b, v2.16b|$SEP|forbidden mnemonic"
        "SDOT as .word data in .text|_start: mov x8, 93\n svc #0\n.word 0x4e829420|$SEP|forbidden mnemonic"
        "AESE as .word data in .text|_start: mov x8, 93\n svc #0\n.word 0x4e284820|$SEP|forbidden mnemonic"
        "nop in a non-exec section in the exec segment|_start: mov x8, 93\n svc #0\n.section .text_payload,\"a\"\n.word 0xd503201f|$LDS|non-executable section .text_payload"
        "SDOT in a non-exec .text_payload (round-2 case)|_start: mov x8, 93\n svc #0\n.section .text_payload,\"a\"\n.word 0x4e829420|$LDS|executable segment"
        "SDOT in an executable .text_payload|_start: mov x8, 93\n svc #0\n.section .text_payload,\"ax\"\n.word 0x4e829420|$LDS|forbidden mnemonic"
        "zero words at the end of .text (round-3 zero-tail case)|_start: mov x8, 93\n svc #0\n.skip 64|$SEP|forbidden mnemonic"
        "ELF header inside the executable segment|_start: mov x8, 93\n svc #0|-z noseparate-code|not covered by executable sections"
        ".rodata in the executable segment|_start: mov x8, 93\n svc #0\n.section .rodata\n.word 0xd503201f|-z noseparate-code|non-executable section .rodata")
    local case name body ldflags want
    for case in "${exe[@]}"; do
        IFS='|' read -r name body ldflags want <<<"$case"
        printf '.global _start\n.text\n%b\n' "$body" >"$t/e.s"
        aarch64-linux-gnu-as -mcpu=cortex-a53 -o "$t/e.o" "$t/e.s"
        # shellcheck disable=SC2086
        aarch64-linux-gnu-ld -static $ldflags -o "$t/e" "$t/e.o"
        if (scan_file "$t/e") 2>"$t/why"; then
            echo "SELF-TEST FAILED: not flagged: $name" >&2; rc=1
        elif ! grep -q "$want" "$t/why"; then
            echo "SELF-TEST FAILED: $name flagged for the wrong reason (want '$want'):" >&2
            sed 's/^/    /' "$t/why" >&2; rc=1
        fi
    done

    # Base ARMv8.0 + AdvSIMD + CRC32 must pass, including look-alikes of forbidden forms,
    # with an SDOT encoding present only in non-executable .rodata.
    cat >"$t/ok.s" <<'EOF'
.global _start
.text
_start:
    pmull   v0.8h, v1.8b, v2.8b
    fcvtl   v0.4s, v1.4h
    fcvtn   v0.4h, v1.4s
    fcvt    s0, h1
    ldr     h0, [x0]
    str     h0, [x0]
    crc32w  w0, w1, w2
    fmla    v0.4s, v1.4s, v2.4s
    ld1     {v0.4s, v1.4s}, [x0], #32
    ldaxr   x0, [x1]
    stlxr   w2, x0, [x1]
    ldar    x0, [x1]
    stlr    x0, [x1]
    mov     x0, x29
    add     x0, x1, #0x10
    sdiv    x0, x1, x2
    frecpe  v0.4s, v1.4s
    frsqrte v0.4s, v1.4s
    zip1    v0.4s, v1.4s, v2.4s
    prfm    pldl1keep, [x0]
    // Milestone 5: every AdvSIMD form llm_matmul uses (and the by-element fmla)
    fmla    v16.4s, v8.4s, v0.4s
    fmla    v16.4s, v4.4s, v3.s[0]
    fadd    v16.4s, v16.4s, v17.4s
    faddp   v16.4s, v16.4s, v16.4s
    faddp   s16, v16.2s
    movi    v16.16b, #0
    ldp     q0, q1, [x9], #32
    ldr     q0, [x9], #16
    stp     q16, q17, [x11], #32
    prfm    pldl1strm, [x12, #512]
    fmadd   s16, s8, s0, s16
.section .rodata
    .word   0x4e829420
EOF
    aarch64-linux-gnu-as -mcpu=cortex-a53 -o "$t/ok.o" "$t/ok.s"
    aarch64-linux-gnu-ld -static -z separate-code -o "$t/ok" "$t/ok.o"
    if ! (scan_file "$t/ok.o") || ! (scan_file "$t/ok"); then
        echo "SELF-TEST FAILED: allowed Cortex-A53 code (or non-executable data) was flagged" >&2; rc=1
    fi
    mkdir -p "$t/src"
    printf '.text\n.inst 0xd503201f\n' >"$t/src/x.s"
    if (scan_sources "$t/src") 2>/dev/null; then
        echo "SELF-TEST FAILED: .inst directive in sources not flagged" >&2; rc=1
    fi
    [ $rc -eq 0 ] && echo "ISA self-test passed (${#forbidden[@]} forbidden forms; ${#exe[@]} single-defect executables flagged for the right reason; allowed set clean)"
    return $rc
}

if [ "${1:-}" = "--self-test" ]; then
    self_test
    exit $?
fi
[ $# -ge 1 ] || { echo "usage: $0 <elf-or-object> [src_dir] | --self-test" >&2; exit 2; }
scan_file "$1"
[ $# -ge 2 ] && scan_sources "$2"
echo "ISA check passed: $1: every executable byte decodes to an allowed Cortex-A53 (BCM2837) instruction and belongs to an executable section"
