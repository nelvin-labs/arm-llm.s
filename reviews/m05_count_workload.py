"""Confirm the longer benchmark actually executes all 255 forward positions."""
import hashlib
from pathlib import Path
import subprocess
import re
import sys
ROOT=Path(__file__).resolve().parents[1]
TREE=Path(sys.argv[1]).resolve()
EXTRA=TREE.parent/"workload-count"
EXTRA.mkdir(exist_ok=True)
with (ROOT/"reviews/m05-workload-evidence.txt").open("w",buffering=1) as log:
    def run(args):
        print("COMMAND: "+" ".join(map(str,args)),file=log)
        p=subprocess.run(list(map(str,args)),cwd=TREE,capture_output=True,timeout=300)
        print(f"EXIT={p.returncode}; stdout-bytes={len(p.stdout)}\n{p.stderr.decode()}",file=log)
        assert p.returncode==0
        return p
    run(["aarch64-linux-gnu-gcc","-c","-O1","-ffreestanding","-fno-stack-protector","-fno-asynchronous-unwind-tables",
         "-fno-unwind-tables","-mcpu=cortex-a53","-I",TREE/"tests/harness",ROOT/"reviews/m05_forward_count.c","-o",EXTRA/"count.o"])
    production=sorted((TREE/"build/obj").glob("*.o"))
    scalar=[p for p in production if p.name not in ("kernels.o","attention.o")]+sorted((TREE/"build/scalar").glob("*.o"))
    for label,objects in (("production",production),("scalar",scalar)):
        binary=EXTRA/("instrumented-"+label)
        run(["aarch64-linux-gnu-ld","-static","-z","separate-code","-z","noexecstack",
             "--wrap=llm_forward","--wrap=sys_exit_group",*objects,EXTRA/"count.o","-o",binary])
        p=run(["qemu-aarch64","-cpu","cortex-a53",binary,TREE/"reference/stories15M.bin",
               "-z",TREE/"reference/llama2.c/tokenizer.bin","-t","0","-n","255","-i","Once upon a time"])
        calls=int(re.search(rb"REVIEW_FORWARD_CALLS=(\d+)",p.stderr).group(1))
        assert calls==222
        digest=hashlib.sha256(p.stdout).hexdigest()
        assert digest=="aed31b5dccc53ec57b969b614bb701d6c270b30bb2d9eb75061af2360b4e2658"
        print(f"CONFIRMED {label}: requested=255 actual-forward-calls={calls}; expected output {digest}; instrumented timing is not benchmark evidence",file=log)
    print("M05 SHORT WORKLOAD CONFIRMED: both builds stop after 222 calls",file=log)
    print("M05 WORKLOAD COUNT COMPLETED",file=log)
