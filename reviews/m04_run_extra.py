"""Run independent adversarial probes in an existing temporary candidate checkout."""
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
TREE = Path(sys.argv[1]).resolve()
assert subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=TREE).decode().strip() == "19af304b0d1f2551326dd5161e74c87362cd4eac"
EXTRA = TREE.parent / "extra"
EXTRA.mkdir(exist_ok=True)
with (ROOT / "reviews/m04-adversarial-evidence.txt").open("w", buffering=1) as log:
    def run(args, expected=0):
        print("COMMAND: " + " ".join(map(str, args)), file=log)
        p = subprocess.run(list(map(str, args)), cwd=TREE, stdout=log, stderr=subprocess.STDOUT, timeout=90)
        print(f"EXIT={p.returncode}", file=log)
        assert p.returncode == expected
    objects = sorted(p for p in (TREE / "build/obj").glob("*.o") if p.name != "main.o")
    assert len(objects) == 17
    run(["aarch64-linux-gnu-gcc", "-static", "-O1", "-g", "-Wall", "-Wextra", "-Werror", "-mcpu=cortex-a53",
         "-I", TREE / "tests/harness", ROOT / "reviews/m04_signal_probe.c",
         TREE / "tests/harness/abi_probe.s", *objects, "-o", EXTRA / "signal_probe"])
    run(["qemu-aarch64", "-cpu", "cortex-a53", EXTRA / "signal_probe"], expected=1)
    run(["aarch64-linux-gnu-gcc", "-static", "-O1", "-g", "-Wall", "-Wextra", "-Werror", "-mcpu=cortex-a53",
         "-I", TREE / "tests/harness", ROOT / "reviews/m04_syscall_probe.c",
         TREE / "tests/harness/abi_probe.s", *objects, "-Wl,--wrap=sys_rt_sigaction",
         "-o", EXTRA / "syscall_probe"])
    run(["qemu-aarch64", "-cpu", "cortex-a53", EXTRA / "syscall_probe"])
    run(["aarch64-linux-gnu-gcc", "-static", "-O1", "-g", "-Wall", "-Wextra", "-Werror", "-mcpu=cortex-a53",
         "-I", TREE / "tests/harness", ROOT / "reviews/m04_poll_probe.c",
         TREE / "tests/harness/abi_probe.s", *objects, "-Wl,--wrap=sys_write,--wrap=sys_ppoll",
         "-o", EXTRA / "poll_probe"])
    run(["qemu-aarch64", "-cpu", "cortex-a53", EXTRA / "poll_probe"])
    print("M04 ADVERSARIAL CHECKS COMPLETED", file=log)
