"""Prove whether the new scalar fixture target requires a successful emulator exit."""
from pathlib import Path
import os
import subprocess
import sys

ROOT=Path(__file__).resolve().parents[1]
TREE=Path(sys.argv[1]).resolve()
assert subprocess.check_output(["git","rev-parse","HEAD"],cwd=TREE).decode().strip()=="c1076c98f0ab4cb2fbd79aca5bc3532bc528d01c"
assert (TREE/"build/test/arm-llm-scalar").is_file()
EXTRA=TREE.parent/"scalar-gate-probe"
EXTRA.mkdir(exist_ok=True)
wrapper=EXTRA/"qemu-control"
trace=EXTRA/"trace.txt"
wrapper.write_text('#!/bin/bash\nif [[ ${1##*/} == arm-llm-scalar && ${FAIL_SCALAR:-0} == 1 ]]; then\n'
    f'  cat "{TREE}/tests/fixtures/reference/greedy_stdout.txt"\n'
    f'  echo "fixture emitted, controlled emulator exit 37" >> "{trace}"\n'
    '  exit 37\nfi\nexec qemu-aarch64 -cpu cortex-a53 "$@"\n')
wrapper.chmod(0o755)
with (ROOT/"reviews/m05-scalar-gate-evidence.txt").open("w",buffering=1) as log:
    for fail in (0,1):
        args=["make","-s","scalar","QEMU="+str(wrapper)]
        print(f"COMMAND: {' '.join(args)}; KTEST_QUICK=1; FAIL_SCALAR={fail}",file=log)
        p=subprocess.run(args,cwd=TREE,env=dict(os.environ,KTEST_QUICK="1",FAIL_SCALAR=str(fail)),capture_output=True,timeout=300)
        print(f"MAKE_EXIT={p.returncode}\n{p.stdout.decode()}{p.stderr.decode()}",file=log)
        assert p.returncode==0 and b"scalar CLI reproduces the pinned reference fixture byte for byte" in p.stdout
    print(trace.read_text(),file=log)
    print("VERIFIED: make scalar accepts correct fixture bytes followed by emulator exit 37",file=log)
    print("M05 SCALAR GATE PROBE COMPLETED",file=log)
