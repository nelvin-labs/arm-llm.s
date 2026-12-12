"""Exercise all 42 legal A/U/R configurations plus three prefetch configurations."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import subprocess
import sys

ROOT=Path(__file__).resolve().parents[1]
TREE=Path(sys.argv[1]).resolve()
assert subprocess.check_output(["git","rev-parse","HEAD"],cwd=TREE).decode().strip()=="c1076c98f0ab4cb2fbd79aca5bc3532bc528d01c"
EXTRA=TREE.parent/"independent-variants"
EXTRA.mkdir(exist_ok=True)
objects=sorted(p for p in (TREE/"build/obj").glob("*.o") if p.name not in ("main.o","kernels.o"))
assert len(objects)==16
def execute(args):
    p=subprocess.run(list(map(str,args)),cwd=TREE,capture_output=True,timeout=120)
    if p.returncode: raise RuntimeError((args,p.returncode,p.stdout.decode(),p.stderr.decode()))
    return p
execute(["aarch64-linux-gnu-gcc","-c","-O1","-Wall","-Wextra","-Werror","-ffp-contract=off","-mcpu=cortex-a53",
         "-I",TREE/"tests/harness",ROOT/"reviews/m05_matmul_probe.c","-o",EXTRA/"probe.o"])
execute(["aarch64-linux-gnu-as","-mcpu=cortex-a53",TREE/"tests/harness/abi_probe.s","-o",EXTRA/"abi.o"])
configs=[(a,u,r,0) for a in (1,2,4) for u in range(a,9,a) for r in (1,2,4)]
assert len(configs)==42
configs += [(2,2,1,128),(2,4,2,512),(4,8,4,1024)]
def one(c):
    a,u,r,pf=c
    stem=EXTRA/f"A{a}U{u}R{r}P{pf}"
    execute(["aarch64-linux-gnu-as","-mcpu=cortex-a53","-I",TREE/"src/asm/include",
        "--defsym",f"MM_ACC={a}","--defsym",f"MM_UNROLL={u}","--defsym",f"MM_ROWS={r}","--defsym",f"MM_PF={pf}",
        "-o",str(stem)+".o",TREE/"src/asm/kernels.s"])
    execute(["aarch64-linux-gnu-gcc","-static","-mcpu=cortex-a53","-o",stem,EXTRA/"probe.o",EXTRA/"abi.o",str(stem)+".o",*objects,"-lm"])
    p=execute(["qemu-aarch64","-cpu","cortex-a53",stem,a])
    return f"{stem.name}: {p.stdout.decode().strip()}"
with (ROOT/"reviews/m05-variant-evidence.txt").open("w",buffering=1) as log:
    print("Exact candidate kernels; independent partition-first oracle; read-only inputs; eight mixed guard placements; ABI canaries",file=log)
    print("Commands: as -mcpu=cortex-a53 -I src/asm/include --defsym MM_* (each tuple); gcc -static probe.o abi.o variant.o <16 production objects> -lm; qemu-aarch64 -cpu cortex-a53 <probe> A",file=log)
    with ThreadPoolExecutor(max_workers=3) as pool:
        for result in pool.map(one,configs): print(result,file=log)
    print("M05 INDEPENDENT VARIANTS COMPLETED: 45/45",file=log)
