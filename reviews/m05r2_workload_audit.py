"""Directly count reference, production, scalar and archived-variant forward calls.
Only QEMU functional results; no native timings are taken or inferred.
"""
import csv
import hashlib
from pathlib import Path
import re
import subprocess
import sys
ROOT=Path(__file__).resolve().parents[1]
TREE=Path(sys.argv[1]).resolve()
assert subprocess.check_output(["git","rev-parse","HEAD"],cwd=TREE).decode().strip()=="ad7f69ecc5af07baf45ac35b2c937fd5f99eced9"
EXTRA=TREE.parent/"workload-audit"
EXTRA.mkdir(exist_ok=True)
PROMPT="Lily and Tom went to the big forest"
with (ROOT/"reviews/m05r2-workload-evidence.txt").open("w",buffering=1) as log:
    def run(args,timeout=300):
        print("COMMAND: "+" ".join(map(str,args)),file=log)
        p=subprocess.run(list(map(str,args)),cwd=TREE,capture_output=True,timeout=timeout)
        print(f"EXIT={p.returncode}; stdout-bytes={len(p.stdout)}\n{p.stderr.decode()}",file=log)
        assert p.returncode==0
        return p
    # Build scripts operate in private scratch trees; archive never enters production.
    run(["bash","tools/build_variant.sh","bench/m5/variants/attention_neon.s","attention",EXTRA/"archived-attention"])
    att_hash=hashlib.sha256((EXTRA/"archived-attention").read_bytes()).hexdigest()
    assert att_hash.startswith("8ce3a46dd7f312c5")
    print("ARCHIVED_ATTENTION_SHA256="+att_hash,file=log)
    counts=run(["bash","tools/count_positions.sh","255","Once upon a time",PROMPT])
    print(counts.stdout.decode(),file=log)
    assert b"calls=222" in counts.stdout and b"calls=255" in counts.stdout
    common=[TREE/"reference/stories15M.bin","-z",TREE/"reference/llama2.c/tokenizer.bin","-t","0","-n","255","-i",PROMPT]
    ref=run(["qemu-aarch64","-cpu","cortex-a53",TREE/"build/ref/run_count_a64",*common])
    assert b"forward calls: 255" in ref.stderr
    expected=hashlib.sha256(ref.stdout).hexdigest()
    print("SUCCESSFUL_REFERENCE_SHA256="+expected,file=log)
    run(["aarch64-linux-gnu-gcc","-c","-O1","-ffreestanding","-fno-stack-protector","-fno-asynchronous-unwind-tables",
         "-fno-unwind-tables","-mcpu=cortex-a53","-I",TREE/"tests/harness",ROOT/"reviews/m05_forward_count.c","-o",EXTRA/"count.o"])
    modules="sys io str arith arena mapfile model state mathf kernels attention rope forward tokenizer sampler generate signal main".split()
    objects=[TREE/"build/obj"/(m+".o") for m in modules]
    assert all(p.is_file() for p in objects)
    for module in ("kernels","attention"):
        run(["aarch64-linux-gnu-as","-mcpu=cortex-a53","-I",TREE/"src/asm/include",
             "--defsym","MM_ACC=2","--defsym","MM_UNROLL=2","--defsym","MM_ROWS=1","--defsym","MM_PF=0",
             TREE/f"tests/oracle/{module}_scalar.s","-o",EXTRA/("scalar-"+module+".o")])
    run(["aarch64-linux-gnu-as","-mcpu=cortex-a53","-I",TREE/"src/asm/include",
         "--defsym","MM_ACC=2","--defsym","MM_UNROLL=2","--defsym","MM_ROWS=1","--defsym","MM_PF=0",
         TREE/"bench/m5/variants/attention_neon.s","-o",EXTRA/"archived-attention.o"])
    for label in ("production","scalar","archived-attention"):
        chosen=list(objects)
        if label=="scalar":
            for module in ("kernels","attention"): chosen[modules.index(module)]=EXTRA/("scalar-"+module+".o")
        if label=="archived-attention": chosen[modules.index("attention")]=EXTRA/"archived-attention.o"
        binary=EXTRA/("counted-"+label)
        run(["aarch64-linux-gnu-ld","-static","-z","separate-code","-z","noexecstack",
             "--wrap=llm_forward","--wrap=sys_exit_group",*chosen,EXTRA/"count.o","-o",binary])
        p=run(["qemu-aarch64","-cpu","cortex-a53",binary,*common])
        count=int(re.search(rb"REVIEW_FORWARD_CALLS=(\d+)",p.stderr).group(1))
        digest=hashlib.sha256(p.stdout).hexdigest()
        assert count==255 and digest==expected
        print(f"DIRECT_ENGINE_COUNT {label}: calls={count}, stdout-sha256={digest}",file=log)
    for name in ("rerun-att-full255.csv","rerun-final-full255.csv"):
        rows=list(csv.DictReader((TREE/"bench/m5"/name).open(newline="")))
        assert len(rows)==20 and all(row["stdout_sha256"]==expected for row in rows)
    print("PASS every recorded new Pi output matches the independently successful reference; all three engine builds directly execute 255 calls",file=log)
    print("M05R2 WORKLOAD AUDIT COMPLETED",file=log)
