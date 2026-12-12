"""Bounded negative RSS controls and ownership-documentation probe, dev-only."""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

ROOT=Path(__file__).resolve().parents[1]
log=Path(sys.argv[1]) if len(sys.argv)>1 else ROOT/"reviews/round2-candidate-evidence.txt"
WORK=Path(re.search(r"ROUND2_WORKSPACE=(.*)",log.read_text()).group(1))
TREE=WORK/"checkout"
EXTRA=Path(tempfile.mkdtemp(prefix="contract-controls-",dir=WORK))
print(f"REVIEWED_COMMIT=e2260a55312394d210aed23583430ac76a130200\nEXTRA={EXTRA}",flush=True)


def run(argv,expected=0):
    print("COMMAND: "+" ".join(map(str,argv)),flush=True)
    p=subprocess.run(list(map(str,argv)),cwd=TREE,capture_output=True,timeout=60)
    print(p.stdout.decode()+p.stderr.decode(),end="",flush=True)
    print(f"EXIT={p.returncode}",flush=True)
    assert p.returncode==expected
    return p


source=EXTRA/"rss-high.c"
source.write_text('#include <stdlib.h>\nint main(void){size_t n=280UL*1024*1024; volatile unsigned char *p=malloc(n); if(!p)return 77; for(size_t i=0;i<n;i+=4096)p[i]=1; free((void*)p); return 0;}\n')
run(["aarch64-linux-gnu-gcc","-static","-O1","-mcpu=cortex-a53","-o",EXTRA/"rss-high",source])
run(["bash","tools/measure_rss.sh",EXTRA/"rss-high","build/arm-llm","reference/stories15M.bin"],1)
source=EXTRA/"exit77.c"
source.write_text('int main(void){return 77;}\n')
run(["aarch64-linux-gnu-gcc","-static","-O1","-mcpu=cortex-a53","-o",EXTRA/"exit77",source])
run(["bash","tools/measure_rss.sh",EXTRA/"exit77","build/arm-llm","reference/stories15M.bin"],1)
source=EXTRA/"ownership.c"
source.write_text(r'''
#include <inttypes.h>
#include <stdio.h>
#include <string.h>
#include "llm_api.h"
int64_t __wrap_sys_mmap(uint64_t a,uint64_t b,int64_t c,int64_t d,int64_t e,int64_t f) {
    (void)a;(void)b;(void)c;(void)d;(void)e;(void)f; return -12;
}
int main(void) {
    int32_t h[7]={2,1,1,1,1,1,1};
    LlmModel m; LlmState s;
    if(llm_model_parse(h,156,&m)) return 2;
    memset(&s,0x5a,sizeof s);
    uint64_t r=llm_state_alloc(&m,1,&s);
    printf("state_alloc: status=%" PRIu64 " arena.base=%p total_bytes=%" PRIu64 "\n",r,s.arena.base,s.total_bytes);
    llm_state_free(&s);
    memset(&m,0x5a,sizeof m);
    r=llm_model_open("/nonexistent/review-model.bin",&m);
    printf("model_open: status=%" PRIu64 " map_base=%p dim=0x%" PRIx64 "\n",r,m.map_base,m.dim);
    llm_model_close(&m);
    return 0;
}
''')
objects=[TREE/f"build/obj/{m}.o" for m in ("sys","model","arena","state")]
run(["aarch64-linux-gnu-gcc","-static","-O1","-Wall","-Wextra","-Werror","-mcpu=cortex-a53","-I",TREE/"tests/harness","-Wl,--wrap=sys_mmap","-o",EXTRA/"ownership",source,*objects])
run(["qemu-aarch64","-cpu","cortex-a53",EXTRA/"ownership"])
print("CONTRACT CONTROLS COMPLETED",flush=True)
