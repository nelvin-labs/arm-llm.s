"""Offline exact-commit M5 round-3 validation; builds remain in WSL /tmp."""
import hashlib
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT=Path(__file__).resolve().parents[1]
SHA="f1387f16b5f1a239f9ac2c40317fbfa1c28e6f45"
PIN="350e04fe35433e6d2941dce5a1f53308f87058eb"
WORK=Path(tempfile.mkdtemp(prefix="arm-llm-m05r3-review-"))
TREE=WORK/"checkout"
with (ROOT/"reviews/m05r3-candidate-evidence.txt").open("w",buffering=1) as log:
    def note(s):
        print(s,file=log,flush=True)
        print(s,flush=True)
    def run(args,cwd=WORK,timeout=120):
        note("COMMAND: "+" ".join(map(str,args)))
        p=subprocess.run(list(map(str,args)),cwd=cwd,stdout=log,stderr=subprocess.STDOUT,timeout=timeout)
        note(f"EXIT={p.returncode}")
        assert p.returncode==0
    note(f"REVIEWED_COMMIT={SHA}\nM05R3_WORKSPACE={WORK}")
    for tool in ("aarch64-linux-gnu-as","aarch64-linux-gnu-gcc","qemu-aarch64"):
        note(subprocess.check_output([tool,"--version"]).decode().splitlines()[0])
    run(["git","clone","--quiet","--no-hardlinks","--no-checkout",ROOT,TREE])
    run(["git","-c","core.autocrlf=true","checkout","--quiet","--detach",SHA],TREE)
    run(["git","clone","--quiet","--no-hardlinks",ROOT/"reference/llama2.c",TREE/"reference/llama2.c"])
    run(["git","checkout","--quiet","--detach",PIN],TREE/"reference/llama2.c")
    assert subprocess.check_output(["git","rev-parse","HEAD"],cwd=TREE).decode().strip()==SHA
    model=ROOT/"reference/stories15M.bin"
    assert hashlib.sha256(model.read_bytes()).hexdigest()=="cd590644d963867a2b6e5a1107f51fad663c41d79c149fbecbbb1f95fa81f49a"
    shutil.copyfile(model,TREE/"reference/stories15M.bin")
    run(["make","clean"],TREE)
    run(["make","test"],TREE,2400)
    run(["make","debug"],TREE)
    run(["aarch64-linux-gnu-readelf","-h","-lW","-d","build/arm-llm"],TREE)
    run(["aarch64-linux-gnu-nm","-u","build/arm-llm"],TREE)
    binary=(TREE/"build/arm-llm").read_bytes()
    note(f"PRODUCTION_SHA256={hashlib.sha256(binary).hexdigest()}; BYTES={len(binary)}")
    run(["make","BUILD=build/repro","build"],TREE)
    assert (TREE/"build/repro/arm-llm").read_bytes()==binary
    note("PASS byte-identical production rebuild")
    run(["python3",ROOT/"reviews/m05r3_mutation_audit.py"],TREE,2400)
    assert not subprocess.check_output(["git","status","--porcelain"],cwd=TREE)
    note("PASS isolated candidate Git status clean")
    note("M05R3 CANDIDATE CHECKS COMPLETED")
if "--hold" in sys.argv:
    print("HOLDING WSL SESSION FOR ADDITIONAL REVIEW CHECKS; send newline to finish",flush=True)
    try:
        input()
    except EOFError:
        print("stdin is closed; optional --hold requires interactive stdin. Validation already completed.",flush=True)
