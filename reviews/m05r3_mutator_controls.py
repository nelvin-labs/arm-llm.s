"""Canonical mutator setup refusal and one positive healthy-control/mutant run."""
from pathlib import Path
import os
import subprocess
import sys
ROOT=Path(__file__).resolve().parents[1]
TREE=Path(sys.argv[1]).resolve()
EXTRA=TREE.parent/"canonical-mutator-controls"
EXTRA.mkdir(exist_ok=True)
with (ROOT/"reviews/m05r3-mutator-controls.txt").open("w",buffering=1) as log:
    def run(models,scratch,expected):
        args=["python3",TREE/"tools/mutation_test.py",TREE,models,scratch]
        print("COMMAND: MUTANTS_ONLY=25 "+" ".join(map(str,args)),file=log)
        p=subprocess.run(list(map(str,args)),cwd=TREE,env=dict(os.environ,MUTANTS_ONLY="25",MUTATION_JOBS="1"),
                         stdout=log,stderr=subprocess.STDOUT,timeout=1200)
        print("EXIT="+str(p.returncode),file=log)
        assert p.returncode==expected
    run(EXTRA/"missing-models",EXTRA/"missing-scratch",2)
    run(TREE/"build/test/models",EXTRA/"one-mutant",0)
    print("M05R3 CANONICAL MUTATOR CONTROLS COMPLETED",file=log)
