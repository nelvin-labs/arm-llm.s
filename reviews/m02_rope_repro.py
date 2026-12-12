"""Real valid-checkpoint reproduction of RoPE rounding amplification, offline."""
from pathlib import Path
import re
import struct
import subprocess
import tempfile
import sys
from decimal import Decimal, localcontext

ROOT=Path(__file__).resolve().parents[1]
WORK=Path(re.search(r"M02_WORKSPACE=(.*)",(ROOT/"reviews/m02-candidate-evidence.txt").read_text()).group(1))
TREE=WORK/"checkout"
EXTRA=Path(tempfile.mkdtemp(prefix="rope-repro-",dir=WORK))
cfg=(150,1,1,1,1,1,28621 if "--long" in sys.argv else 112)
d,h,L,H,K,v,S=cfg
counts=[v*d,L*d,L*d*d,L*d*(K*d//H),L*d*(K*d//H),L*d*d,L*d,L*d*h,L*h*d,L*d*h,d,S*(d//H)//2,S*(d//H)//2]
size=28+4*sum(counts)
model=EXTRA/"valid-head150.bin"
with model.open("wb") as f:
    f.write(struct.pack("<7i",*cfg));f.truncate(size)
print(f"REVIEWED_COMMIT=3d4ef84475abbd17cf62bf407b13d2d33849cf99\nROPE_REPRO={EXTRA}\nVALID_CONFIG={cfg}; FILE_BYTES={size}",flush=True)
with localcontext() as context:
    context.prec=100
    exponent=struct.unpack("<f",struct.pack("<f",64/150))[0]
    exact=(Decimal.from_float(exponent)*Decimal(10000).ln()).exp()
    lower=Decimal.from_float(float.fromhex("0x1.9726fp+5"))
    upper=Decimal.from_float(float.fromhex("0x1.9726f2p+5"))
    print(f"HIGH_PRECISION_POWER={exact}\nDISTANCE_TO_ASM_POWER={abs(exact-lower)}\nDISTANCE_TO_GLIBC_POWER={abs(exact-upper)}",flush=True)
source=EXTRA/"rope.c"
source.write_text(r'''
#include <inttypes.h>
#include <math.h>
#include <stdio.h>
#include <string.h>
#include "llm_api.h"
static uint64_t ulp(float a,float b){int32_t x,y;memcpy(&x,&a,4);memcpy(&y,&b,4);int64_t ox=x<0?(int64_t)INT32_MIN-x:x,oy=y<0?(int64_t)INT32_MIN-y:y;int64_t z=ox-oy;return z<0?(uint64_t)-z:(uint64_t)z;}
int main(int argc,char **argv) {
    if(argc!=2)return 2;LlmModel m;LlmState s;
    uint64_t r=llm_model_open(argv[1],&m);printf("model_open=%" PRIu64 "\n",r);if(r)return 1;
    r=llm_state_alloc(&m,m.seq_len,&s);printf("state_alloc=%" PRIu64 " ctx=%" PRIu64 "\n",r,s.ctx);if(r)return 1;
    uint64_t half=m.head_size/2,j=32,first=UINT64_MAX,worst=0,wp=0;
    float freq=1.0f/powf(10000.0f,(float)(2*j)/(float)m.head_size);
    for(uint64_t p=0;p<s.ctx;p++) {
        float want=sinf((float)p*freq),actual=s.rope_sin[p*half+j];uint64_t e=ulp(want,actual);
        if(e>2&&first==UINT64_MAX){first=p;printf("first_sin_violation pos=%" PRIu64 " j=%" PRIu64 " asm=%a run_c=%a ulp=%" PRIu64 " abs=%g\n",p,j,actual,want,e,fabs((double)actual-want));}
        if(e>worst){worst=e;wp=p;}
    }
    printf("max_sin_ulp=%" PRIu64 " at_pos=%" PRIu64 " state_bytes=%" PRIu64 "\n",worst,wp,s.total_bytes);
    llm_state_free(&s);llm_model_close(&m);return 0;
}
''')
objects=[p for p in sorted((TREE/"build/obj").glob("*.o")) if p.name!="main.o"]
for argv in [["aarch64-linux-gnu-gcc","-static","-O1","-ffp-contract=off","-mcpu=cortex-a53","-I",TREE/"tests/harness",source,*objects,"-lm","-o",EXTRA/"rope"],
             ["qemu-aarch64","-cpu","cortex-a53",EXTRA/"rope",model]]:
    print("COMMAND: "+" ".join(map(str,argv)),flush=True)
    p=subprocess.run(list(map(str,argv)),cwd=TREE,capture_output=True,timeout=180)
    print(p.stdout.decode()+p.stderr.decode(),end="",flush=True);print(f"EXIT={p.returncode}",flush=True)
    assert p.returncode==0
print("M02 REAL-MODEL ROPE REPRODUCTION COMPLETED",flush=True)
