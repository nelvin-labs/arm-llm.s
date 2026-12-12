"""Controlled prerequisite failures for the new helper scripts. No board/network use.
Synthetic fixture tools isolate status propagation; they do not certify binaries.
"""
import csv
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import sys

ROOT=Path(__file__).resolve().parents[1]
TREE=Path(sys.argv[1]).resolve()
assert subprocess.check_output(["git","rev-parse","HEAD"],cwd=TREE).decode().strip()=="ad7f69ecc5af07baf45ac35b2c937fd5f99eced9"
EXTRA=TREE.parent/"failure-controls"
EXTRA.mkdir(exist_ok=True)
FAKE=EXTRA/"fakebin"
FAKE.mkdir(exist_ok=True)
def tool(name,source):
    p=FAKE/name; p.write_text(source); p.chmod(0o755)
tool("make",'''#!/usr/bin/python3
import os,sys
from pathlib import Path
args=sys.argv[1:]
d=Path(next(a.split("=",1)[1] for a in args if a.startswith("BUILD=")))
a=next((v.split("=",1)[1] for v in args if v.startswith("MM_ACC=")),"2")
if d.name=="reused" and os.environ.get("FAIL_REUSED")=="1":
    print("CONTROLLED valid reused build failed with 17",file=sys.stderr);sys.exit(17)
if a=="3": sys.exit(2)
(d/"test").mkdir(parents=True,exist_ok=True)
(d/"arm-llm").write_text("synthetic A="+a)
(d/"test/kernel_test").write_text("AdvSIMD matmul, A="+a)
''')
tool("aarch64-linux-gnu-gcc","#!/bin/bash\nexit 0\n")
tool("qemu-aarch64",'''#!/bin/bash
printf 'synthetic expected stdout\n'
echo 'forward calls: 255' >&2
exit "${REF_EXIT:-0}"
''')
tool("ssh","#!/bin/bash\nexit 0 # controlled no-op, no network\n")
tool("scp",'''#!/usr/bin/python3
import os,shutil,sys
a=[s for s in sys.argv[1:] if s!="-q"]
if len(a)>=2 and a[-2].startswith("pi:") and a[-2].endswith(".csv"):
    shutil.copyfile(os.environ["CSV_SOURCE"],a[-1])
''')
env=dict(os.environ,PATH=str(FAKE)+":"+os.environ["PATH"])
with (ROOT/"reviews/m05r2-failure-evidence.txt").open("w",buffering=1) as log:
    def run(args,cwd,extra=None):
        print("COMMAND: "+" ".join(map(str,args)),file=log)
        p=subprocess.run(list(map(str,args)),cwd=cwd,env=dict(env,**(extra or {})),capture_output=True,timeout=60)
        print(f"EXIT={p.returncode}\n{p.stdout.decode()}{p.stderr.decode()}",file=log)
        return p
    transitions=EXTRA/"transitions"
    transitions.mkdir(exist_ok=True)
    (transitions/"Makefile").write_text("MM_ACC ?= 2\n")
    for fail in ("0","1"):
        p=run(["bash",TREE/"tools/check_mm_params.sh"],transitions,{"FAIL_REUSED":fail})
        assert p.returncode==0
        print(f"PARAMETER_TEST_CONTROL fail-all-reused={fail}; SCRIPT_EXIT={p.returncode}",file=log)
    print("VERIFIED: all valid reused builds can fail while the new transition test reports success",file=log)

    board=EXTRA/"board"
    (board/"tools").mkdir(parents=True,exist_ok=True)
    (board/"build/ref").mkdir(parents=True,exist_ok=True)
    (board/"build/ref/run.c").write_text("// report achieved tok/s\n")
    for name in ("count_positions.sh","pi_ab_run.sh","pi_ab.sh","ab_summary.py"):
        shutil.copyfile(TREE/"tools"/name,board/"tools"/name)
    for status in ("0","37"):
        p=run(["bash","tools/count_positions.sh","255","controlled prompt"],board,{"REF_EXIT":status})
        assert p.returncode==0 and b"calls=255" in p.stdout
        print(f"COUNT_TOOL_CONTROL emulator-exit={status}; SCRIPT_EXIT={p.returncode}",file=log)
    print("VERIFIED: count_positions accepts reference emulator exit 37",file=log)

    for name in ("A","B"): (board/name).write_text("private dummy binary "+name)
    digest=hashlib.sha256(b"synthetic expected stdout\n").hexdigest()
    fields="pair,label,clock_before,clock_after,temp_before,temp_after,throttled_before,throttled_after,tok_s,wall_s,stdout_sha256,flag".split(",")
    for pairs in (10,1):
        data=EXTRA/f"pairs{pairs}.csv"
        with data.open("w",newline="") as f:
            w=csv.DictWriter(f,fieldnames=fields);w.writeheader()
            for pair in range(1,pairs+1):
                for name,rate in (("A",10),("B",11)):
                    w.writerow(dict(zip(fields,(pair,name,1400000000,1400000000,45,47,"0x0","0x0",rate,2,digest,"ok"))))
        p=run(["bash","tools/pi_ab_run.sh","controlled","A",board/"A","B",board/"B","10","255","controlled prompt"],board,
              {"CSV_SOURCE":str(data),"REF_EXIT":"0","PI":"pi"})
        assert p.returncode==0
        if pairs==1: assert b"INVALID A/B record" in p.stdout and b"keep rule: KEEP" not in p.stdout
        else: assert b"keep rule: KEEP B" in p.stdout
        print(f"BOARD_LAUNCHER_CONTROL pairs={pairs}; SCRIPT_EXIT={p.returncode}",file=log)
    print("VERIFIED: pi_ab_run returns success after ab_summary rejects the dataset",file=log)
    print("M05R2 FAILURE PROPAGATION PROBES COMPLETED",file=log)
