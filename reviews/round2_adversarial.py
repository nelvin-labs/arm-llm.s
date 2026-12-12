"""Additional independent round-2 probes; changes only isolated WSL /tmp artifacts."""
import json
from pathlib import Path
import random
import re
import struct
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
primary_log = Path(sys.argv[1]) if len(sys.argv)>1 else ROOT / "reviews/round2-candidate-evidence.txt"
WORK = Path(re.search(r"ROUND2_WORKSPACE=(.*)", primary_log.read_text()).group(1))
TREE = WORK / "checkout"
EXTRA = Path(tempfile.mkdtemp(prefix="adversarial-", dir=WORK))
print(f"REVIEWED_COMMIT=e2260a55312394d210aed23583430ac76a130200\nEXTRA={EXTRA}", flush=True)


def run(argv, expected=0, show=True, **kwargs):
    print("COMMAND: " + " ".join(map(str, argv)), flush=True)
    p = subprocess.run(list(map(str, argv)), cwd=TREE, capture_output=True, timeout=60, **kwargs)
    if show:
        print(p.stdout.decode(errors="backslashreplace") + p.stderr.decode(errors="backslashreplace"), end="", flush=True)
    else:
        (EXTRA / "header-results.txt").write_bytes(p.stdout)
        print(f"Captured {len(p.stdout)} stdout bytes in {EXTRA / 'header-results.txt'}", flush=True)
    print(f"EXIT={p.returncode}", flush=True)
    if expected is not None:
        assert p.returncode == expected
    return p


source = EXTRA / "boundary.c"
source.write_text(r'''
#include <inttypes.h>
#include <stdio.h>
#include <string.h>
#include "llm_api.h"
int main(int argc, char **argv) {
    if (argc == 2 && strcmp(argv[1], "arena") == 0) {
        LlmArena a;
        if (llm_arena_init(&a, 4096)) return 2;
        void *p = llm_arena_alloc(&a, 1, UINT64_C(1) << 63);
        printf("base=%p requested_alignment=2^63 pointer=%p used=%" PRIu64 " remainder=%" PRIu64 "\n",
               a.base, p, a.used, (uint64_t)(uintptr_t)p & ((UINT64_C(1)<<63)-1));
        llm_arena_free(&a);
        return 0;
    }
    int32_t header[7]; uint64_t size;
    while (fread(header, sizeof header, 1, stdin) == 1 && fread(&size, 8, 1, stdin) == 1) {
        LlmModel m;
        memset(&m, 0, sizeof m);
        uint64_t s = llm_model_parse(header, size, &m);
        printf("%" PRIu64 " %" PRIu64, s, m.expected_size);
        if (s == 0 || s == 11 || s == 12) {
            const float *p[] = {m.tok_emb,m.rms_att,m.wq,m.wk,m.wv,m.wo,m.rms_ffn,
                               m.w1,m.w2,m.w3,m.rms_final,m.wcls};
            for(unsigned i=0;i<sizeof p/sizeof p[0];i++)
                printf(" %" PRIu64, (uint64_t)(uintptr_t)p[i]-(uint64_t)(uintptr_t)header);
        }
        puts("");
    }
    return 0;
}
''')
binary = EXTRA / "boundary"
objects = [TREE / f"build/obj/{m}.o" for m in ("sys", "io", "str", "arith", "model", "arena", "state")]
run(["aarch64-linux-gnu-gcc", "-static", "-O1", "-Wall", "-Wextra", "-Werror", "-mcpu=cortex-a53", "-I", TREE / "tests/harness", source, *objects, "-o", binary])
run(["qemu-aarch64", "-cpu", "cortex-a53", binary, "arena"])

# Arbitrary-precision oracle expressed as ordered tensors rather than the harness's
# consolidated 128-bit expression. Check both rejection and all returned offsets.
def oracle(c, size):
    d,h,L,H,K,v,S = c
    if size < 28: return [4,0]
    if d == 0x616b3432: return [5,0]
    if min(d,h,L,H,K,S) <= 0 or v in (0,-(1<<31)): return [6,0]
    if d % H: return [7,0]
    if K>H or H%K: return [8,0]
    hs=d//H
    if hs%2: return [9,0]
    kv=K*hs; V=abs(v)
    counts=[V*d,L*d,L*d*d,L*d*kv,L*d*kv,L*d*d,L*d,L*d*h,L*h*d,L*d*h,d,S*(hs//2),S*(hs//2)]
    if v<0: counts.append(V*d)
    cursor=28; offsets=[]
    for n in counts:
        offsets.append(cursor)
        cursor+=4*n
        if cursor >= 1<<64: return [10,0]
    pointers=offsets[:11]+[28 if v>0 else offsets[13]]
    return [11 if size<cursor else 12 if size>cursor else 0,cursor,*pointers]

rng=random.Random(0xA532026)
cases=[]
for i in range(5000):
    H=rng.randint(1,32); hs=2*rng.randint(1,64)
    div=[x for x in range(1,H+1) if H%x==0]
    c=[H*hs,rng.randint(1,1024),rng.randint(1,12),H,rng.choice(div),rng.choice([-1,1])*rng.randint(1,4096),rng.randint(1,1024)]
    if i%2:
        c[rng.randrange(7)]=rng.choice([-(1<<31),-1,0,1,2,(1<<31)-1,1<<30,1<<20])
    result=oracle(c,0xffffffffffffffff)
    size=rng.choice([0,27,28,0xffffffffffffffff,result[1],max(0,result[1]-1),min(0xffffffffffffffff,result[1]+1)])
    cases.append((c,size,oracle(c,size)))
payload=b"".join(struct.pack("<7iQ",*c,s) for c,s,_ in cases)
p=run(["qemu-aarch64","-cpu","cortex-a53",binary],input=payload,show=False)
lines=p.stdout.decode().splitlines()
assert len(lines)==len(cases)
for i,(line,(_,_,want)) in enumerate(zip(lines,cases)):
    assert list(map(int,line.split()))==want,(i,line,want)
print("PASS: 5000 independently generated Python-bigint status/size/tensor-offset cases",flush=True)

# A section name resembling .text does not make its bytes disassemblable with -d.
asm=EXTRA/"hidden.s"
asm.write_text('.global _start\n.text\n_start:\n mov x0,0\n mov x8,93\n svc #0\n.section .text_payload,"a"\n.word 0x4e829420\n')
link=EXTRA/"hidden.ld"
link.write_text('PHDRS { code PT_LOAD FLAGS(5); }\nSECTIONS { . = 0x400000; .text : { *(.text) } :code .text_payload : { *(.text_payload) } :code }\n')
run(["aarch64-linux-gnu-as","-mcpu=cortex-a53","-o",EXTRA/"hidden.o",asm])
hidden=EXTRA/"hidden"
run(["aarch64-linux-gnu-ld","-static","-T",link,"-o",hidden,EXTRA/"hidden.o"])
run(["readelf","-lW","-SW",hidden])
run(["aarch64-linux-gnu-objdump","-D","-j",".text_payload",hidden])
scan=run(["bash","tools/check_isa.sh",hidden],expected=None)
print(f"HIDDEN_EXECUTABLE_DATA_SCAN_EXIT={scan.returncode}",flush=True)

# Pinned-blob extraction must ignore even deliberately uncompilable working-tree C.
ref=TREE/"reference/llama2.c/run.c"
original=ref.read_bytes()
try:
    ref.write_text('#error REVIEW_SENTINEL_MUST_NOT_BE_COMPILED\n')
    run(["bash","tools/reference_fixture.sh"])
finally:
    ref.write_bytes(original)
print("PASS: reference fixture compiles pinned blob despite changed working-tree run.c",flush=True)
print("ADDITIONAL ROUND-2 PROBES COMPLETED",flush=True)
