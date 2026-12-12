#!/usr/bin/env python3
from pathlib import Path
import subprocess,sys
root=Path(__file__).resolve().parents[1]
with (root/'reviews/m06-adversarial-evidence.txt').open('w') as f:
 for cmd in [['python3','reviews/m06-independent-audit.py'],['bash','reviews/m06-board-probes.sh'],['python3','reviews/m06-qemu-probes.py']]:
  print('$ '+' '.join(cmd),file=f,flush=True)
  result=subprocess.run(cmd,cwd=root,stdout=f,stderr=subprocess.STDOUT)
  print('EXIT='+str(result.returncode),file=f,flush=True)
  if result.returncode:sys.exit(result.returncode)
print(root/'reviews/m06-adversarial-evidence.txt')
