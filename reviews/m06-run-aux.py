#!/usr/bin/env python3
from pathlib import Path
import subprocess,sys
root=Path(__file__).resolve().parents[1]
commands=[['python3','tools/m6_summary.py','--self-test'],['bash','tools/check_pi_m6.sh'],['bash','tools/check_pi_m6.sh','--mutants']]
log=root/'reviews/m06-aux-evidence.txt'
with log.open('w') as f:
 for cmd in commands:
  print('$ '+' '.join(cmd),file=f,flush=True)
  result=subprocess.run(cmd,cwd=root,stdout=f,stderr=subprocess.STDOUT)
  print('EXIT='+str(result.returncode),file=f,flush=True)
  if result.returncode:sys.exit(result.returncode)
print(log)
