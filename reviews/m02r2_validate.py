"""Independent offline candidate-2 review; builds only inside WSL /tmp."""
import hashlib
from pathlib import Path
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SHA = "cbbc95bda3906d2b06cc3a3ff0cbc56bb8e1e709"
PIN = "350e04fe35433e6d2941dce5a1f53308f87058eb"
WORK = Path(tempfile.mkdtemp(prefix="arm-llm-m02r2-review-"))
TREE = WORK / "checkout"
LOG = ROOT / "reviews/m02r2-candidate-evidence.txt"

with LOG.open("w", buffering=1) as log:
    def note(s):
        print(s, file=log, flush=True)
        print(s, flush=True)

    def run(args, cwd=WORK, timeout=120):
        note("COMMAND: " + " ".join(map(str, args)))
        p = subprocess.run(list(map(str, args)), cwd=cwd, stdout=log,
                           stderr=subprocess.STDOUT, timeout=timeout)
        note(f"EXIT={p.returncode}")
        assert p.returncode == 0

    note(f"REVIEWED_COMMIT={SHA}\nM02R2_WORKSPACE={WORK}")
    for tool in ("aarch64-linux-gnu-as", "aarch64-linux-gnu-gcc", "qemu-aarch64"):
        note(subprocess.check_output([tool, "--version"]).decode().splitlines()[0])
    run(["git", "clone", "--quiet", "--no-hardlinks", "--no-checkout", ROOT, TREE])
    run(["git", "-c", "core.autocrlf=true", "checkout", "--quiet", "--detach", SHA], TREE)
    run(["git", "clone", "--quiet", "--no-hardlinks", ROOT / "reference/llama2.c", TREE / "reference/llama2.c"])
    run(["git", "checkout", "--quiet", "--detach", PIN], TREE / "reference/llama2.c")
    assert subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=TREE).decode().strip() == SHA
    model = ROOT / "reference/stories15M.bin"
    assert hashlib.sha256(model.read_bytes()).hexdigest() == "cd590644d963867a2b6e5a1107f51fad663c41d79c149fbecbbb1f95fa81f49a"
    shutil.copyfile(model, TREE / "reference/stories15M.bin")
    run(["make", "clean"], TREE)
    run(["make", "test"], TREE, 1800)
    run(["make", "debug"], TREE)
    run(["aarch64-linux-gnu-readelf", "-h", "-lW", "-d", "build/arm-llm"], TREE)
    run(["aarch64-linux-gnu-nm", "-u", "build/arm-llm"], TREE)
    binary = (TREE / "build/arm-llm").read_bytes()
    digest = hashlib.sha256(binary).hexdigest()
    note(f"PRODUCTION_SHA256={digest}; BYTES={len(binary)}")
    run(["make", "BUILD=build/repro", "build"], TREE)
    assert (TREE / "build/repro/arm-llm").read_bytes() == binary
    note("PASS byte-identical production rebuild")
    run(["python3", "tools/mutation_test.py", ".", "build/test/models", WORK / "mutants"], TREE, 2400)
    assert not subprocess.check_output(["git", "status", "--porcelain"], cwd=TREE)
    note("PASS isolated candidate Git status clean")
    note("M02R2 CANDIDATE CHECKS COMPLETED")
