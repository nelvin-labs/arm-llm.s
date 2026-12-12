"""Negative control for the claim that identical repeated output proves arena release."""
from pathlib import Path
import re
import subprocess
import tempfile

ROOT=Path(__file__).resolve().parents[1]
SHA="d20f00ff9004a04062a77e77e479ea584bfe189f"
WORK=Path(re.search(r"M03R2_WORKSPACE=(.*)",(ROOT/"reviews/m03r2-candidate-evidence.txt").read_text()).group(1))
TREE=WORK/"checkout"
assert subprocess.check_output(["git","rev-parse","HEAD"],cwd=TREE).decode().strip()==SHA
PROBE=Path(re.search(r"M03R2_PROBES=(.*)",(ROOT/"reviews/m03r2-probe-evidence.txt").read_text()).group(1))
EXTRA=Path(tempfile.mkdtemp(prefix="leak-negative-control-",dir=WORK))
text=(TREE/"src/asm/generate.s").read_text()
old="    bl      llm_arena_free\n"
assert text.count(old)==1
source=EXTRA/"generate_leak.s"
source.write_text(text.replace(old,"    nop     // review-only planted leak: omit prompt-arena release\n"))
objects=[p for p in sorted((TREE/"build/obj").glob("*.o")) if p.name not in ("main.o","generate.o")]
with (ROOT/"reviews/m03r2-leak-control-evidence.txt").open("w",buffering=1) as log:
    def run(args,expected=0):
        print("COMMAND: "+" ".join(map(str,args)),file=log,flush=True)
        p=subprocess.run(list(map(str,args)),cwd=TREE,capture_output=True,timeout=120)
        log.write(p.stdout.decode(errors="replace")+p.stderr.decode(errors="replace"))
        print(f"EXIT={p.returncode}",file=log,flush=True)
        assert p.returncode==expected
        return p
    print(f"REVIEWED_COMMIT={SHA}\nM03R2_LEAK_CONTROL={EXTRA}",file=log,flush=True)
    obj=EXTRA/"generate.o"
    run(["aarch64-linux-gnu-as","-mcpu=cortex-a53","-I",TREE/"src/asm/include","-o",obj,source])
    common=["aarch64-linux-gnu-gcc","-static","-O1","-mcpu=cortex-a53","-I",TREE/"tests/harness"]
    run([*common,TREE/"tests/harness/gen_test.c",TREE/"tests/harness/abi_probe.s",*objects,obj,"-Wl,--wrap=sys_clock_gettime","-o",EXTRA/"committed_gen_test"])
    p=run(["qemu-aarch64","-cpu","cortex-a53",EXTRA/"committed_gen_test",TREE/"build/test/models"])
    assert b"generation/clock tests: 104 passed, 0 failed" in p.stdout
    run([*common,PROBE/"clock_cleanup.c",TREE/"tests/harness/abi_probe.s",*objects,obj,
         "-Wl,--wrap=sys_clock_gettime,--wrap=sys_mmap,--wrap=sys_munmap,--wrap=sys_write","-o",EXTRA/"independent_cleanup"])
    p=run(["qemu-aarch64","-cpu","cortex-a53",EXTRA/"independent_cleanup",TREE/"build/test/models/valid_gqa_unshared.bin",TREE/"build/test/models/tok_gqa50.bin"],expected=1)
    assert b"prompt arena ownership" in p.stderr and b"unmaps=0" in p.stdout
    print("VERIFIED: planted prompt leak passes committed gen_test 104/104; independent mapping-ownership checker rejects it.",file=log,flush=True)
    print("M03R2 LEAK NEGATIVE CONTROL COMPLETED",file=log,flush=True)
print((ROOT/"reviews/m03r2-leak-control-evidence.txt").read_text(),end="")
