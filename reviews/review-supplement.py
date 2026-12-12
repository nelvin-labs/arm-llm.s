"""Supplementary fault injection and draft M1 architecture probes in /tmp only."""
import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
primary_log = Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT / "reviews/milestone-0-evidence.txt"
WORK = Path(re.search(r"ISOLATED_WORKSPACE=(.*)", primary_log.read_text()).group(1))
TREE = WORK / "checkout"


def run(argv, *, cwd=TREE, env=None, expected=0, timeout=60):
    print("COMMAND: " + " ".join(map(str, argv)), flush=True)
    p = subprocess.run(list(map(str, argv)), cwd=cwd, env=env, capture_output=True, timeout=timeout)
    print(p.stdout.decode(errors="backslashreplace"), end="", flush=True)
    print(p.stderr.decode(errors="backslashreplace"), end="", flush=True)
    print(f"EXIT={p.returncode}", flush=True)
    if expected is not None:
        assert p.returncode == expected
    return p


run(["make", "-C", "reference/llama2.c", "testcc"])
# Force inspection errors while retaining the real ELF-header check.
shimdir = WORK / "readelf-shim"
shimdir.mkdir(exist_ok=True)
shim = shimdir / "readelf"
shim.write_text(f'#!/bin/sh\nif [ "$1" = "-h" ]; then exec {shutil.which("readelf")} "$@"; fi\necho "injected readelf failure" >&2\nexit 42\n')
shim.chmod(0o755)
env = dict(os.environ, PATH=f"{shimdir}:{os.environ['PATH']}")
run(["bash", "tools/run_smoke_test.sh"], env=env)
print("FALSE_PASS: dynamic/program-header inspection errors are ignored", flush=True)

# Failed download must not leave an unverified checkpoint available for later use.
shimdir = WORK / "curl-shim"
shimdir.mkdir(exist_ok=True)
shim = shimdir / "curl"
shim.write_text('#!/bin/sh\nwhile [ "$#" -gt 0 ]; do\n  if [ "$1" = "-o" ]; then shift; printf broken > "$1"; exit 22; fi\n  shift\ndone\nexit 22\n')
shim.chmod(0o755)
env = dict(os.environ, PATH=f"{shimdir}:{os.environ['PATH']}")
run(["bash", "tools/fetch_stories15m.sh"], env=env, expected=22)
assert (TREE / "reference/stories15M.bin").read_bytes() == b"broken"
print("CONFIRMED: failed download leaves unverified bytes at model path", flush=True)

# Capture the changing M1 plan and modules before compiling a narrow loader probe.
DRAFT = Path(tempfile.mkdtemp(prefix="m1-draft-", dir=WORK))
(DRAFT / "include").mkdir(parents=True, exist_ok=True)
inputs = ["PLAN.md", "Makefile", "CLAUDE.md", "src/asm/model.s", "src/asm/sys.s", "src/asm/include/defs.inc"]
for relative in inputs:
    fixture = ROOT / "reviews/fixtures/m1-initial"
    archived = fixture / ("include/defs.inc" if relative.endswith(".inc") else Path(relative).name)
    data = archived.read_bytes() if archived.exists() else (ROOT / relative).read_bytes()
    print(f"DRAFT_SHA256 {relative}: {hashlib.sha256(data).hexdigest()}", flush=True)
    if relative.endswith(".s"):
        (DRAFT / Path(relative).name).write_bytes(data)
    elif relative.endswith(".inc"):
        (DRAFT / "include" / Path(relative).name).write_bytes(data)
    else:
        (DRAFT / Path(relative).name).write_bytes(data)
(ROOT / "reviews/milestone-1-plan-reviewed.txt").write_bytes((DRAFT / "PLAN.md").read_bytes())
for module in ("sys", "model"):
    run(["aarch64-linux-gnu-as", "-mcpu=cortex-a53", "-I", DRAFT / "include", "-o", DRAFT / f"{module}.o", DRAFT / f"{module}.s"])
harness = DRAFT / "open-probe.c"
harness.write_text('#include <stdint.h>\n#include <stdio.h>\nextern uint64_t llm_model_open(const char *, void *);\nint main(int argc, char **argv) { uint64_t model[25] = {0}; if(argc != 2) return 2; uint64_t r = llm_model_open(argv[1], model); fprintf(stderr, "status=%llu\\n", (unsigned long long)r); return r ? 1 : 0; }\n')
probe = DRAFT / "open-probe"
run(["aarch64-linux-gnu-gcc", "-static", "-mcpu=cortex-a53", "-o", probe, harness, DRAFT / "sys.o", DRAFT / "model.o"])
run(["qemu-aarch64", "-cpu", "cortex-a53", probe, ROOT / "reference/stories15M.bin"])
run(["qemu-aarch64", "-cpu", "cortex-a53", probe, "/dev/zero"], expected=1)
fifo = DRAFT / "input.fifo"
os.mkfifo(fifo)
run(["timeout", "2s", "qemu-aarch64", "-cpu", "cortex-a53", probe, fifo], expected=124)
print("CONFIRMED: draft model-open blocks on a FIFO with no writer before fstat rejection", flush=True)
print(f"DRAFT_SNAPSHOT={DRAFT}\nSUPPLEMENT COMPLETED", flush=True)
