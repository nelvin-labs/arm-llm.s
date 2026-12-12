"""Positive download and isolated reference-input provenance controls for round 2."""
import hashlib
import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

ROOT=Path(__file__).resolve().parents[1]
parser=argparse.ArgumentParser()
parser.add_argument("primary_log",nargs="?",type=Path,default=ROOT/"reviews/round2-candidate-evidence.txt")
parser.add_argument("--allow-network",action="store_true")
args=parser.parse_args()
primary_log=args.primary_log
WORK=Path(re.search(r"ROUND2_WORKSPACE=(.*)",primary_log.read_text()).group(1))
TREE=WORK/"checkout"
CONTROL=Path(tempfile.mkdtemp(prefix="m0-controls-",dir=WORK))
print(f"REVIEWED_COMMIT=e2260a55312394d210aed23583430ac76a130200\nCONTROL={CONTROL}",flush=True)


def run(argv,cwd=CONTROL,env=None,expected=0):
    print("COMMAND: "+" ".join(map(str,argv)),flush=True)
    p=subprocess.run(list(map(str,argv)),cwd=cwd,env=env,capture_output=True,timeout=180)
    print(p.stdout.decode()+p.stderr.decode(),end="",flush=True)
    print(f"EXIT={p.returncode}",flush=True)
    assert p.returncode==expected
    return p


download=CONTROL/"download.bin"
env=dict(os.environ,ARM_LLM_MODEL=str(download))
if args.allow_network:
    run(["bash","tools/fetch_stories15m.sh"],cwd=TREE,env=env)
else:
    shutil.copyfile(TREE/"reference/stories15M.bin",download)
    print("OFFLINE: reuse checksum-verified candidate model; positive network download skipped",flush=True)
assert hashlib.sha256(download.read_bytes()).hexdigest()=="cd590644d963867a2b6e5a1107f51fad663c41d79c149fbecbbb1f95fa81f49a"
assert not list(CONTROL.glob("*.partial.*"))
print("PASS: control model hash verified; no partial file",flush=True)
(CONTROL/"tools").mkdir()
shutil.copyfile(TREE/"tools/reference_fixture.sh",CONTROL/"tools/reference_fixture.sh")
(CONTROL/"reference").mkdir()
ref=CONTROL/"reference/llama2.c"
run(["git","clone","--quiet","--no-hardlinks",TREE/"reference/llama2.c",ref])
shutil.copytree(TREE/"tests/fixtures/reference",CONTROL/"tests/fixtures/reference")
assert not (CONTROL/"build").exists()
golden=hashlib.sha256((CONTROL/"tests/fixtures/reference/greedy_stdout.txt").read_bytes()).hexdigest()
run(["bash","tools/reference_fixture.sh"],env=env)
assert golden==hashlib.sha256((CONTROL/"tests/fixtures/reference/greedy_stdout.txt").read_bytes()).hexdigest()
print("PASS: reference verification works without pre-existing build directory and preserves golden stdout",flush=True)
tokenizer=ref/"tokenizer.bin"
original=tokenizer.read_bytes()
tokenizer.write_bytes(original[:-1]+bytes([original[-1]^1]))
run(["bash","tools/reference_fixture.sh"],env=env,expected=1)
tokenizer.write_bytes(original)
pin="350e04fe35433e6d2941dce5a1f53308f87058eb"
parent=subprocess.check_output(["git","rev-parse",pin+"^"],cwd=ref).decode().strip()
run(["git","checkout","--quiet","--detach",parent],cwd=ref)
run(["bash","tools/reference_fixture.sh"],env=env,expected=1)
print("PASS: changed tokenizer and unpinned reference HEAD both rejected",flush=True)
print("M0 ROUND-2 POSITIVE/NEGATIVE CONTROLS COMPLETED",flush=True)
