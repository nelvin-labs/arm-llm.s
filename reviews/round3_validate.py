"""Offline, isolated round-3 verification of 2a914e8. Main worktree stays untouched."""
import hashlib
from pathlib import Path
import shutil
import subprocess
import tempfile

ROOT=Path(__file__).resolve().parents[1]
SHA="2a914e8b55027a3d80685efaa25369330ab7d8c1"
PIN="350e04fe35433e6d2941dce5a1f53308f87058eb"
WORK=Path(tempfile.mkdtemp(prefix="arm-llm-round3-"))
TREE=WORK/"checkout"
print(f"REVIEWED_COMMIT={SHA}\nROUND3_WORKSPACE={WORK}",flush=True)


def run(argv,cwd=WORK,timeout=120):
    print("COMMAND: "+" ".join(map(str,argv)),flush=True)
    p=subprocess.run(list(map(str,argv)),cwd=cwd,timeout=timeout)
    print(f"EXIT={p.returncode}",flush=True)
    assert p.returncode==0


run(["uname","-a"])
run(["git","clone","--quiet","--no-hardlinks","--no-checkout",ROOT,TREE])
run(["git","-c","core.autocrlf=true","checkout","--quiet","--detach",SHA],TREE)
run(["git","clone","--quiet","--no-hardlinks",ROOT/"reference/llama2.c",TREE/"reference/llama2.c"])
run(["git","checkout","--quiet","--detach",PIN],TREE/"reference/llama2.c")
assert subprocess.check_output(["git","rev-parse","HEAD"],cwd=TREE).decode().strip()==SHA
assert subprocess.check_output(["git","rev-parse","HEAD"],cwd=TREE/"reference/llama2.c").decode().strip()==PIN
model=ROOT/"reference/stories15M.bin"
assert hashlib.sha256(model.read_bytes()).hexdigest()=="cd590644d963867a2b6e5a1107f51fad663c41d79c149fbecbbb1f95fa81f49a"
shutil.copyfile(model,TREE/"reference/stories15M.bin")
run(["make","clean"],TREE)
run(["make","test"],TREE,900)
run(["make","debug"],TREE)
run(["aarch64-linux-gnu-readelf","-h","-lW","-d","build/arm-llm"],TREE)
run(["aarch64-linux-gnu-nm","-u","build/arm-llm"],TREE)
run(["qemu-aarch64","-cpu","cortex-a53","build/debug/arm-llm","reference/stories15M.bin","-c","16"],TREE)
digest=hashlib.sha256((TREE/"build/arm-llm").read_bytes()).hexdigest()
print(f"PRODUCTION_SHA256={digest}; BYTES={(TREE/'build/arm-llm').stat().st_size}",flush=True)
run(["make","BUILD=build/repro","build"],TREE)
assert hashlib.sha256((TREE/"build/repro/arm-llm").read_bytes()).hexdigest()==digest
print("PASS byte-identical production rebuild",flush=True)
run(["python3","tools/mutation_test.py",".","build/test/models",WORK/"mutants"],TREE,1200)
assert not subprocess.check_output(["git","status","--porcelain"],cwd=TREE)
print("PASS isolated candidate Git status clean",flush=True)
print("ROUND 3 CANDIDATE CHECKS COMPLETED",flush=True)
