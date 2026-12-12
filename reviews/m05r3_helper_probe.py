"""Independent round-3 failure, prompt and real board-script controls; no network.

All fake remote commands run under a private HOME. sudo is replaced by an input
sink; no sysfs writes or physical hardware operations occur. Synthetic timings
are controls only, never performance evidence.
"""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys

ROOT=Path(__file__).resolve().parents[1]
TREE=Path(sys.argv[1]).resolve()
SHA="f1387f16b5f1a239f9ac2c40317fbfa1c28e6f45"
assert subprocess.check_output(["git","rev-parse","HEAD"],cwd=TREE).decode().strip()==SHA
WORK=TREE.parent/"helper-probes"
WORK.mkdir(exist_ok=True)
BIN=WORK/"bin"; BIN.mkdir(exist_ok=True)
HOME=WORK/"home"; HOME.mkdir(exist_ok=True)
CWD=WORK/"cwd"; (CWD/"tools").mkdir(parents=True,exist_ok=True)
def tool(name,source):
    path=BIN/name; path.write_text(source); path.chmod(0o755); return str(path)
for name in ("pi_ab_run.sh","ab_summary.py"):
    shutil.copyfile(TREE/"tools"/name,CWD/"tools"/name)
tool("fake_ssh",'''#!/usr/bin/python3
import os,subprocess,sys
from pathlib import Path
p=Path(os.environ["PRIVATE_ROOT"])
with (p/"remote.log").open("a") as f: f.write(repr(sys.argv)+"\\n")
n=1+int((p/"ssh.count").read_text()) if (p/"ssh.count").exists() else 1
(p/"ssh.count").write_text(str(n))
rc=subprocess.run(["bash","-c",sys.argv[-1]],env=dict(os.environ,HOME=str(p/"home"))).returncode
sys.exit(37 if os.environ.get("FAIL_SSH")==str(n) else rc)
''')
tool("fake_scp",'''#!/usr/bin/python3
import os,shutil,sys
from pathlib import Path
p=Path(os.environ["PRIVATE_ROOT"])
with (p/"remote.log").open("a") as f: f.write(repr(sys.argv)+"\\n")
n=1+int((p/"scp.count").read_text()) if (p/"scp.count").exists() else 1
(p/"scp.count").write_text(str(n))
args=[x for x in sys.argv[1:] if x!="-q"]
def local(x): return x.replace("pi:~",str(p/"home"),1) if x.startswith("pi:~") else x
shutil.copy(local(args[0]),local(args[1]))
sys.exit(37 if os.environ.get("FAIL_SCP")==str(n) else 0)
''')
# Intercept exactly the platform probes. The actual board script remains unchanged.
tool("cat",'''#!/usr/bin/python3
import os,sys
if len(sys.argv)==2 and sys.argv[1]=="/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor":
    print("ondemand")
else: os.execv("/bin/cat",["cat",*sys.argv[1:]])
''')
tool("sudo",'''#!/usr/bin/python3
import sys
sys.stdin.buffer.read()  # private input sink; intentionally no writes to sysfs
''')
tool("vcgencmd",'''#!/usr/bin/python3
import sys
print({"measure_clock":"frequency(48)=1400000000","measure_temp":"temp=45.0'C","get_throttled":"throttled=0x0"}[sys.argv[1]])
''')
# Deterministic synthetic wall time: host wall-clock corrections must not turn a
# prompt-transport control into an unrelated invalid-duration check.
tool("date",'''#!/usr/bin/python3
import os
from pathlib import Path
p=Path(os.environ["PRIVATE_ROOT"])/"synthetic-time"
n=int(p.read_text())+1 if p.exists() else 1
p.write_text(str(n))
print(f"{1000+n}.000000000")
''')
for label in ("A","B"):
    tool(label,'''#!/usr/bin/python3
import json,os,sys
from pathlib import Path
p=Path(os.environ["PRIVATE_ROOT"])
with (p/"argv.jsonl").open("a") as f: f.write(json.dumps(sys.argv)+"\\n")
print("controlled stdout")
print("achieved tok/s: "+("10" if Path(sys.argv[0]).name=="A" else "11"),file=sys.stderr)
''')
digest=hashlib.sha256(b"controlled stdout\n").hexdigest()[:16]
for label,prefix in (("ref","reference"),("eng","engine")):
    tool(label,f'''#!/usr/bin/python3
import os,sys
print("{prefix}_calls=255 steps="+sys.argv[1]+" sha={digest} prompt=control")
sys.exit(37 if os.environ.get("FAIL_{label.upper()}")=="1" else 0)
''')
env=dict(os.environ,PATH=str(BIN)+":"+os.environ["PATH"],PRIVATE_ROOT=str(WORK),
         SSH_CMD=str(BIN/"fake_ssh"),SCP_CMD=str(BIN/"fake_scp"),PI="pi",
         PI_AB_SRC=str(TREE/"tools/pi_ab.sh"),STAGE=str(WORK/"stage"),
         REF_COUNT_CMD=str(BIN/"ref"),ENG_COUNT_CMD=str(BIN/"eng"))

with (ROOT/"reviews/m05r3-helper-evidence.txt").open("w",buffering=1) as log:
    def note(s): print(s,file=log,flush=True); print(s,flush=True)
    def run(args,cwd=TREE,extra=None,expected=0):
        p=subprocess.run(list(map(str,args)),cwd=cwd,env=dict(env,**(extra or {})),capture_output=True,timeout=180)
        note("COMMAND: "+repr(list(map(str,args)))+f"\nEXIT={p.returncode}\n"+p.stdout.decode(errors="replace")+p.stderr.decode(errors="replace"))
        assert (p.returncode==0) if expected==0 else (p.returncode!=0)
        return p
    # Run each self-test at its public entry point, including its planted defects.
    for args in (("check_mm_params.sh","--self-test"),("count_positions.sh","--self-test"),
                 ("count_engine_calls.sh","--self-test"),("check_pi_ab_run.sh",),("check_pi_ab_run.sh","--mutants")):
        run(["bash",TREE/"tools"/args[0],*args[1:]])

    # Own synthetic make: isolate each failed valid reused build without relying on
    # the candidate's internal self-test or assertions. Fresh/reference builds succeed.
    make=tool("injected_make",'''#!/usr/bin/python3
import os,sys
from pathlib import Path
args=sys.argv[1:]
b=Path(next(a.split("=",1)[1] for a in args if a.startswith("BUILD=")))
a=next((v.split("=",1)[1] for v in args if v.startswith("MM_ACC=")),"2")
u=next((v.split("=",1)[1] for v in args if v.startswith("MM_UNROLL=")),"2")
p=Path(os.environ["PRIVATE_ROOT"])/"make.count"
if b.name=="reused":
    n=1+int(p.read_text()) if p.exists() else 1; p.write_text(str(n))
    if os.environ.get("FAIL_MAKE") in (str(n),"all") and a!="3": sys.exit(17)
if a=="3": sys.exit(2)
(b/"test").mkdir(parents=True,exist_ok=True)
(b/"arm-llm").write_text(a+":"+u)
(b/"test/kernel_test").write_text("AdvSIMD matmul, A="+a)
''')
    for fail in ("0","1","2","4","5","6","all"):
        (WORK/"make.count").unlink(missing_ok=True)
        run(["bash",TREE/"tools/check_mm_params.sh"],extra={"MAKE_CMD":make,"FAIL_MAKE":fail},expected=0 if fail=="0" else 1)
        note(f"INDEPENDENT_BUILD_FAILURE_CONTROL={fail}; expected rejection verified" if fail!="0" else "INDEPENDENT_BUILD_POSITIVE_CONTROL=passed")

    def reset():
        for n in ("ssh.count","scp.count","remote.log","argv.jsonl"):
            (WORK/n).unlink(missing_ok=True)
    def launch(prompt,extra=None,name="probe",la="A",lb="B",expected=0):
        reset()
        return run(["bash","tools/pi_ab_run.sh",name,la,BIN/"A",lb,BIN/"B","10","255",prompt],cwd=CWD,extra=extra,expected=expected)
    prompts=["Lily and Tom went to the big forest","Lily's little dog","two  spaces\tand tab",
             "first\nsecond\n\n",'$(touch "$HOME/INJECTED1")','`touch "$HOME/INJECTED2"`',
             "'; touch \"$HOME/INJECTED3\"; echo '",'"; touch "$HOME/INJECTED4"; echo "',
             r"a; | & > < \\ end"]
    for i,prompt in enumerate(prompts,1):
        launch(prompt)
        received=[json.loads(x) for x in (WORK/"argv.jsonl").read_text().splitlines()]
        assert len(received)==20 and all(a[a.index("-i")+1]==prompt for a in received)
        assert not list(HOME.rglob("INJECTED*"))
        note(f"ACTUAL_BOARD_SCRIPT_PROMPT_CONTROL={i}; all 20 engine argv prompts exact; no shell execution")
    for variable,numbers in (("FAIL_SSH",range(1,3)),("FAIL_SCP",range(1,6))):
        for number in numbers:
            launch("safe",extra={variable:str(number)},expected=1)
            note(f"INDEPENDENT_REMOTE_FAILURE_CONTROL={variable}:{number}; complete operation then exit37 rejected")
    for variable in ("FAIL_REF","FAIL_ENG"):
        launch("safe",extra={variable:"1"},expected=1)
        note(f"INDEPENDENT_COUNT_FAILURE_CONTROL={variable}; correct output then exit37 rejected")
    for name,la,lb in (("bad;name","A","B"),("probe","A B","B"),("probe","A",'B$(touch INJECTED)'),("probe","A'","B")):
        launch("safe",name=name,la=la,lb=lb,expected=1)
        assert not (WORK/"remote.log").exists()
        note("INDEPENDENT_INVALID_TOKEN_CONTROL=rejected before any remote operation")
    # Empty prompt is documented separately if the launcher's optional-argument
    # default substitutes it. Do not treat a defaulting choice as a kernel defect.
    launch("")
    first=json.loads((WORK/"argv.jsonl").read_text().splitlines()[0])
    note("EXPLICIT_EMPTY_PROMPT_RECEIVED="+repr(first[first.index("-i")+1]))
    note("M05R3 INDEPENDENT HELPER PROBES COMPLETED")
