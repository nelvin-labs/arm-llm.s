"""Independent M0 review. Run with WSL Python; never edits production files.

Creates an isolated /tmp tree from the reviewed commit and a local clone of its
pinned submodule. Network access is used by the original model-fetch script.
Known false passes are recorded as evidence, not accepted as correct behavior.
"""
import hashlib
import io
import os
from pathlib import Path
import shutil
import struct
import subprocess
import tarfile
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SHA = "d8c8b55e6e79f47d47f501a9d9f1b4b1de0addaa"
PIN = "350e04fe35433e6d2941dce5a1f53308f87058eb"
WORK = Path(tempfile.mkdtemp(prefix="arm-llm-m0-review-"))
TREE = WORK / "checkout"
TREE.mkdir()
print(f"REVIEWED_COMMIT={SHA}\nISOLATED_WORKSPACE={WORK}", flush=True)


def run(argv, *, cwd=TREE, env=None, timeout=60, expected=0):
    print("COMMAND: " + " ".join(map(str, argv)), flush=True)
    proc = subprocess.run(list(map(str, argv)), cwd=cwd, env=env,
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                          timeout=timeout)
    print(proc.stdout.decode(errors="backslashreplace"), end="", flush=True)
    print(f"EXIT={proc.returncode}", flush=True)
    if expected is not None and proc.returncode != expected:
        raise AssertionError(f"expected {expected}, got {proc.returncode}")
    return proc


def digest(path):
    value = hashlib.sha256(Path(path).read_bytes()).hexdigest()
    print(f"SHA256 {path}: {value}", flush=True)
    return value


archive = subprocess.check_output(["git", "archive", "--format=tar", SHA], cwd=ROOT)
with tarfile.open(fileobj=io.BytesIO(archive)) as tar:
    tar.extractall(TREE, filter="data")
run(["git", "clone", "--quiet", "--no-hardlinks", ROOT / "reference/llama2.c",
     TREE / "reference/llama2.c"])
run(["git", "-C", "reference/llama2.c", "checkout", "--quiet", "--detach", PIN])
run(["git", "-C", "reference/llama2.c", "status", "--porcelain"])
run(["make", "smoke"])
first = digest(TREE / "build/smoke")
first_obj = digest(TREE / "build/smoke.o")
run(["aarch64-linux-gnu-readelf", "-h", "-l", "-d", "-s", "build/smoke"])
run(["aarch64-linux-gnu-objdump", "-d", "build/smoke"])
run(["aarch64-linux-gnu-nm", "-u", "build/smoke"])
run(["file", "build/smoke"])
run(["qemu-aarch64", "-cpu", "cortex-a53", "-strace", "build/smoke"])
run(["make", "clean"])
run(["make", "smoke"])
assert digest(TREE / "build/smoke") == first
assert digest(TREE / "build/smoke.o") == first_obj
print("PASS: two clean builds are byte-identical", flush=True)

run(["bash", "tools/fetch_stories15m.sh"], timeout=180)
assert digest(TREE / "reference/stories15M.bin") == "cd590644d963867a2b6e5a1107f51fad663c41d79c149fbecbbb1f95fa81f49a"
assert digest(TREE / "reference/llama2.c/tokenizer.bin") == "50a52ef822ee9e83de5ce9d0be0a025a773d019437f58b5ff9dcafb063ece361"
header = struct.unpack("<7i", (TREE / "reference/stories15M.bin").read_bytes()[:28])
print(f"MODEL_HEADER={header}; FILE_BYTES={(TREE / 'reference/stories15M.bin').stat().st_size}", flush=True)
golden = (TREE / "tests/fixtures/reference/greedy_stdout.txt").read_bytes()
for iteration in range(2):
    run(["bash", "tools/reference_fixture.sh"])
    assert (TREE / "tests/fixtures/reference/greedy_stdout.txt").read_bytes() == golden
    digest(TREE / "tests/fixtures/reference/greedy_stdout.txt")
print("PASS: both independent reference runs match committed stdout exactly", flush=True)
run(["make", "clean"])
failure = run(["bash", "tools/reference_fixture.sh"], expected=None)
assert failure.returncode != 0
print("CONFIRMED: reference fixture command fails without build directory", flush=True)
run(["make", "smoke"])

# Test originals with deliberately wrong artifacts, in isolation.
base = (TREE / "src/asm/smoke/smoke.s").read_text()
CASES = WORK / "cases"
CASES.mkdir()


def assemble(name, source, expect_as=0):
    asm = CASES / f"{name}.s"
    asm.write_text(source)
    obj = CASES / f"{name}.o"
    binary = CASES / name
    result = run(["aarch64-linux-gnu-as", "-mcpu=cortex-a53", "-o", obj, asm], expected=expect_as)
    if result.returncode:
        return None
    run(["aarch64-linux-gnu-ld", "-static", "-o", binary, obj])
    return binary


def gate(binary, env=None):
    return run(["bash", "tools/run_smoke_test.sh", binary], env=env, expected=None)


assert gate(assemble("wrong-message", base.replace("syscalls OK", "syscalls NO"))).returncode != 0
assert gate(assemble("exit-3", base.replace("mov  x0, 0", "mov  x0, 3"))).returncode != 0
for name, replacement in [("no-newline", "OK"), ("extra-newlines", r"OK\n\n\n"),
                          ("embedded-nul", r"OK\000\n")]:
    binary = assemble(name, base.replace(r"OK\n", replacement))
    raw = subprocess.run(["qemu-aarch64", "-cpu", "cortex-a53", binary], capture_output=True, check=True).stdout
    print(f"RAW_STDOUT {name}: {raw!r}", flush=True)
    result = gate(binary)
    assert result.returncode == 0
    print(f"FALSE_PASS: {name}", flush=True)

csrc = CASES / "dynamic.c"
csrc.write_text('#include <stdio.h>\nint main(void) { puts("Milestone 0 smoke test: AArch64 syscalls OK"); return 0; }\n')
dynamic = CASES / "dynamic"
run(["aarch64-linux-gnu-gcc", csrc, "-o", dynamic])
dynenv = dict(os.environ, QEMU_LD_PREFIX="/usr/aarch64-linux-gnu")
assert gate(dynamic, dynenv).returncode != 0
run(["aarch64-linux-gnu-readelf", "-l", "-d", dynamic])

dot = "    sdot v0.4s, v1.16b, v2.16b\n"
assemble("forbidden-as", base.replace("_start:\n", "_start:\n" + dot), expect_as=1)
executed_dot = assemble("executed-dot", base.replace(".text\n", ".text\n.arch_extension dotprod\n").replace("_start:\n", "_start:\n" + dot))
assert gate(executed_dot).returncode != 0
unreachable_dot = assemble("unreachable-dot", base.replace(".data\n", ".text\n.arch_extension dotprod\n" + dot + ".data\n"))
assert gate(unreachable_dot).returncode == 0
print("FALSE_PASS: unreachable forbidden instruction (documented M1 gate gap)", flush=True)

shimdir = WORK / "qemu-shim"
shimdir.mkdir()
qemu = shutil.which("qemu-aarch64")
shim = shimdir / "qemu-aarch64"
shim.write_text(f'#!/bin/sh\nif [ "$1" = "-cpu" ] && [ "$2" = "help" ]; then\n  echo "Available CPUs:"\n  echo "  max"\n  exit 0\nfi\nexec {qemu} "$@"\n')
shim.chmod(0o755)
shimenv = dict(os.environ, PATH=f"{shimdir}:{os.environ['PATH']}")
assert gate(executed_dot, shimenv).returncode == 0
print("FALSE_PASS: executed SDOT accepted when cortex-a53 help entry unavailable", flush=True)

# Reference provenance: corrupt one unused byte in the legacy RoPE tables.
# The reference skips these bytes, so changed-model generation still succeeds.
model = TREE / "reference/stories15M.bin"
with model.open("r+b") as stream:
    stream.seek(-1, 2)
    last = stream.read(1)
    stream.seek(-1, 2)
    stream.write(bytes([last[0] ^ 1]))
assert digest(model) != "cd590644d963867a2b6e5a1107f51fad663c41d79c149fbecbbb1f95fa81f49a"
run(["bash", "tools/reference_fixture.sh"])
assert (TREE / "tests/fixtures/reference/greedy_stdout.txt").read_bytes() == golden
print("CONFIRMED: changed model accepted by fixture script; stdout-only comparison misses it", flush=True)
print("REVIEW SCRIPT COMPLETED; artifacts retained in " + str(WORK), flush=True)
