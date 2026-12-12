"""Independent clock, cleanup, CLI-error and oracle controls for M3 candidate 2."""
import json
from pathlib import Path
import re
import shlex
import subprocess
import tempfile

ROOT=Path(__file__).resolve().parents[1]
SHA="d20f00ff9004a04062a77e77e479ea584bfe189f"
WORK=Path(re.search(r"M03R2_WORKSPACE=(.*)",(ROOT/"reviews/m03r2-candidate-evidence.txt").read_text()).group(1))
TREE=WORK/"checkout"
assert subprocess.check_output(["git","rev-parse","HEAD"],cwd=TREE).decode().strip()==SHA
EXTRA=Path(tempfile.mkdtemp(prefix="independent-probes-",dir=WORK))
OBJ=sorted((TREE/"build/obj").glob("*.o"))
LIB=[p for p in OBJ if p.name!="main.o"]
Q=["qemu-aarch64","-cpu","cortex-a53"]
MODELS=TREE/"build/test/models"
source=EXTRA/"clock_cleanup.c"
source.write_text(r'''
#define _GNU_SOURCE
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include "llm_api.h"
typedef struct {int64_t sec,nsec;} TS;
extern int64_t __real_sys_clock_gettime(uint64_t,TS*);
extern int64_t __real_sys_mmap(uint64_t,uint64_t,uint64_t,uint64_t,int64_t,uint64_t);
extern int64_t __real_sys_munmap(uint64_t,uint64_t);
extern int64_t __real_sys_write(uint64_t,const void*,uint64_t);
static int mode,calls,tracking,map_attempts,maps,unmaps,alloc_fail,write_fail,seed_override;
static int64_t seed_seconds;
static uint64_t ma,ml,ua,ul;
static int checks,fail,abis;static uint64_t out[4];static const double Z[8];
#define P(x) ((uint64_t)(uintptr_t)(x))
#define XA(...) ((const uint64_t[8]){__VA_ARGS__})
#define CHECK(x,...) do{checks++;if(!(x)){fail++;fprintf(stderr,"FAIL: ");fprintf(stderr,__VA_ARGS__);fputc('\n',stderr);}}while(0)
static void acall(const void*fn,const uint64_t*x){abi_violations=0;abi_call_regs(fn,x,Z,out);abis++;CHECK(!abi_violations,"ABI mask %llu",(unsigned long long)abi_violations);}
int64_t __wrap_sys_clock_gettime(uint64_t clk,TS *t){
    unsigned n=++calls;
    if(mode==2||(mode==3&&n==2)||mode==4)return -EIO;
    if((mode==5&&n==1)||(mode==6&&n==2)){t->sec=-999;t->nsec=999999999;return -EINVAL;}
    if(seed_override){t->sec=seed_seconds;t->nsec=123;return 0;}
    if(mode==0)return __real_sys_clock_gettime(clk,t);
    t->sec=n==1?10:12;t->nsec=n==1?900000000:100000000;
    if(mode==7){t->sec=10;t->nsec=0;}
    return 0;
}
int64_t __wrap_sys_mmap(uint64_t a,uint64_t len,uint64_t prot,uint64_t flags,int64_t fd,uint64_t off){
    if(tracking){map_attempts++;if(alloc_fail)return -ENOMEM;}
    int64_t r=__real_sys_mmap(a,len,prot,flags,fd,off);
    if(tracking&&r>=0){maps++;ma=(uint64_t)r;ml=len;}
    return r;
}
int64_t __wrap_sys_munmap(uint64_t a,uint64_t len){if(tracking){unmaps++;ua=a;ul=len;}return __real_sys_munmap(a,len);}
int64_t __wrap_sys_write(uint64_t fd,const void*b,uint64_t n){if(tracking&&write_fail&&fd==1)return -EPIPE;return __real_sys_write(fd,b,n);}
static LlmModel m;static LlmState s;static LlmTok t;static LlmSampler sp;
typedef struct{uint64_t status;int calls,attempts,maps,unmaps;uint64_t ma,ml,ua,ul;char text[512],err[512];} Run;
static void readfile(FILE*f,char*b,size_t n){fflush(f);rewind(f);size_t k=fread(b,1,n-1,f);b[k]=0;}
static Run generate(int md,int af,int wf,unsigned steps){
    Run r={0};FILE *fo=tmpfile(),*fe=tmpfile();int so=dup(1),se=dup(2);fflush(NULL);
    dup2(fileno(fo),1);dup2(fileno(fe),2);
    mode=md;alloc_fail=af;write_fail=wf;calls=map_attempts=maps=unmaps=0;ma=ml=ua=ul=0;llm_last_errno=0;
    tracking=1;acall((const void*)llm_generate,XA(P(&m),P(&s),P(&t),P(&sp),P("a"),steps));tracking=0;
    r.status=out[0];r.calls=calls;r.attempts=map_attempts;r.maps=maps;r.unmaps=unmaps;r.ma=ma;r.ml=ml;r.ua=ua;r.ul=ul;
    dup2(so,1);dup2(se,2);close(so);close(se);readfile(fo,r.text,sizeof r.text);readfile(fe,r.err,sizeof r.err);fclose(fo);fclose(fe);
    return r;
}
int main(int argc,char**argv){
    if(argc!=3)return 2;
    if(llm_model_open(argv[1],&m)||llm_state_alloc(&m,m.seq_len,&s)||llm_tok_load(argv[2],m.vocab_size,&t)||llm_sampler_init(&sp,m.vocab_size,0,0.9f,0,42))return 3;
    Run healthy=generate(0,0,0,2);
    CHECK(!healthy.status&&!strncmp(healthy.err,"achieved tok/s: ",16),"healthy rate");
    for(int md=1;md<=7;md++){
        Run r=generate(md,0,0,2);
        CHECK(!r.status&&!strcmp(r.text,healthy.text),"mode %d status/text",md);
        CHECK(r.maps==1&&r.unmaps==1&&r.attempts==1&&r.ma==r.ua&&r.ml==r.ul,"mode %d prompt arena ownership",md);
        int want_calls=(md==2||md==4||md==5)?1:2;
        CHECK(r.calls==want_calls,"mode %d calls %d expected %d",md,r.calls,want_calls);
        if(md>=2&&md<=6){char want[160];snprintf(want,sizeof want,"arm-llm: warning: cannot read the monotonic clock (errno=%d); tok/s not reported\n",md>=5?EINVAL:EIO);CHECK(!strcmp(r.err,want),"mode %d warning '%s'",md,r.err);}
        if(md==1)CHECK(!strcmp(r.err,"achieved tok/s: 0.833333\n"),"nanosecond borrow rate '%s'",r.err);
        if(md==7)CHECK(!r.err[0],"zero interval must not divide or report");
        printf("GEN_CONTROL mode=%d status=%llu clock_calls=%d maps=%d unmaps=%d stderr=%s",md,(unsigned long long)r.status,r.calls,r.maps,r.unmaps,r.err);
        if(!r.err[0])putchar('\n');
    }
    Run one=generate(4,0,0,1);CHECK(!one.status&&!one.err[0]&&one.maps==1&&one.unmaps==1,"one-step timing policy and cleanup");
    Run badwrite=generate(4,0,1,2);CHECK(badwrite.status==LLM_E_WRITE&&llm_last_errno==EPIPE&&badwrite.maps==1&&badwrite.unmaps==1,"stdout failure cleanup and errno");
    Run badalloc=generate(4,1,0,2);CHECK(badalloc.status==LLM_E_NOMEM&&llm_last_errno==ENOMEM&&badalloc.attempts==1&&badalloc.maps==0&&badalloc.unmaps==0,"prompt allocation failure");
    for(int i=0;i<20;i++){Run r=generate(i%2?2:3,0,0,2);CHECK(!r.status&&r.maps==1&&r.unmaps==1&&r.ma==r.ua&&r.ml==r.ul,"repeat arena %d",i);}
    seed_override=1;
    int64_t seconds[]={0,1,0x100000007ll,0x100000000ll,INT64_MAX};
    for(unsigned i=0;i<sizeof seconds/sizeof seconds[0];i++){
        seed_seconds=seconds[i];mode=1;calls=0;uint64_t seed=0x1234;
        acall((const void*)llm_clock_seed,XA(P(&seed)));uint64_t want=(uint32_t)seconds[i];if(!want)want=1;
        CHECK(out[0]==LLM_OK&&seed==want&&calls==1,"seed width case %u",i);
    }
    for(int md=2;md<=5;md+=3){mode=md;calls=0;llm_last_errno=0;uint64_t seed=0xfeedface;
        acall((const void*)llm_clock_seed,XA(P(&seed)));
        CHECK(out[0]==LLM_E_CLOCK&&seed==0xfeedface&&calls==1&&llm_last_errno==(uint64_t)(md==5?EINVAL:EIO),"failed seed mode %d",md);
    }
    tracking=0;llm_sampler_free(&sp);llm_tok_free(&t);llm_state_free(&s);llm_model_close(&m);
    printf("M03R2_INDEPENDENT_CHECKS passed=%d failed=%d abi_calls=%d\n",checks-fail,fail,abis);return fail?1:0;
}
''')

with (ROOT/"reviews/m03r2-probe-evidence.txt").open("w",buffering=1) as log:
    def note(s):
        print(s,file=log,flush=True)
        print(s,flush=True)
    def run(args,expected=0,timeout=120):
        note("COMMAND: "+" ".join(map(str,args)))
        p=subprocess.run(list(map(str,args)),cwd=TREE,capture_output=True,timeout=timeout)
        log.write(p.stdout.decode(errors="replace")+p.stderr.decode(errors="replace"))
        note(f"EXIT={p.returncode}")
        assert p.returncode==expected
        return p
    note(f"REVIEWED_COMMIT={SHA}\nM03R2_PROBES={EXTRA}")
    binary=EXTRA/"clock_cleanup"
    run(["aarch64-linux-gnu-gcc","-static","-O1","-mcpu=cortex-a53","-I",TREE/"tests/harness",source,TREE/"tests/harness/abi_probe.s",*LIB,
         "-Wl,--wrap=sys_clock_gettime,--wrap=sys_mmap,--wrap=sys_munmap,--wrap=sys_write","-o",binary])
    run([*Q,binary,MODELS/"valid_gqa_unshared.bin",MODELS/"tok_gqa50.bin"])

    # Development-only CLI variants: original production objects, wrapper added only
    # to the test link; original production executable is untouched.
    cli_source=EXTRA/"cli_clock.c"
    cli_source.write_text('typedef unsigned long U;typedef long I;extern I __real_sys_clock_gettime(U,void*);I __wrap_sys_clock_gettime(U c,void*t){return c==FAIL_CLOCK?-5:__real_sys_clock_gettime(c,t);}\n')
    cli_args=[str(MODELS/"valid_gqa_unshared.bin"),"-z",str(MODELS/"tok_gqa50.bin"),"-n","2","-t","0","-i","a"]
    healthy=run([*Q,TREE/"build/arm-llm",*cli_args,"-s","42"])
    for clk in (0,1):
        obj=EXTRA/f"cli_clock{clk}.o";variant=EXTRA/f"cli_clock{clk}"
        run(["aarch64-linux-gnu-gcc","-c","-O2","-ffreestanding","-fno-stack-protector","-mcpu=cortex-a53",f"-DFAIL_CLOCK={clk}",cli_source,"-o",obj])
        run(["aarch64-linux-gnu-ld","-static","-z","separate-code","-z","noexecstack","--wrap=sys_clock_gettime","-o",variant,*OBJ,obj])
        if clk==0:
            p=run([*Q,variant,*cli_args],expected=1)
            assert not p.stdout and p.stderr==b"arm-llm: error: cannot read the clock to choose a random seed (use -s to set one) (errno=5)\n"
            p=run([*Q,variant,*cli_args,"-s","42"])
            assert p.stdout==healthy.stdout and b"warning:" not in p.stderr
            note("PASS CLI: failed default seed is exit 1; explicit seed bypasses CLOCK_REALTIME")
        else:
            p=run([*Q,variant,*cli_args,"-s","42"])
            assert p.stdout==healthy.stdout and p.stderr==b"arm-llm: warning: cannot read the monotonic clock (errno=5); tok/s not reported\n"
            note("PASS CLI: failed timing preserves stdout/status and reports warning without rate")

    # Execute the actual current helper with substituted commands. Correct stdout
    # followed by a failure must be rejected, as must empty/partial output failures.
    prefix=(TREE/"tests/cli/run_cli_tests.sh").read_text().split("# --- --info:",1)[0]
    oracle_c=EXTRA/"bad_oracle.c"
    oracle_c.write_text('#define main pinned_main\n#include '+json.dumps(str(TREE/"build/ref/run.c"))+'\n#undef main\nint main(int argc,char**argv){int rc=pinned_main(argc,argv);return rc?rc:42;}\n')
    oracle=EXTRA/"oracle_exit42"
    run(["aarch64-linux-gnu-gcc","-static","-O2","-w","-mcpu=cortex-a53",oracle_c,"-lm","-o",oracle])
    model=MODELS/"valid_mqa_shared.bin";tok=MODELS/"tok_mqa20.bin"
    args=[model,"-z",tok,"-t","0","-n","2"]
    good=run([*Q,TREE/"build/test/run_ref_a64",*args])
    bad=run([*Q,oracle,*args],expected=42)
    assert good.stdout==bad.stdout
    refs=[("healthy",[*Q,TREE/"build/test/run_ref_a64"],1,0),
          ("exit42",[*Q,oracle],0,1),
          ("signal",["sh","-c",'"$@"; kill -TERM $$',"sh",*Q,TREE/"build/test/run_ref_a64"],0,1),
          ("timeout",["timeout","0.1","sh","-c","sleep 3"],0,1),
          ("empty",["sh","-c","echo simulated-failure >&2; exit 3"],0,1),
          ("partial",["sh","-c","printf partial; exit 4"],0,1)]
    for name,command,passes,fails in refs:
        script=EXTRA/f"oracle_{name}.sh"
        script.write_text(prefix+"\nMODEL="+shlex.quote(str(model))+"\nTOK="+shlex.quote(str(tok))+"\nREF_CMD=("+" ".join(shlex.quote(str(x)) for x in command)+")\n"+
                          'same_as_ref "independent oracle control" "-t|0|-n|2" "-t|0|-n|2"\n'+
                          'printf "HELPER_PASS=%s HELPER_FAIL=%s\\n" "$pass" "$fail"\n'+
                          f'[ "$pass" -eq {passes} ] && [ "$fail" -eq {fails} ]\n')
        run(["bash",script,TREE/"build/arm-llm",TREE/"reference/stories15M.bin",MODELS])
        note(f"PASS independent oracle {name}: passes={passes}, failures={fails}")
    note("M03R2 INDEPENDENT PROBES COMPLETED")
