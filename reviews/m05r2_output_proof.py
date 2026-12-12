"""Real-engine counterexample to inferring forward-call count from stdout bytes."""
from pathlib import Path
import re
import subprocess
import sys
ROOT=Path(__file__).resolve().parents[1]
TREE=Path(sys.argv[1]).resolve()
binary=TREE.parent/"workload-audit/counted-production"
assert binary.is_file(),"Run workload audit first"
with (ROOT/"reviews/m05r2-output-evidence.txt").open("w",buffering=1) as log:
    results=[]
    for steps in (1,2):
        args=["qemu-aarch64","-cpu","cortex-a53",binary,TREE/"reference/stories15M.bin",
              "-z",TREE/"reference/llama2.c/tokenizer.bin","-t","0","-n",str(steps),"-i","\x01"]
        print(f"COMMAND: qemu counted-production <model> -z <tokenizer> -t 0 -n {steps} -i byte-0x01",file=log)
        p=subprocess.run(list(map(str,args)),cwd=TREE,capture_output=True,timeout=60)
        assert p.returncode==0
        calls=int(re.search(rb"REVIEW_FORWARD_CALLS=(\d+)",p.stderr).group(1))
        results.append((p.stdout,calls))
        print(f"EXIT=0; steps={steps}; actual-calls={calls}; stdout={p.stdout!r}",file=log)
    assert results[0][0]==results[1][0]==b"\n" and results[0][1]==1 and results[1][1]==2
    print("VERIFIED: equal stdout does not imply equal engine forward-call count",file=log)
    # Stronger control: identical CLI arguments and valid sampler return values,
    # with production generation/decoding unchanged. These are dev-only binaries.
    extra=TREE.parent/"workload-audit"
    sample=extra/"sample-control.c"
    sample.write_text('#include "llm_api.h"\nstatic unsigned seen;\n'
        'uint64_t __wrap_llm_sample(LlmSampler *s,float *x) { (void)s;(void)x;'
        'return CONTROL && seen++==0 ? 4 : 1; }\n')
    modules="sys io str arith arena mapfile model state mathf kernels attention rope forward tokenizer sampler generate signal main".split()
    forced=[]
    for mode in (0,1):
        obj=extra/f"sample-{mode}.o"
        exe=extra/f"same-command-{mode}"
        subprocess.run(["aarch64-linux-gnu-gcc","-c","-O1","-ffreestanding","-fno-stack-protector",
            "-fno-asynchronous-unwind-tables","-fno-unwind-tables","-mcpu=cortex-a53","-I",str(TREE/"tests/harness"),
            f"-DCONTROL={mode}",str(sample),"-o",str(obj)],check=True,capture_output=True)
        subprocess.run(["aarch64-linux-gnu-ld","-static","-z","separate-code","-z","noexecstack",
            "--wrap=llm_forward","--wrap=sys_exit_group","--wrap=llm_sample",
            *map(str,[TREE/"build/obj"/(m+".o") for m in modules]),str(extra/"count.o"),str(obj),"-o",str(exe)],check=True,capture_output=True)
        args=["qemu-aarch64","-cpu","cortex-a53",str(exe),str(TREE/"reference/stories15M.bin"),
            "-z",str(TREE/"reference/llama2.c/tokenizer.bin"),"-t","0","-n","3","-i",""]
        p=subprocess.run(args,cwd=TREE,capture_output=True,timeout=60)
        assert p.returncode==0
        calls=int(re.search(rb"REVIEW_FORWARD_CALLS=(\d+)",p.stderr).group(1))
        forced.append((p.stdout,calls))
        print(f"SAME_COMMAND_CONTROL mode={mode}; max-steps=3; prompt=empty; valid-sampler-ids={'[1]' if mode==0 else '[4,1]'}; calls={calls}; stdout={p.stdout!r}",file=log)
    assert forced==[(b"\n",1),(b"\n",2)]
    print("VERIFIED: same prompt and step limit can also have equal stdout with different counts, using controlled valid token choices",file=log)
    print("M05R2 OUTPUT NONINJECTIVITY PROOF COMPLETED",file=log)
