"""Round-2 independent checks for e2260a5, in a fresh WSL /tmp checkout only."""
import hashlib
import argparse
from pathlib import Path
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser()
parser.add_argument("--allow-network", action="store_true")
parser.add_argument("--prepare-only", action="store_true")
args = parser.parse_args()
SHA = "e2260a55312394d210aed23583430ac76a130200"
PIN = "350e04fe35433e6d2941dce5a1f53308f87058eb"
WORK = Path(tempfile.mkdtemp(prefix="arm-llm-round2-"))
TREE = WORK / "checkout"
print(f"REVIEWED_COMMIT={SHA}\nROUND2_WORKSPACE={WORK}", flush=True)


def run(argv, *, cwd=WORK, timeout=120, expected=0):
    print("COMMAND: " + " ".join(map(str, argv)), flush=True)
    process = subprocess.run(list(map(str, argv)), cwd=cwd, timeout=timeout)
    print(f"EXIT={process.returncode}", flush=True)
    if expected is not None and process.returncode != expected:
        raise AssertionError(f"expected {expected}, got {process.returncode}")
    return process


for argv in [["uname", "-a"], ["aarch64-linux-gnu-as", "--version"],
             ["aarch64-linux-gnu-ld", "--version"], ["qemu-aarch64", "--version"],
             ["aarch64-linux-gnu-gcc", "--version"], ["cc", "--version"]]:
    run(argv)
run(["git", "clone", "--quiet", "--no-hardlinks", "--no-checkout", ROOT, TREE])
run(["git", "-c", "core.autocrlf=true", "checkout", "--quiet", "--detach", SHA], cwd=TREE)
if args.allow_network:
    run(["git", "submodule", "update", "--init", "--recursive"], cwd=TREE)
else:
    run(["git", "clone", "--quiet", "--no-hardlinks", ROOT / "reference/llama2.c", TREE / "reference/llama2.c"])
    run(["git", "checkout", "--quiet", "--detach", PIN], cwd=TREE / "reference/llama2.c")
    print("OFFLINE: reference cloned from existing local Git objects", flush=True)
assert subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=TREE).decode().strip() == SHA
assert subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=TREE / "reference/llama2.c").decode().strip() == PIN
for relative in ("Makefile", "tools/run_smoke_test.sh", "tools/reference_fixture.sh"):
    assert b"\r" not in (TREE / relative).read_bytes()
model = ROOT / "reference/stories15M.bin"
assert hashlib.sha256(model.read_bytes()).hexdigest() == "cd590644d963867a2b6e5a1107f51fad663c41d79c149fbecbbb1f95fa81f49a"
shutil.copyfile(model, TREE / "reference/stories15M.bin")
if args.prepare_only:
    run(["make", "build"], cwd=TREE)
    print("OFFLINE PREPARATION AND PRODUCTION BUILD COMPLETED", flush=True)
    raise SystemExit(0)
run(["make", "test"], cwd=TREE, timeout=900)
run(["make", "debug"], cwd=TREE)
for argv in [["aarch64-linux-gnu-readelf", "-h", "-lW", "-d", "build/arm-llm"],
             ["aarch64-linux-gnu-nm", "-u", "build/arm-llm"],
             ["file", "build/arm-llm"],
             ["qemu-aarch64", "-cpu", "cortex-a53", "-strace", "build/arm-llm", "reference/stories15M.bin"],
             ["qemu-aarch64", "-cpu", "cortex-a53", "build/debug/arm-llm", "reference/stories15M.bin", "-c", "16"]]:
    run(argv, cwd=TREE)
first = hashlib.sha256((TREE / "build/arm-llm").read_bytes()).hexdigest()
print(f"PRODUCTION_SHA256={first}; BYTES={(TREE / 'build/arm-llm').stat().st_size}", flush=True)
run(["make", "BUILD=build/repro", "build"], cwd=TREE)
assert hashlib.sha256((TREE / "build/repro/arm-llm").read_bytes()).hexdigest() == first
print("PASS: separate output tree produces identical production binary", flush=True)
run(["python3", "tools/mutation_test.py", ".", "build/test/models", WORK / "mutants"], cwd=TREE, timeout=1200)
run(["git", "status", "--porcelain"], cwd=TREE)
assert not subprocess.check_output(["git", "status", "--porcelain"], cwd=TREE)
assert hashlib.sha256(model.read_bytes()).hexdigest() == "cd590644d963867a2b6e5a1107f51fad663c41d79c149fbecbbb1f95fa81f49a"
print("ROUND 2 CANDIDATE CHECKS COMPLETED", flush=True)
