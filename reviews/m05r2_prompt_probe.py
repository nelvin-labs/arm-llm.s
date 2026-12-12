"""Exercise remote-command quoting with a PRIVATE local shell standing in for SSH.
No network. Every interpreted ~/m5 path is redirected into the private fixture.
"""
from pathlib import Path
import os
import subprocess
import sys
ROOT=Path(__file__).resolve().parents[1]
TREE=Path(sys.argv[1]).resolve()
EXTRA=TREE.parent/"failure-controls"
FAKE=EXTRA/"fakebin"
BOARD=EXTRA/"board"
REMOTE=EXTRA/"private-remote"
(REMOTE/"ab").mkdir(parents=True,exist_ok=True)
assert (FAKE/"scp").is_file(),"Run failure probe first"
for name in ("pi_ab.sh","ab/A","ab/B"):
    p=REMOTE/name;p.write_text("#!/bin/bash\nexit 0\n");p.chmod(0o755)
ssh=FAKE/"ssh"
original=ssh.read_bytes()
ssh.write_text('''#!/usr/bin/python3
import os,subprocess,sys
from pathlib import Path
root=Path(os.environ["PRIVATE_REMOTE"]).resolve()
assert "failure-controls/private-remote" in str(root)
cmd=sys.argv[-1].replace("~/m5",str(root))
assert str(root) in cmd
sys.exit(subprocess.run(["bash","-c",cmd],cwd=root).returncode)
''')
ssh.chmod(0o755)
marker=REMOTE/"prompt-was-executed.txt"
env=dict(os.environ,PATH=str(FAKE)+":"+os.environ["PATH"],PRIVATE_REMOTE=str(REMOTE),CSV_SOURCE=str(EXTRA/"pairs10.csv"),REF_EXIT="0",PI="pi")
try:
    with (ROOT/"reviews/m05r2-prompt-evidence.txt").open("w",buffering=1) as log:
        for label,prompt,want in (("positive","controlled prompt",0),("apostrophe","Lily's little dog",2),
             ("shell-marker",f"'; printf CONTROLLED > {marker}; #",0)):
            args=["bash","tools/pi_ab_run.sh","controlled","A",str(BOARD/"A"),"B",str(BOARD/"B"),"10","255",prompt]
            print(f"COMMAND: private SSH-shell control; prompt-case={label}; prompt={prompt!r}",file=log)
            p=subprocess.run(args,cwd=BOARD,env=env,capture_output=True,timeout=60)
            print(f"EXIT={p.returncode}\n{p.stdout.decode()}{p.stderr.decode()}",file=log)
            assert p.returncode==want
            if label!="shell-marker": assert not marker.exists()
        assert marker.read_text()=="CONTROLLED"
        print("VERIFIED: prompt text became a shell command; marker created only in private remote fixture",file=log)
        print("M05R2 PROMPT QUOTING PROBE COMPLETED",file=log)
finally:
    ssh.write_bytes(original)
    ssh.chmod(0o755)
