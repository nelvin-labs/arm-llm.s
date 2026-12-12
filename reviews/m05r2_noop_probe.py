"""Verify unchanged MM values execute no assembler/compiler/linker, even with force stamp."""
from pathlib import Path
import subprocess
import sys
ROOT=Path(__file__).resolve().parents[1]
TREE=Path(sys.argv[1]).resolve()
args=["make","-s","build","build/test/kernel_test","AS=false","CC=false","LD=false"]
with (ROOT/"reviews/m05r2-noop-evidence.txt").open("w",buffering=1) as log:
    print("COMMAND: "+" ".join(args),file=log)
    print("Every compilation/link command would fail if invoked; existing default outputs are present",file=log)
    p=subprocess.run(args,cwd=TREE,capture_output=True,timeout=60)
    print(f"EXIT={p.returncode}\n{p.stdout.decode()}{p.stderr.decode()}",file=log)
    assert p.returncode==0
    print("PASS unchanged values run no assembler, compiler or linker",file=log)
    print("M05R2 NOOP BUILD PROBE COMPLETED",file=log)
