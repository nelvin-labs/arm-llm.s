"""Offline retest of exact round-2 reproducers plus raw-segment zero coverage."""
from pathlib import Path
import re
import subprocess

root=Path(__file__).resolve().parents[1]
source=(root/"reviews/round2_adversarial.py").read_text()
source=source.replace("e2260a55312394d210aed23583430ac76a130200","2a914e8b55027a3d80685efaa25369330ab7d8c1")
source=source.replace("ROUND2_WORKSPACE","ROUND3_WORKSPACE").replace("round2-candidate-evidence.txt","round3-candidate-evidence.txt").replace("ROUND-2","ROUND-3")
scope={"__file__":str(root/"reviews/round3_adversarial.py"),"__name__":"__main__"}
exec(compile(source,"round3_retest_fixture","exec"),scope)
run=scope["run"]; extra=scope["EXTRA"]; tree=scope["TREE"]
assert scope["scan"].returncode!=0,"round-2 hidden-code bypass still passes"
result=run(["qemu-aarch64","-cpu","cortex-a53",scope["binary"],"arena"])
assert b"pointer=(nil) used=0" in result.stdout,"arena still violates original rejection case"
print("PASS: both exact round-2 blocking reproducers now reject",flush=True)

asm=extra/"zero-tail.s"
asm.write_text('.global _start\n.text\n_start:\n mov x0,0\n mov x8,93\n svc #0\n.zero 64\n')
run(["aarch64-linux-gnu-as","-mcpu=cortex-a53","-o",extra/"zero-tail.o",asm])
run(["aarch64-linux-gnu-ld","-static","-z","separate-code","-z","noexecstack","-o",extra/"zero-tail",extra/"zero-tail.o"])
run(["aarch64-linux-gnu-objdump","-d",extra/"zero-tail"])
run(["aarch64-linux-gnu-objdump","-dz",extra/"zero-tail"])
p=run(["bash","tools/check_isa.sh",extra/"zero-tail"],expected=None)
print(f"ZERO_TAIL_SCAN_EXIT={p.returncode}",flush=True)
print("ROUND 3 ADDITIONAL PROBES COMPLETED",flush=True)
