"""Independent build/gate controls in private WSL fixtures; no source edits."""
import csv
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
TREE = Path(sys.argv[1]).resolve()
assert subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=TREE).decode().strip() == "ad7f69ecc5af07baf45ac35b2c937fd5f99eced9"
EXTRA = TREE.parent / "gate-probes"
EXTRA.mkdir(exist_ok=True)
with (ROOT / "reviews/m05r2-gate-evidence.txt").open("w", buffering=1) as log:
    def note(s): print(s, file=log, flush=True)
    def run(args, cwd=TREE, env=None):
        note("COMMAND: " + " ".join(map(str,args)))
        p = subprocess.run(list(map(str,args)), cwd=cwd, env=env, capture_output=True, timeout=180)
        note(f"EXIT={p.returncode}\nSTDOUT={p.stdout.decode(errors='replace')}STDERR={p.stderr.decode(errors='replace')}")
        return p
    # Hold other boundaries successful to isolate ISA status propagation.
    fixture = EXTRA / "variant-gate"
    (fixture / "tools").mkdir(parents=True, exist_ok=True)
    fake = fixture / "fakebin"
    fake.mkdir(exist_ok=True)
    shutil.copyfile(TREE / "tools/mm_variants.sh", fixture / "tools/mm_variants.sh")
    for name, contents in (("make", "#!/bin/bash\nexit 0\n"),
                           ("qemu-aarch64", '#!/bin/bash\necho "kernel tests: 1 passed, 0 failed"\nexit "${KERNEL_RC:-0}"\n')):
        (fake / name).write_text(contents)
        (fake / name).chmod(0o755)
    (fixture / "tools/check_isa.sh").write_text('#!/bin/bash\necho "CONTROLLED ISA result: ${ISA_RC:-0}"\nexit "${ISA_RC:-0}"\n')
    env = dict(os.environ, PATH=str(fake) + ":" + os.environ["PATH"])
    for label, isa, kernel in (("positive",0,0),("ISA-failure",1,0),("kernel-failure",0,1)):
        p = run(["bash","tools/mm_variants.sh","check","2","2","1","0"], cwd=fixture,
                env=dict(env, ISA_RC=str(isa), KERNEL_RC=str(kernel)))
        note(f"VARIANT_GATE_CONTROL={label}; ISA_RC={isa}; KERNEL_RC={kernel}; GATE_EXIT={p.returncode}")
        assert p.returncode == (1 if (kernel or isa) else 0)
    note("VERIFIED: failed ISA control is rejected by variant check")
    # Effective configuration must change an existing build, or reject invalid values.
    param = EXTRA / "parameter-build"
    param.mkdir(exist_ok=True)
    shutil.copytree(TREE / "src", param / "src", dirs_exist_ok=True)
    shutil.copyfile(TREE / "Makefile", param / "Makefile")
    assert run(["make","-s","MM_ACC=1","MM_UNROLL=1","build"], cwd=param).returncode == 0
    digest = lambda path: hashlib.sha256(path.read_bytes()).hexdigest()
    first = digest(param / "build/arm-llm")
    assert run(["make","-s","MM_ACC=2","MM_UNROLL=2","build"], cwd=param).returncode == 0
    second = digest(param / "build/arm-llm")
    assert run(["make","-s","BUILD=build/fresh","MM_ACC=2","MM_UNROLL=2","build"], cwd=param).returncode == 0
    fresh = digest(param / "build/fresh/arm-llm")
    invalid = run(["make","-s","MM_ACC=3","MM_UNROLL=3","build"], cwd=param)
    note(f"PARAMETER_DIGESTS A1={first}; existing-dir-request-A2={second}; fresh-A2={fresh}; invalid-A3-exit={invalid.returncode}")
    assert first != second and fresh == second and invalid.returncode != 0
    note("VERIFIED: changed MM parameters rebuild, and invalid parameters are rejected")
    # Minimum pair count is part of the written keep rule.
    sample = list(csv.DictReader((TREE / "bench/m5/final-n64.csv").open(newline="")))
    for label, rows in (("one-pair",sample[:2]),("ten-pair-positive",sample)):
        path = EXTRA / (label + ".csv")
        with path.open("w", newline="") as f:
            w = csv.DictWriter(f, fieldnames=list(rows[0]))
            w.writeheader(); w.writerows(rows)
        p = run(["python3",TREE / "tools/ab_summary.py",path])
        assert (p.returncode == 2 and b"INVALID" in p.stdout and b"keep rule: KEEP" not in p.stdout) if label == "one-pair" else (p.returncode == 0 and b"keep rule: KEEP" in p.stdout)
        note(f"SUMMARY_CONTROL={label}; EXIT={p.returncode}")
    note("VERIFIED: summary rejects the single-pair record and accepts the ten-pair positive control")
    note("M05R2 GATE PROBES COMPLETED")
