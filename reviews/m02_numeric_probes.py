"""Offline numerical boundary and tolerance-policy probes, exact candidate objects."""
from pathlib import Path
import re
import subprocess
import tempfile

ROOT=Path(__file__).resolve().parents[1]
WORK=Path(re.search(r"M02_WORKSPACE=(.*)",(ROOT/"reviews/m02-candidate-evidence.txt").read_text()).group(1))
TREE=WORK/"checkout"
EXTRA=Path(tempfile.mkdtemp(prefix="numeric-probes-",dir=WORK))
print(f"REVIEWED_COMMIT=3d4ef84475abbd17cf62bf407b13d2d33849cf99\nNUMERIC_PROBES={EXTRA}",flush=True)


def run(argv,expected=0,timeout=240):
    print("COMMAND: "+" ".join(map(str,argv)),flush=True)
    p=subprocess.run(list(map(str,argv)),cwd=TREE,capture_output=True,timeout=timeout)
    print(p.stdout.decode()+p.stderr.decode(),end="",flush=True)
    print(f"EXIT={p.returncode}",flush=True)
    assert p.returncode==expected
    return p


source=EXTRA/"probe.c"
source.write_text(r'''
#define main original_kernel_main
#include "kernel_test.c"
#undef main
int main(void) {
    float a=NAN, r=1; double d=1; Err e={0};
    err_acc(&e,&a,&r,&d,1);
    printf("nan_candidate_err_ok=%d e_asm=%g e_ref=%g\n",err_ok(e),e.e_asm,e.e_ref);
    a=100;r=100;d=0; memset(&e,0,sizeof e);err_acc(&e,&a,&r,&d,1);
    a=10;r=0;err_acc(&e,&a,&r,&d,1);
    printf("bad_later_position_aggregate_err_ok=%d\n",err_ok(e));
    int differences=0,first_hs=0,first_j=0; float first_p=0,first_ref=0;
    for(int hs=2;hs<=2048;hs+=2) for(int j=0;j<hs/2;j++) {
        float exponent=(float)(2*j)/(float)hs;
        float got=(float)llm_exp((double)exponent*9.2103403719761827360719658187375);
        float want=powf(10000.0f,exponent);
        if(memcmp(&got,&want,4)!=0) {
            differences++;
            if(!first_hs){first_hs=hs;first_j=j;first_p=got;first_ref=want;}
        }
    }
    printf("rope_power_search: head_sizes=2..2048 differences=%d first_hs=%d j=%d asm_p=%a ref_p=%a\n",
           differences,first_hs,first_j,first_p,first_ref);
    if(first_hs) {
        float fa=1.0f/first_p,fr=1.0f/first_ref;
        uint64_t worst=0;int wp=0;float wa=0,wr=0;
        for(int pos=0;pos<65536;pos++) {
            double s,c;float angle=(float)pos*fa;llm_sincos(angle,&s,&c);
            float actual=(float)s,reference=sinf((float)pos*fr);
            uint64_t u=ulpf(actual,reference);
            if(u>worst){worst=u;wp=pos;wa=actual;wr=reference;}
        }
        printf("rope_first_difference: hs=%d j=%d max_sin_ulp=%llu pos=%d asm=%a ref=%a\n",
               first_hs,first_j,(unsigned long long)worst,wp,wa,wr);
    }
    puts("NUMERIC POLICY/POWER SEARCH COMPLETED");return 0;
}
''')
objects=sorted((TREE/"build/obj").glob("*.o"))
objects=[p for p in objects if p.name!="main.o"]
binary=EXTRA/"probe"
run(["aarch64-linux-gnu-gcc","-static","-O1","-ffp-contract=off","-mcpu=cortex-a53",
     "-I",TREE/"tests/harness",source,TREE/"tests/harness/abi_probe.s",TREE/"build/test/runc_ref.o",*objects,"-lm","-o",binary])
run(["qemu-aarch64","-cpu","cortex-a53",binary])

# Strengthen only a temporary test copy with per-position/per-layer tolerance checks.
original=(TREE/"tests/harness/kernel_test.c").read_text()
audit=original.replace("const int STEPS = g_quick ? 16 : MAXSTEPS;","const int STEPS = MAXSTEPS;")
pattern="        err_acc(&st->logits, A.logits, rl, D.logits, m.vocab_size);"
assert audit.count(pattern)==1
audit=audit.replace(pattern,r'''
        Err local_log={0};err_acc(&local_log,A.logits,rl,D.logits,m.vocab_size);
        CHECK(err_ok(local_log),"per-position logits tolerance failed at pos %llu",(unsigned long long)pos);
        for(uint64_t al=0;al<m.n_layers;al++) {
            size_t off=(al*A.ctx+pos)*m.kv_dim;Err ek={0},ev={0};
            err_acc(&ek,A.key_cache+off,ref_key_cache(ref)+off,D.kc+off,m.kv_dim);
            err_acc(&ev,A.value_cache+off,ref_value_cache(ref)+off,D.vc+off,m.kv_dim);
            CHECK(err_ok(ek)&&err_ok(ev),"per-layer KV tolerance failed at pos %llu layer %llu",(unsigned long long)pos,(unsigned long long)al);
        }
        Err local_att={0};
        for(uint64_t ah=0;ah<m.n_heads;ah++)
            err_acc(&local_att,A.att+ah*A.ctx,ref_att(ref)+ah*A.ctx,D.att+ah*A.ctx,pos+1);
        CHECK(err_ok(local_att),"per-position attention tolerance failed at pos %llu",(unsigned long long)pos);
''' + pattern)
audit_source=EXTRA/"kernel_per_position.c";audit_source.write_text(audit)
audit_binary=EXTRA/"kernel_per_position"
run(["aarch64-linux-gnu-gcc","-static","-O1","-ffp-contract=off","-mcpu=cortex-a53",
     "-I",TREE/"tests/harness",audit_source,TREE/"tests/harness/abi_probe.s",TREE/"build/test/runc_ref.o",*objects,"-lm","-o",audit_binary])
import os
print("COMMAND: KTEST_QUICK=1 temporary per-position audit (still 64 stories15M forward steps)",flush=True)
p=subprocess.run(["qemu-aarch64","-cpu","cortex-a53",str(audit_binary),str(TREE/"reference/stories15M.bin"),str(TREE/"build/test/models"),str(TREE/"reference/llama2.c/tokenizer.bin"),str(TREE/"tests/fixtures/reference/greedy_stdout.txt")],cwd=TREE,env=dict(os.environ,KTEST_QUICK="1"),capture_output=True,timeout=600)
print(p.stdout.decode()+p.stderr.decode(),end="",flush=True)
print(f"PER_POSITION_AUDIT_EXIT={p.returncode}",flush=True)
assert p.returncode == 0
print("M02 ADDITIONAL NUMERICAL PROBES COMPLETED",flush=True)
