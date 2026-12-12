"""Freeze original M1 probe inputs and verify the later FIFO correction in isolation."""
import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
primary = (ROOT / "reviews/milestone-0-evidence.txt").read_text()
old = Path(re.search(r"ISOLATED_WORKSPACE=(.*)", primary).group(1)) / "m1-draft"
fixture = ROOT / "reviews/fixtures/m1-initial"
for relative in ["PLAN.md", "Makefile", "CLAUDE.md", "model.s", "sys.s", "include/defs.inc", "open-probe.c"]:
    target = fixture / relative
    target.parent.mkdir(parents=True, exist_ok=True)
    if target.exists():
        if (old / relative).exists():
            assert target.read_bytes() == (old / relative).read_bytes()
    else:
        target.write_bytes((old / relative).read_bytes())
print("PRESERVED: original draft probe inputs under reviews/fixtures/m1-initial", flush=True)

DRAFT = Path(tempfile.mkdtemp(prefix="arm-llm-late-draft-"))
(DRAFT / "include").mkdir()
for source, destination in [("ARCHITECTURE.md", "ARCHITECTURE.md"),
                            ("src/asm/model.s", "model.s"), ("src/asm/sys.s", "sys.s"),
                            ("src/asm/include/defs.inc", "include/defs.inc")]:
    data = (ROOT / source).read_bytes()
    print(f"LATE_DRAFT_SHA256 {source}: {hashlib.sha256(data).hexdigest()}", flush=True)
    (DRAFT / destination).write_bytes(data)
(ROOT / "reviews/milestone-1-architecture-reviewed.txt").write_bytes((DRAFT / "ARCHITECTURE.md").read_bytes())


def run(argv, expected=None):
    print("COMMAND: " + " ".join(map(str, argv)), flush=True)
    result = subprocess.run(list(map(str, argv)), capture_output=True, timeout=15)
    print(result.stdout.decode() + result.stderr.decode(), end="", flush=True)
    print(f"EXIT={result.returncode}", flush=True)
    if expected is not None:
        assert result.returncode == expected
    return result


for module in ("sys", "model"):
    run(["aarch64-linux-gnu-as", "-mcpu=cortex-a53", "-I", DRAFT / "include", "-o", DRAFT / f"{module}.o", DRAFT / f"{module}.s"], 0)
shutil.copyfile(fixture / "open-probe.c", DRAFT / "open-probe.c")
probe = DRAFT / "open-probe"
run(["aarch64-linux-gnu-gcc", "-static", "-mcpu=cortex-a53", "-o", probe, DRAFT / "open-probe.c", DRAFT / "sys.o", DRAFT / "model.o"], 0)
fifo = DRAFT / "input.fifo"
os.mkfifo(fifo)
run(["timeout", "2s", "qemu-aarch64", "-cpu", "cortex-a53", probe, fifo], 1)
run(["qemu-aarch64", "-cpu", "cortex-a53", probe, ROOT / "reference/stories15M.bin"], 0)
print("VERIFIED: later draft rejects writerless FIFO and still opens valid model", flush=True)
crypto = DRAFT / "crypto.s"
crypto.write_text('.text\n.global crypto_probe\ncrypto_probe:\n aese v0.16b, v1.16b\n ret\n')
run(["aarch64-linux-gnu-as", "-mcpu=cortex-a53", "-o", DRAFT / "crypto.o", crypto])
print(f"LATE_DRAFT_WORKSPACE={DRAFT}\nLATE DRAFT CHECK COMPLETED", flush=True)
