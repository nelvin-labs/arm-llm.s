#!/usr/bin/env python3
"""Exact-commit, offline independent M06 validation in an isolated Linux checkout."""
from pathlib import Path
import hashlib, os, subprocess, sys, tempfile, time
ROOT=Path(__file__).resolve().parents[1]
SHA='1a33c6957921f86a59d29f749be7e7ad7424ef34'
PIN='350e04fe35433e6d2941dce5a1f53308f87058eb'
BASE='9403e58'
MODEL_SHA='cd590644d963867a2b6e5a1107f51fad663c41d79c149fbecbbb1f95fa81f49a'
scratch=Path(tempfile.mkdtemp(prefix='arm-llm-m06r2-review-'))
checkout=scratch/'checkout'
log=ROOT/'reviews/m06r2-candidate-evidence.txt'
with log.open('w',buffering=1) as f:
 def run(cmd,cwd=None):
  print('\n$ '+' '.join(map(str,cmd)),file=f,flush=True)
  result=subprocess.run(list(map(str,cmd)),cwd=cwd or checkout,stdout=f,stderr=subprocess.STDOUT,timeout=10800)
  print('EXIT='+str(result.returncode),file=f,flush=True)
  if result.returncode:raise RuntimeError('command failed: '+repr(cmd))
 print('REVIEW_SHA='+SHA+'\nSCRATCH='+str(scratch)+'\nSTART_UTC='+time.strftime('%Y-%m-%dT%H:%M:%SZ',time.gmtime()),file=f)
 model=ROOT/'reference/stories15M.bin'
 assert hashlib.sha256(model.read_bytes()).hexdigest()==MODEL_SHA
 run(['git','clone','--quiet','--shared','--no-checkout',ROOT,checkout],cwd=scratch)
 run(['git','checkout','--quiet','--detach',SHA])
 run(['git','clone','--quiet','--shared',ROOT/'reference/llama2.c',checkout/'reference/llama2.c'])
 run(['git','-C','reference/llama2.c','checkout','--quiet','--detach',PIN])
 os.symlink(model,checkout/'reference/stories15M.bin')
 run(['git','status','--porcelain'])
 assert subprocess.check_output(['git','rev-parse','HEAD'],cwd=checkout,text=True).strip()==SHA
 assert not subprocess.check_output(['git','diff',BASE,SHA,'--','src'],cwd=checkout)
 run(['uname','-a'])
 run(['python3','--version'])
 run(['aarch64-linux-gnu-gcc','--version'])
 run(['aarch64-linux-gnu-as','--version'])
 run(['qemu-aarch64','--version'])
 run(['make','clean'])
 run(['make','test'])
 run(['make','bench-bins'])
 run(['cmp','bench/m6/BUILDINFO-step1.txt','build/bench/m6/BUILDINFO.txt'])
 run(['cmp','bench/m6/qemu-outputs.txt','build/bench/m6/qemu-outputs.txt'])
 run(['aarch64-linux-gnu-readelf','-h','-lW','-d','build/arm-llm'])
 run(['aarch64-linux-gnu-nm','-u','build/arm-llm'])
 run(['sha256sum','build/arm-llm','reference/stories15M.bin','reference/llama2.c/tokenizer.bin'])
 run(['make','BUILD=build/repro','build'])
 run(['cmp','build/arm-llm','build/repro/arm-llm'])
 cmd=['python3','tools/m6_summary.py','bench/m6/full1','bench/m6/qemu-outputs.txt','bench/m6/BUILDINFO-step1.txt']
 print('\n$ '+' '.join(cmd)+' | cmp - bench/m6/summary.txt',file=f,flush=True)
 report=subprocess.check_output(cmd,cwd=checkout)
 assert report==(checkout/'bench/m6/summary.txt').read_bytes()
 print('EXIT=0; SUMMARY_BYTE_IDENTICAL',file=f,flush=True)
 cmd=['python3','tools/m6_summary.py','bench/m6/pilot/pilot1','bench/m6/qemu-outputs.txt','bench/m6/BUILDINFO-step1.txt']
 print('\n$ '+' '.join(cmd)+' (byte comparison against bench/m6/pilot/summary.md)',file=f,flush=True)
 report=subprocess.check_output(cmd,cwd=checkout)
 assert report==(checkout/'bench/m6/pilot/summary.md').read_bytes()
 print('EXIT=0; PILOT_SUMMARY_BYTE_IDENTICAL',file=f,flush=True)
 run(['git','status','--porcelain'])
 print('ALL_CHECKS_PASSED\nEND_UTC='+time.strftime('%Y-%m-%dT%H:%M:%SZ',time.gmtime()),file=f,flush=True)
print(log)
