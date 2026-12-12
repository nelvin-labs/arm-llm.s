"""Dev-only benchmark argument boundary check, using UBSan bounds instrumentation."""
from pathlib import Path
import subprocess
import sys

ROOT=Path(__file__).resolve().parents[1]
TREE=Path(sys.argv[1]).resolve()
EXTRA=TREE.parent/"stream-probe"
EXTRA.mkdir(exist_ok=True)
with (ROOT/"reviews/m05-stream-evidence.txt").open("w",buffering=1) as log:
    args=["aarch64-linux-gnu-gcc","-static","-O1","-g","-mcpu=cortex-a53",
          "-fsanitize=undefined,bounds","-fno-sanitize-recover=all",
          TREE/"tests/bench/stream_read.c","-o",EXTRA/"stream_ubsan"]
    print("COMMAND: "+" ".join(map(str,args)),file=log)
    p=subprocess.run(list(map(str,args)),cwd=TREE,capture_output=True,timeout=120)
    print(f"EXIT={p.returncode}\n{p.stdout.decode()}{p.stderr.decode()}",file=log)
    assert p.returncode==0
    for mib,reps in ((1,1),(1,65)):
        args=["qemu-aarch64","-cpu","cortex-a53",EXTRA/"stream_ubsan",mib,reps]
        print("COMMAND: "+" ".join(map(str,args)),file=log)
        p=subprocess.run(list(map(str,args)),cwd=TREE,capture_output=True,timeout=60)
        print(f"EXIT={p.returncode}\n{p.stdout.decode()}{p.stderr.decode()}",file=log)
        if reps==1: assert p.returncode==0
        else: assert p.returncode!=0 and b"out of bounds" in p.stderr
    print("M05 STREAM BOUNDARY PROBE COMPLETED",file=log)
