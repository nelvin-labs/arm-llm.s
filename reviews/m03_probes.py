"""Independent M3 boundary, syscall-fault and reference-gate probes; no source edits."""
from pathlib import Path
import re
import shlex
import struct
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SHA = "1a306b513556be181e9fd3973404c178abb8d65c"
WORK = Path(re.search(r"M03_WORKSPACE=(.*)", (ROOT / "reviews/m03-candidate-evidence.txt").read_text()).group(1))
TREE = WORK / "checkout"
assert subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=TREE).decode().strip() == SHA
EXTRA = Path(tempfile.mkdtemp(prefix="probes-", dir=WORK))
OBJ = [p for p in sorted((TREE / "build/obj").glob("*.o")) if p.name != "main.o"]

def tok(path, maxlen, entries):
    path.write_bytes(struct.pack("<i", maxlen) + b"".join(struct.pack("<fi", 0.0, len(t)) + t for t in entries))

tok(EXTRA / "min.bin", 1, [b"", b" ", b"a"])
tok(EXTRA / "max.bin", 65535, [b" ", b"x" * 65535, b"y" * 65535])
source = EXTRA / "probe.c"
source.write_text(r'''
#define _GNU_SOURCE
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>
#include "llm_api.h"
#include "runc_ref.h"
extern uint64_t llm_generate(const LlmModel*,LlmState*,LlmTok*,LlmSampler*,const char*,uint64_t);
extern int64_t __real_sys_clock_gettime(int64_t,void*);
static int fail,checks;static unsigned abi;static uint64_t out[4];static const double z[8];
#define P(a) ((uint64_t)(uintptr_t)(a))
#define XA(...) ((const uint64_t[8]){__VA_ARGS__})
#define CHECK(c,...) do{checks++;if(!(c)){fail++;fprintf(stderr,"FAIL: ");fprintf(stderr,__VA_ARGS__);fputc('\n',stderr);}}while(0)
static void call(const void *fn,const uint64_t *x,const double *d){abi_violations=0;abi_call_regs(fn,x,d,out);abi++;CHECK(!abi_violations,"AAPCS64 mask %llu",(unsigned long long)abi_violations);}
static int clock_mode,clock_calls;
int64_t __wrap_sys_clock_gettime(int64_t clk,void *v){
    clock_calls++;
    if(clock_mode==3||(clock_mode==1&&clock_calls==1)||(clock_mode==2&&clock_calls==2)){
        /* Failed-syscall output is not valid. Poison it with a controlled value to
         * demonstrate consumption without exposing arbitrary stack contents. */
        struct timespec *t=v;t->tv_sec=100+clock_calls;t->tv_nsec=0;
        return -5;
    }
    return __real_sys_clock_gettime(clk,v);
}
static uint64_t rs=0x123456789abcdefull;
static uint64_t rnd(void){rs^=rs<<13;rs^=rs>>7;rs^=rs<<17;return rs;}
typedef struct{float p;uint32_t id;} PI;
static int cmp(const void *a,const void *b){const PI*x=a,*y=b;if(x->p>y->p)return -1;if(x->p<y->p)return 1;return(x->id>y->id)-(x->id<y->id);}
static unsigned pick(const float*p,unsigned n,unsigned k,float top,float coin,int cutoff){
    PI b[32];unsigned count=0;float cut=(1-top)/(float)(n-1);
    for(unsigned i=0;i<n;i++)if(!cutoff||p[i]>=cut)b[count++]=(PI){p[i],i};
    if(!count){unsigned a=0;for(unsigned i=1;i<n;i++)if(p[i]>p[a])a=i;return a;}
    qsort(b,count,sizeof b[0],cmp);if(k&&count>k)count=k;
    float cum=0;unsigned last=count-1;
    for(unsigned i=0;i<count;i++){cum+=b[i].p;if(top>0&&top<1&&cum>top){last=i;break;}}
    float r=coin*cum,cdf=0;for(unsigned i=0;i<=last;i++){cdf+=b[i].p;if(r<cdf)return b[i].id;}
    return b[last].id;
}
static void sampler(void){
    for(int c=0;c<2500;c++){
        unsigned n=2+rnd()%30,k=1+rnd()%(n-1);float p[32],sum=0;PI scratch[32];
        for(unsigned i=0;i<n;i++){p[i]=(float)(1+rnd()%8);sum+=p[i];}
        for(unsigned i=0;i<n;i++)p[i]/=sum;
        float top=(float[]){0.1f,0.5f,0.9f}[c%3],coin=(float)(rnd()>>40)*0x1p-24f;
        CHECK(llm_sample_topp(p,n,top,scratch,coin)==pick(p,n,0,top,coin,1),"deterministic tied top-p case %d",c);
        CHECK(llm_sample_topk(p,n,k,top,scratch,coin)==pick(p,n,k,top,coin,0),"top-k case %d",c);
    }
    float p[3]={NAN,0.4f,0.6f};PI scratch[3];
    CHECK(llm_argmax(p,3)==(uint64_t)ref_argmax(p,3),"NaN-first argmax");
    CHECK(llm_sample_mult(p,3,0.5f)==(uint64_t)ref_sample_mult(p,3,0.5f),"NaN-cdf multinomial");
    CHECK(llm_sample_topp(p,3,0.9f,scratch,0.5f)==pick(p,3,0,0.9f,0.5f,1),"NaN candidate excluded");
    unsigned long long ref=UINT64_MAX;uint64_t a=UINT64_MAX;
    call((const void*)llm_rng_u32,XA(P(&a)),z);
    CHECK(out[0]==ref_random_u32(&ref),"ABI-checked u32 RNG");
    for(unsigned i=0;i<10000;i++)CHECK(llm_rng_u32(&a)==ref_random_u32(&ref),"64-bit seed RNG %u",i);
}
static void decimal(void){
    unsigned bad=0;
    for(unsigned i=0;i<30000;i++){
        char digits[40],s[80];uint64_t m=rnd()%1000000000000000ull;unsigned f=rnd()%23;
        snprintf(digits,sizeof digits,"%llu",(unsigned long long)m);size_t n=strlen(digits);
        if(!f)snprintf(s,sizeof s,"000%s",digits);
        else if(f<n)snprintf(s,sizeof s,"%.*s.%s",(int)(n-f),digits,digits+n-f);
        else{unsigned pad=f-(unsigned)n;snprintf(s,sizeof s,"0.%0*d%s",(int)pad+1,0,digits);/* drop one padding zero */memmove(s+2,s+3,strlen(s+3)+1);}
        float got=-1,want=(float)strtod(s,NULL);uint64_t st=llm_parse_f32(s,&got);
        if(st||memcmp(&got,&want,4))bad++;
    }
    CHECK(!bad,"decimal mismatches %u",bad);printf("DECIMAL_CASES=30000 mismatches=%u\n",bad);
}
static void guarded(const char*path,unsigned maxlen){
    LlmTok t;call((const void*)llm_tok_load,XA(P(path),3,P(&t)),z);CHECK(out[0]==0,"load boundary tokenizer");if(out[0])return;
    size_t bytes=2*maxlen+8,page=(size_t)sysconf(_SC_PAGESIZE),span=(bytes+page-1)&~(page-1);
    char *region=mmap(NULL,span+2*page,PROT_NONE,MAP_PRIVATE|MAP_ANONYMOUS,-1,0);
    CHECK(region!=MAP_FAILED,"guard mmap");if(region==MAP_FAILED)return;
    CHECK(mprotect(region+page,span,PROT_READ|PROT_WRITE)==0,"guard mprotect");
    uint8_t *old=t.buf;t.buf=(uint8_t*)region+page+span-bytes;memset(t.buf,0xa5,bytes);
    const char *prompts[]={""," ","a","\x80\x80\x80\x80","\xf0\x9f\x90\xb1"};
    for(unsigned c=0;c<5;c++)for(unsigned bos=0;bos<2;bos++)for(unsigned eos=0;eos<2;eos++){
        uint32_t tokens[16];for(unsigned i=0;i<16;i++)tokens[i]=0xfeedface;uint64_t n=0;
        size_t cap=strlen(prompts[c])+3;
        call((const void*)llm_tok_encode,XA(P(&t),P(prompts[c]),bos,eos,P(tokens),P(&n)),z);
        CHECK(out[0]==LLM_OK||out[0]==LLM_E_TOKEN,"boundary encode status %llu",(unsigned long long)out[0]);
        CHECK(n<=cap&&tokens[cap]==0xfeedface,"token capacity exceeded");
        for(size_t i=2*maxlen+4;i<bytes;i++)CHECK(t.buf[i]==0xa5,"scratch tail overwritten at %zu",i);
    }
    t.buf=old;munmap(region,span+2*page);call((const void*)llm_tok_free,XA(P(&t)),z);
    printf("GUARDED_TOKENIZER maxlen=%u cases=20\n",maxlen);
}
int main(int argc,char**argv){
    if(argc<2)return 2;
    if(!strcmp(argv[1],"checks")){
        guarded(argv[2],1);guarded(argv[3],65535);sampler();decimal();
        printf("M03_EXTRA_CHECKS passed=%d failed=%d abi_calls=%u\n",checks-fail,fail,abi);return fail?1:0;
    }
    clock_mode=atoi(argv[1]);LlmModel m;LlmState s;LlmTok t;LlmSampler sampler;
    if(llm_model_open(argv[2],&m)||llm_state_alloc(&m,m.seq_len,&s)||llm_tok_load(argv[3],m.vocab_size,&t)||llm_sampler_init(&sampler,m.vocab_size,0,0.9f,0,42))return 3;
    call((const void*)llm_generate,XA(P(&m),P(&s),P(&t),P(&sampler),P("a"),2),z);
    fprintf(stderr,"CLOCK_FAULT mode=%d calls=%d generate_status=%llu abi_failures=%d\n",clock_mode,clock_calls,(unsigned long long)out[0],fail);
    llm_sampler_free(&sampler);llm_tok_free(&t);llm_state_free(&s);llm_model_close(&m);
    return fail?1:0;
}
''')
with (ROOT / "reviews/m03-probe-evidence.txt").open("w", buffering=1) as log:
    def note(s):
        print(s, file=log, flush=True)
        print(s, flush=True)

    def run(args, timeout=180, expected=0):
        note("COMMAND: " + " ".join(map(str,args)))
        p = subprocess.run(list(map(str,args)), cwd=TREE, capture_output=True, timeout=timeout)
        log.write(p.stdout.decode(errors="replace") + p.stderr.decode(errors="replace"))
        note(f"EXIT={p.returncode}")
        assert p.returncode == expected
        return p

    note(f"REVIEWED_COMMIT={SHA}\nM03_PROBES={EXTRA}")
    binary = EXTRA / "probe"
    run(["aarch64-linux-gnu-gcc","-static","-O1","-ffp-contract=off","-mcpu=cortex-a53","-I",TREE / "tests/harness",source,TREE / "tests/harness/abi_probe.s",TREE / "build/test/runc_ref.o",*OBJ,"-lm","-Wl,--wrap=sys_clock_gettime","-o",binary])
    run(["qemu-aarch64","-cpu","cortex-a53",binary,"checks",EXTRA / "min.bin",EXTRA / "max.bin"])
    for mode in range(4):
        p = run(["qemu-aarch64","-cpu","cortex-a53",binary,str(mode),TREE / "build/test/models/valid_gqa_unshared.bin",TREE / "build/test/models/tok_gqa50.bin"])
        assert f"CLOCK_FAULT mode={mode} calls=2 generate_status=0 abi_failures=0".encode() in p.stderr

    # Real pinned C reference, long prompt exceeding its complete 16-position context.
    p = run(["qemu-aarch64","-cpu","cortex-a53",TREE / "build/test/run_ref_a64",TREE / "build/test/models/valid_gqa_unshared.bin","-z",TREE / "build/test/models/tok_gqa50.bin","-t","0","-n","16","-i","a " * 100])
    note(f"LONG_PROMPT_REFERENCE_EXIT=0; STDOUT_BYTES={len(p.stdout)}")

    # Independent negative control: real reference output, but a nonzero oracle status.
    bindir = EXTRA / "oracle-control"
    (bindir / "test").mkdir(parents=True)
    (bindir / "arm-llm").symlink_to(TREE / "build/arm-llm")
    wrapper = bindir / "test/run_ref_a64"
    wrapper.write_text("#!/bin/sh\n" + shlex.quote(str(TREE / "build/test/run_ref_a64")) + ' "$@"\nrc=$?\nif [ "$rc" -ne 0 ]; then exit "$rc"; fi\nexit 42\n')
    # QEMU expects an AArch64 ELF, so use a compiled wrapper rather than a shell script.
    wrapper_c = EXTRA / "bad_oracle.c"
    wrapper_c.write_text('#include <unistd.h>\n#include <sys/wait.h>\nint main(int argc,char **argv){(void)argc;pid_t p=fork();if(!p){argv[0]='+repr(str(TREE / "build/test/run_ref_a64")).replace("'",'"')+';execv(argv[0],argv);_exit(127);}int s;if(waitpid(p,&s,0)<0)return 127;return WIFEXITED(s)&&WEXITSTATUS(s)==0?42:127;}\n')
    run(["aarch64-linux-gnu-gcc","-static","-O1","-mcpu=cortex-a53",wrapper_c,"-o",wrapper])
    run(["bash",TREE / "tests/cli/run_cli_tests.sh",bindir / "arm-llm",TREE / "reference/stories15M.bin",TREE / "build/test/models"],timeout=900)
    note("ORACLE_FAILURE_CONTROL: CLI suite accepted reference exit 42")
    note("M03 ADDITIONAL PROBES COMPLETED")
