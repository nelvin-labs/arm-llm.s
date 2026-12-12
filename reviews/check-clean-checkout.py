"""Clean Git checkout/EOL and AArch64 C-reference controls, isolated under /tmp."""
import hashlib
import os
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SHA = "d8c8b55e6e79f47d47f501a9d9f1b4b1de0addaa"
WORK = Path(tempfile.mkdtemp(prefix="arm-llm-clean-review-"))
TREE = WORK / "checkout"


def run(argv, cwd=WORK, expected=0, timeout=60):
    print("COMMAND: " + " ".join(map(str, argv)), flush=True)
    p = subprocess.run(list(map(str, argv)), cwd=cwd, capture_output=True, timeout=timeout)
    print(p.stdout.decode(errors="backslashreplace"), end="", flush=True)
    print(p.stderr.decode(errors="backslashreplace"), end="", flush=True)
    print(f"EXIT={p.returncode}", flush=True)
    assert p.returncode == expected
    return p


print(f"CLEAN_CHECKOUT={TREE}; REVIEWED_COMMIT={SHA}", flush=True)
run(["git", "clone", "--quiet", "--no-hardlinks", "--no-checkout", ROOT, TREE])
run(["git", "-c", "core.autocrlf=true", "checkout", "--quiet", "--detach", SHA], cwd=TREE)
for relative in ["Makefile", "tools/run_smoke_test.sh", "tools/fetch_stories15m.sh", "tools/reference_fixture.sh"]:
    assert b"\r" not in (TREE / relative).read_bytes()
print("PASS: LF maintained on clean checkout with autocrlf=true", flush=True)
run(["git", "submodule", "update", "--init", "--recursive"], cwd=TREE, timeout=180)
run(["git", "submodule", "status"], cwd=TREE)
run(["make", "smoke"], cwd=TREE)
assert hashlib.sha256((TREE / "build/smoke").read_bytes()).hexdigest() == "0b63be1045a593c77db7c158133d1f73f0929cec0ebd11d639b9933db598afe0"
print("PASS: independent Git checkout produces identical smoke executable", flush=True)
model = ROOT / "reference/stories15M.bin"
assert hashlib.sha256(model.read_bytes()).hexdigest() == "cd590644d963867a2b6e5a1107f51fad663c41d79c149fbecbbb1f95fa81f49a"
run(["aarch64-linux-gnu-gcc", "-static", "-O3", "-mcpu=cortex-a53", "-o", TREE / "build/run_ref_aarch64", TREE / "reference/llama2.c/run.c", "-lm"])
p = run(["qemu-aarch64", "-cpu", "cortex-a53", TREE / "build/run_ref_aarch64", model,
         "-z", TREE / "reference/llama2.c/tokenizer.bin", "-t", "0.0", "-s", "42", "-n", "64", "-i", "Once upon a time"], timeout=120)
assert p.stdout == (TREE / "tests/fixtures/reference/greedy_stdout.txt").read_bytes()
print("PASS: AArch64 C reference under cortex-a53 also matches golden fixture exactly", flush=True)
run(["git", "status", "--porcelain"], cwd=TREE)
print("CLEAN CHECKOUT REVIEW COMPLETED", flush=True)
