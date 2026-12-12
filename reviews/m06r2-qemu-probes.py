#!/usr/bin/env python3
"""Isolated status-propagation control for the QEMU benchmark checker."""
from pathlib import Path
import os, subprocess, sys, tempfile
ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT/'tools'))
import m6_trace
with tempfile.TemporaryDirectory(prefix='m06-qemu-probe-') as tmp:
    d=Path(tmp); (d/'bin').mkdir(); (d/'prompts').mkdir(); (d/'broken-tools').mkdir()
    fixture=d/'fixture'; fixture.write_text('fixture stdout\n')
    for w in ('w1','w2','w3'):(d/'prompts'/(w+'.txt')).write_text('prompt')
    fake=d/'qemu'
    fake.write_text('#!/usr/bin/python3\nimport sys\nsys.stdout.write('+repr(fixture.read_text())+')\nsys.stderr.write('+repr(m6_trace.synth(n=8,p=3,ptok=3))+')\n')
    fake.chmod(0o755)
    sha=d/'broken-tools/sha256sum';sha.write_text('#!/bin/sh\necho simulated-sha-failure >&2\nexit 7\n');sha.chmod(0o755)
    cmd=['bash',str(ROOT/'tools/m6_qemu_check.sh'),str(d/'bin'),'model','tokenizer',str(d/'prompts'),str(fixture)]
    for broken in (False,True):
        env=dict(os.environ,QEMU=str(fake))
        if broken:env['PATH']=str(d/'broken-tools')+':'+env['PATH']
        r=subprocess.run(cmd,env=env,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True)
        rows=[l.split() for l in (d/'bin/qemu-outputs.txt').read_text().splitlines() if l and not l.startswith('#')]
        bad=sum(len(row)!=5 for row in rows)
        print('PROBE qemu-check '+('sha-failure' if broken else 'healthy')+': exit='+str(r.returncode)+' malformed-output-rows='+str(bad)+' claimed-pass='+str('bench-check passed' in r.stdout))
        assert (r.returncode!=0 if broken else r.returncode==0) and bad==0,r.stdout
        if broken:assert 'hashing the c-acc stdout failed' in r.stdout and 'bench-check passed' not in r.stdout,r.stdout
