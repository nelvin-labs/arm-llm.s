"""Independent comparator and sampled RoPE boundary checks for candidate 2."""
from pathlib import Path
import os
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SHA = "cbbc95bda3906d2b06cc3a3ff0cbc56bb8e1e709"
WORK = Path(re.search(r"M02R2_WORKSPACE=(.*)", (ROOT / "reviews/m02r2-candidate-evidence.txt").read_text()).group(1))
TREE = WORK / "checkout"
assert subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=TREE).decode().strip() == SHA
EXTRA = Path(tempfile.mkdtemp(prefix="probes-", dir=WORK))
LOG = ROOT / "reviews/m02r2-probe-evidence.txt"
OBJECTS = [p for p in sorted((TREE / "build/obj").glob("*.o")) if p.name != "main.o"]

with LOG.open("w", buffering=1) as log:
    def note(s):
        print(s, file=log, flush=True)
        print(s, flush=True)

    def run(args, timeout=600, env=None):
        note("COMMAND: " + " ".join(map(str, args)))
        p = subprocess.run(list(map(str, args)), cwd=TREE, stdout=log,
                           stderr=subprocess.STDOUT, timeout=timeout, env=env)
        note(f"EXIT={p.returncode}")
        assert p.returncode == 0

    def compile(source, binary):
        run(["aarch64-linux-gnu-gcc", "-static", "-O1", "-ffp-contract=off", "-mcpu=cortex-a53",
             "-I", TREE / "tests/harness", source, TREE / "tests/harness/abi_probe.s",
             TREE / "build/test/runc_ref.o", *OBJECTS, "-lm", "-o", binary])

    note(f"REVIEWED_COMMIT={SHA}\nM02R2_PROBES={EXTRA}")
    source = EXTRA / "probe.c"
    source.write_text(r'''
#define main committed_kernel_main
#include "kernel_test.c"
#undef main

static void comparator_boundaries(void) {
    float one=1, zero=0;
    double d1=1, d0=0;
    float specials[]={NAN,INFINITY,-INFINITY};
    for(unsigned i=0;i<3;i++) {
        double bad=specials[i];
        CHECK(!local_ok(&specials[i],&one,&d1,1,NULL,NULL),"nonfinite assembly side %u",i);
        CHECK(!local_ok(&one,&specials[i],&d1,1,NULL,NULL),"nonfinite reference side %u",i);
        CHECK(!local_ok(&one,&one,&bad,1,NULL,NULL),"nonfinite double side %u",i);
    }
    CHECK(!local_ok(&specials[0],&specials[0],&d1,1,NULL,NULL),"matching NaNs must fail");
    CHECK(local_ok(&zero,&zero,&d0,1,NULL,NULL),"exact zero must pass");
    float tiny=0x1p-149f;
    CHECK(!local_ok(&tiny,&zero,&d0,1,NULL,NULL),"zero-oracle floor must be zero");
    float edge=1.0f+0x1p-16f, over=nextafterf(edge,INFINITY);
    CHECK(local_ok(&edge,&one,&d1,1,NULL,NULL),"at fixed floor");
    CHECK(!local_ok(&over,&one,&d1,1,NULL,NULL),"one float step beyond fixed floor");
    printf("FLOOR_BOUNDARY accepted_error=%g rejected_error=%g\n",(double)edge-1,(double)over-1);
    float hundred=100,ten=10; Err agg={0}; RelMax rel={0};
    CHECK(local_ok(&hundred,&hundred,&d0,1,&agg,&rel),"reference budget control");
    CHECK(!local_ok(&ten,&zero,&d0,1,&agg,&rel),"aggregate must not mask next row");
    CHECK(err_ok(agg),"pooled control would pass");
}

static void sampled_rope(uint64_t hs,uint64_t ctx) {
    LlmModel m; LlmState s;
    if(!rope_state(hs,ctx,&m,&s)){CHECK(0,"allocate hs %llu ctx %llu",(unsigned long long)hs,(unsigned long long)ctx);return;}
    acall("llm_rope_tables",(const void *)llm_rope_tables,XA(P(&m),P(&s)),NOD);
    uint64_t half=hs/2,values=0,bad_acc=0,bad_comp=0,nonfinite=0;
    double maxacc=0,maxcomp=0,max_ar=0,max_cr=0;
    uint64_t positions[84]={0,1,2,3,15,31,63,111,255,511,1023,4095,28620,32767,65535,ctx/2,ctx-2,ctx-1};
    for(int k=18;k<84;k++)positions[k]=rnd()%ctx;
    for(uint64_t j=0;j<half;j++) {
        long double theta=powl(10000.0L,-(long double)(2*j)/(long double)hs);
        float freq=1.0f/powf(10000.0f,(float)(2*j)/(float)hs);
        for(int k=0;k<84;k++) {
            uint64_t pos=positions[k]; if(pos>=ctx)continue;
            long double angle=(long double)pos*theta, rc=cosl(angle),rsn=sinl(angle);
            float tc=s.rope_cos[pos*half+j],ts=s.rope_sin[pos*half+j];
            float val=(float)pos*freq,fc=cosf(val),fs=sinf(val);
            values+=2;
            if(!isfinite(theta)||!isfinite(angle)||!isfinite(rc)||!isfinite(rsn)||!isfinite(tc)||!isfinite(ts)||!isfinite(fc)||!isfinite(fs)) {nonfinite++;continue;}
            double ae=(double)fmaxl(fabsl((long double)tc-rc),fabsl((long double)ts-rsn));
            double ce=fmax(fabs((double)tc-fc),fabs((double)ts-fs));
            double ab=0x1p-25+(double)angle*0x1p-45,cb=12*0x1p-24*(double)angle+0x1p-22;
            bad_acc+=ae>ab;bad_comp+=ce>cb;
            if(ae>maxacc)maxacc=ae;if(ce>maxcomp)maxcomp=ce;
            if(ae/ab>max_ar)max_ar=ae/ab;if(ce/cb>max_cr)max_cr=ce/cb;
        }
    }
    CHECK(nonfinite==0&&bad_acc==0&&bad_comp==0,"sampled rope hs %llu ctx %llu: finite %llu acc %llu compat %llu",(unsigned long long)hs,(unsigned long long)ctx,(unsigned long long)nonfinite,(unsigned long long)bad_acc,(unsigned long long)bad_comp);
    printf("SAMPLED_ROPE hs=%llu ctx=%llu values=%llu acc_max=%.9g acc_bound_ratio=%.9g compat_max=%.9g compat_bound_ratio=%.9g state_bytes=%llu\n",(unsigned long long)hs,(unsigned long long)ctx,(unsigned long long)values,maxacc,max_ar,maxcomp,max_cr,(unsigned long long)s.total_bytes);
    llm_state_free(&s);
}
int main(void) {
    printf("LDBL_MANT_DIG=%d LDBL_MAX_EXP=%d\n",LDBL_MANT_DIG,LDBL_MAX_EXP);
    CHECK(LDBL_MANT_DIG==113&&LDBL_MAX_EXP==16384,"binary128 oracle required");
    test_comparators();comparator_boundaries();
    sampled_rope(6,1u<<20);sampled_rope(14,65537);sampled_rope(254,16385);sampled_rope(46,1025);
    printf("ADVERSARIAL_PROBES pass=%d fail=%d abi_calls=%lu\n",g_pass,g_fail,g_abi);
    return g_fail?1:0;
}
''')
    binary = EXTRA / "probe"
    compile(source, binary)
    run(["qemu-aarch64", "-cpu", "cortex-a53", binary])

    # Preserve all candidate checks. Add diagnostics only, in a temporary test copy.
    text = (TREE / "tests/harness/kernel_test.c").read_text()
    text = text.replace("const int STEPS = g_quick ? 16 : MAXSTEPS;", "const int STEPS = MAXSTEPS;")
    pattern = "    return err_ok(e);\n}"
    assert text.count(pattern) == 1
    text = text.replace(pattern, r'''
    if (!e.nonfinite && e.e_asm > 2.0*e.e_ref + 1e-6*e.mx)
        printf("STRICT_OLD_FLOOR_FAIL asm_err=%.12g ref_err=%.12g max=%.12g ratio=%.9g current_limit=%.12g\n",e.e_asm,e.e_ref,e.mx,e.e_ref?e.e_asm/e.e_ref:INFINITY,2*e.e_ref+LOCAL_FLOOR*e.mx);
    return err_ok(e);
}''')
    source = EXTRA / "kernel_diagnostic.c"
    source.write_text(text)
    binary = EXTRA / "kernel_diagnostic"
    compile(source, binary)
    run(["qemu-aarch64", "-cpu", "cortex-a53", binary, TREE / "reference/stories15M.bin",
         TREE / "build/test/models", TREE / "reference/llama2.c/tokenizer.bin",
         TREE / "tests/fixtures/reference/greedy_stdout.txt"], env=dict(os.environ, KTEST_QUICK="1"))
    note("M02R2 ADDITIONAL PROBES COMPLETED")
