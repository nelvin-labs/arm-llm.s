#!/usr/bin/env python3
from pathlib import Path
import subprocess, time, sys
ROOT=Path(__file__).resolve().parents[1]
SHA='1a33c6957921f86a59d29f749be7e7ad7424ef34'
log=ROOT/'reviews/m06r2-tool-evidence.txt'
resume='--resume-boundaries' in sys.argv
with log.open('a' if resume else 'w',buffering=1) as out:
    def run(cmd):
        print('\n$ '+' '.join(cmd),file=out,flush=True)
        r=subprocess.run(cmd,cwd=ROOT,stdout=out,stderr=subprocess.STDOUT,timeout=1800)
        print('EXIT='+str(r.returncode),file=out,flush=True)
        assert r.returncode==0,cmd
    assert subprocess.check_output(['git','rev-parse','HEAD'],cwd=ROOT,text=True).strip()==SHA
    assert not subprocess.check_output(['git','diff','--','tools','src','tests'],cwd=ROOT)
    print('SHA='+SHA+'\nSTART_UTC='+time.strftime('%Y-%m-%dT%H:%M:%SZ',time.gmtime()),file=out,flush=True)
    if resume:print('REVIEWER_FIXTURE_CORRECTION: G2 schedule and CSV modes now both G2; resuming affected checks.',file=out,flush=True)
    if not resume:
        run(['python3','tools/m6_trace.py','--self-test'])
        run(['python3','tools/m6_summary.py','--self-test'])
        run(['python3','reviews/m06r2-independent-audit.py'])
        run(['python3','reviews/m06r2-qemu-probes.py'])
        run(['bash','reviews/m06r2-board-probes.sh'])
    run(['python3','reviews/m06r2-boundary-probes.py'])
    for i in range(6):
        print('REPEAT='+str(i+1),file=out,flush=True)
        run(['bash','tools/check_pi_m6.sh'])
    run(['bash','tools/check_pi_m6.sh','--mutants'])
    print('ALL_TOOL_CHECKS_PASSED\nEND_UTC='+time.strftime('%Y-%m-%dT%H:%M:%SZ',time.gmtime()),file=out,flush=True)
print(log)
