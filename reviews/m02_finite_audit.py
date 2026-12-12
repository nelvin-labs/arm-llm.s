"""Strengthened finite-value audit in a temporary test copy; production unchanged."""
from pathlib import Path
import os
import re
import subprocess

ROOT=Path(__file__).resolve().parents[1]
WORK=Path(re.search(r"M02_WORKSPACE=(.*)",(ROOT/"reviews/m02-candidate-evidence.txt").read_text()).group(1))
TREE=WORK/"checkout"
EXTRA=Path(re.search(r"NUMERIC_PROBES=(.*)",(ROOT/"reviews/m02-numeric-probe-evidence.txt").read_text()).group(1))
text=(EXTRA/"kernel_per_position.c").read_text()
text=text.replace("static int g_quick;","static int g_quick;\nstatic unsigned long finite_values;")
pattern="        double ea = fabs((double)a[i] - d[i]), er = fabs((double)r[i] - d[i]);"
assert text.count(pattern)==1
text=text.replace(pattern,r'''
        finite_values++;
        if(!isfinite(a[i])||!isfinite(r[i])||!isfinite(d[i])) {
            CHECK(0,"nonfinite forward-oracle comparison at element %zu",i);
            return;
        }
''' + pattern)
text=text.replace('    return g_fail ? 1 : 0;','    printf("FINITE_COMPARISON_VALUES=%lu\\n",finite_values);\n    return g_fail ? 1 : 0;')
source=EXTRA/"kernel_finite.c";source.write_text(text)
binary=EXTRA/"kernel_finite"
objects=[p for p in sorted((TREE/"build/obj").glob("*.o")) if p.name!="main.o"]
cmd=["aarch64-linux-gnu-gcc","-static","-O1","-ffp-contract=off","-mcpu=cortex-a53","-I",str(TREE/"tests/harness"),str(source),str(TREE/"tests/harness/abi_probe.s"),str(TREE/"build/test/runc_ref.o"),*map(str,objects),"-lm","-o",str(binary)]
print("COMMAND: "+" ".join(cmd),flush=True);subprocess.run(cmd,cwd=TREE,check=True,timeout=60)
args=["qemu-aarch64","-cpu","cortex-a53",str(binary),str(TREE/"reference/stories15M.bin"),str(TREE/"build/test/models"),str(TREE/"reference/llama2.c/tokenizer.bin"),str(TREE/"tests/fixtures/reference/greedy_stdout.txt")]
print("COMMAND: KTEST_QUICK=1 temporary finite/per-position audit; full 64 forward steps",flush=True)
p=subprocess.run(args,cwd=TREE,env=dict(os.environ,KTEST_QUICK="1"),capture_output=True,timeout=600)
print(p.stdout.decode()+p.stderr.decode(),end="",flush=True);print(f"EXIT={p.returncode}",flush=True)
assert p.returncode==0
print("M02 FINITE AUDIT COMPLETED",flush=True)
