"""Verify the proposed zero-disassembly correction on a scratch script only."""
from pathlib import Path
import re
import subprocess
import tempfile

ROOT=Path(__file__).resolve().parents[1]
extra=Path(tempfile.mkdtemp(prefix="arm-llm-zero-fix-"))
tree=extra/"checkout"
sha="2a914e8b55027a3d80685efaa25369330ab7d8c1"
for cmd in [["git","clone","--quiet","--no-hardlinks","--no-checkout",str(ROOT),str(tree)],
            ["git","-C",str(tree),"checkout","--quiet","--detach",sha],
            ["make","-C",str(tree),"build"]]:
    print("COMMAND: "+" ".join(cmd),flush=True)
    subprocess.run(cmd,check=True,timeout=60)
asm=extra/"zero-tail.s"
asm.write_text('.global _start\n.text\n_start:\n mov x0,0\n mov x8,93\n svc #0\n.zero 64\n')
subprocess.run(["aarch64-linux-gnu-as","-mcpu=cortex-a53","-o",str(extra/"zero-tail.o"),str(asm)],check=True)
subprocess.run(["aarch64-linux-gnu-ld","-static","-z","separate-code","-z","noexecstack","-o",str(extra/"zero-tail"),str(extra/"zero-tail.o")],check=True)
original=(tree/"tools/check_isa.sh").read_text()
assert original.count("$OBJDUMP -d --no-show-raw-insn")==1
assert original.count("$OBJDUMP -D -b binary")==1
patched=original.replace("$OBJDUMP -d --no-show-raw-insn","$OBJDUMP -d -z --no-show-raw-insn").replace("$OBJDUMP -D -b binary","$OBJDUMP -D -z -b binary")
script=extra/"check_isa_with_zeroes.sh"
script.write_text(patched)
print("EXPERIMENT ONLY: two -z options in a /tmp copy; production script unchanged",flush=True)
for label,args,want in [("existing self-test",["--self-test"],0),
                         ("production ELF",[str(tree/"build/arm-llm"),str(tree/"src/asm")],0),
                         ("zero-filled object",[str(extra/"zero-tail.o")],1),
                         ("zero-filled tail",[str(extra/"zero-tail")],1)]:
    print(f"COMMAND: bash {script} {' '.join(args)} ({label})",flush=True)
    p=subprocess.run(["bash",str(script),*args],capture_output=True,timeout=60)
    print(p.stdout.decode()+p.stderr.decode(),end="",flush=True)
    print(f"EXIT={p.returncode}",flush=True)
    assert p.returncode==want
assert (tree/"tools/check_isa.sh").read_text()==original
print("PASS proposed correction preserves existing controls and rejects zero-tail",flush=True)
print("ROUND 3 SCRATCH FIX EXPERIMENT COMPLETED",flush=True)
