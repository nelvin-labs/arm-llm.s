"""Run independent adversarial probes in an existing temporary candidate checkout."""
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
TREE = Path(sys.argv[1]).resolve()
assert subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=TREE).decode().strip() == "3a5e8c8cc2dfdebafbd9677e6154d20ace946e53"
EXTRA = TREE.parent / "extra"
EXTRA.mkdir(exist_ok=True)
with (ROOT / "reviews/m04r2-adversarial-evidence.txt").open("w", buffering=1) as log:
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
    run(["qemu-aarch64", "-cpu", "cortex-a53", EXTRA / "signal_probe"], expected=0)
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
    run(["aarch64-linux-gnu-gcc", "-static", "-O1", "-g", "-Wall", "-Wextra", "-Werror", "-mcpu=cortex-a53",
         "-I", TREE / "tests/harness", ROOT / "reviews/m04r2_policy_probe.c",
         TREE / "tests/harness/abi_probe.s", *objects,
         "-Wl,--wrap=sys_rt_sigaction,--wrap=sys_rt_sigprocmask", "-o", EXTRA / "policy_probe"])
    run(["qemu-aarch64", "-cpu", "cortex-a53", EXTRA / "policy_probe"])
    run(["aarch64-linux-gnu-gcc", "-c", "-O1", "-ffreestanding", "-fno-stack-protector",
         "-fno-asynchronous-unwind-tables", "-fno-unwind-tables", "-mcpu=cortex-a53",
         ROOT / "reviews/m04r2_cli_fault.c", "-o", EXTRA / "cli_fault.o"])
    run(["aarch64-linux-gnu-ld", "-static", "-z", "separate-code", "-z", "noexecstack",
         "--wrap=sys_rt_sigprocmask", *objects, TREE / "build/obj/main.o", EXTRA / "cli_fault.o",
         "-o", EXTRA / "cli_fault"])
    cli = ["qemu-aarch64", "-cpu", "cortex-a53", EXTRA / "cli_fault", "nonexistent.bin", "--info"]
    print("COMMAND: " + " ".join(map(str, cli)), file=log)
    p = subprocess.run(list(map(str, cli)), cwd=TREE, capture_output=True, timeout=30)
    print(f"EXIT={p.returncode}; STDOUT={p.stdout!r}; STDERR={p.stderr!r}", file=log)
    assert p.returncode == 1 and not p.stdout and p.stderr == b"arm-llm: error: cannot install the signal policy (errno=1)\n"
    print("PASS startup rt_sigprocmask error is reported before model open", file=log)
    print("M04R2 ADVERSARIAL CHECKS COMPLETED", file=log)
