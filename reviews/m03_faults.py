"""Additional tokenizer resource/errno checks using candidate fault wrappers."""
from pathlib import Path
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SHA = "1a306b513556be181e9fd3973404c178abb8d65c"
WORK = Path(re.search(r"M03_WORKSPACE=(.*)", (ROOT / "reviews/m03-candidate-evidence.txt").read_text()).group(1))
TREE = WORK / "checkout"
assert subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=TREE).decode().strip() == SHA
EXTRA = Path(tempfile.mkdtemp(prefix="token-faults-", dir=WORK))
source = EXTRA / "faults.c"
source.write_text(r'''
#define main committed_fault_main
#define sys_mmap inherited_sys_mmap
#include "fault_test.c"
#undef main
#undef sys_mmap
static int fail_anon;
int64_t sys_mmap(uint64_t a,uint64_t len,int64_t prot,int64_t flags,int64_t fd,int64_t off){
    if(fail_anon&&fd==-1){CHECK_SP_ALIGNED();mmap_calls++;return -ENOMEM;}
    return inherited_sys_mmap(a,len,prot,flags,fd,off);
}
static void failed_state(const LlmTok *t){
    LlmTok want={0};want.space_id=-1;
    CHECK(!memcmp(t,&want,sizeof want),"failed tokenizer not completely reset");
}
int main(int argc,char **argv){
    if(argc!=3)return 2;LlmTok t;char path[4096];
    reset();memset(&t,0x5a,sizeof t);
    CHECK(llm_tok_load("/nonexistent/m03-tokenizer",32000,&t)==LLM_E_OPEN,"open error");
    CHECK(close_calls==0&&mmap_calls==0,"no close/mmap on open error");failed_state(&t);
    reset();openat_eintr=2;fstat_eintr=2;
    CHECK(llm_tok_load(argv[1],32000,&t)==0,"EINTR success");
    CHECK(openat_calls==3&&fstat_calls==3&&close_calls==1,"retry/close counts");
    llm_tok_free(&t);CHECK(munmap_calls==2,"free mapping and arena");
    llm_tok_free(&t);CHECK(munmap_calls==2,"second free idempotent");
    reset();fstat_inject=-EIO;
    CHECK(llm_tok_load(argv[1],32000,&t)==LLM_E_FSTAT,"fstat status");
    CHECK(llm_last_errno==EIO&&close_calls==1&&mmap_calls==0,"fstat ownership and errno");failed_state(&t);
    reset();mmap_inject=-ENOMEM;
    CHECK(llm_tok_load(argv[1],32000,&t)==LLM_E_MMAP,"file mmap status");
    CHECK(llm_last_errno==ENOMEM&&close_calls==1&&munmap_calls==0,"file mmap cleanup");failed_state(&t);
    reset();fail_anon=1;
    CHECK(llm_tok_load(argv[1],32000,&t)==LLM_E_NOMEM,"arena mmap status");
    CHECK(llm_last_errno==ENOMEM&&close_calls==1&&mmap_calls==2&&munmap_calls==1,"arena failure unmaps file");failed_state(&t);
    fail_anon=0;
    const char *bad[]={"tok_nul.bin","tok_dup.bin","tok_trailing.bin"};
    const uint64_t codes[]={LLM_E_TOK_NUL,LLM_E_TOK_DUP,LLM_E_TRAILING};
    for(unsigned i=0;i<3;i++){
        snprintf(path,sizeof path,"%s/%s",argv[2],bad[i]);reset();
        CHECK(llm_tok_load(path,32000,&t)==codes[i],"parse failure %s",bad[i]);
        CHECK(close_calls==1&&munmap_calls==2,"parse failure frees both mappings");failed_state(&t);
        llm_tok_free(&t);CHECK(munmap_calls==2,"free after parse failure idempotent");
    }
    CHECK(misaligned_calls==0,"syscall stack alignment");
    printf("M03_TOKENIZER_FAULTS passed=%d failed=%d\n",g_pass,g_fail);return g_fail?1:0;
}
''')
objects = [p for p in sorted((TREE / "build/obj").glob("*.o")) if p.name not in ("main.o", "sys.o")]
with (ROOT / "reviews/m03-tokenizer-fault-evidence.txt").open("w", buffering=1) as log:
    def note(s):
        print(s, file=log, flush=True)
        print(s, flush=True)
    note(f"REVIEWED_COMMIT={SHA}\nM03_TOKEN_FAULTS={EXTRA}")
    for args in (["aarch64-linux-gnu-gcc","-static","-O1","-g","-mcpu=cortex-a53","-I",TREE / "tests/harness",source,TREE / "tests/harness/misalign.s",*objects,"-o",EXTRA / "faults"],
                 ["qemu-aarch64","-cpu","cortex-a53",EXTRA / "faults",TREE / "reference/llama2.c/tokenizer.bin",TREE / "build/test/models"]):
        note("COMMAND: " + " ".join(map(str,args)))
        p = subprocess.run(list(map(str,args)), cwd=TREE, stdout=log, stderr=subprocess.STDOUT, timeout=180)
        note(f"EXIT={p.returncode}")
        assert p.returncode==0
    note("M03 TOKENIZER FAULT CHECKS COMPLETED")
