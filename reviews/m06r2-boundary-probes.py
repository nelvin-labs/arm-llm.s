#!/usr/bin/env python3
"""Directed independent boundary checks, with a complete healthy fixture."""
from pathlib import Path
import csv, io, sys, tempfile
ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT/'tools'))
import m6_summary as summary
import m6_trace

def row(fields):
    def change(files):
        lines=list(csv.reader(io.StringIO(files['a.csv'])))
        for key,value in fields.items():lines[1][summary.HEADER.index(key)]=str(value)
        buf=io.StringIO();csv.writer(buf,lineterminator='\n').writerows(lines);files['a.csv']=buf.getvalue()
    return change

def g2(files):
    files['schedule.txt']=files['schedule.txt'].replace('perf:G1','perf:G2')
    files['p.csv']=files['p.csv'].replace(',perf:G1,',',perf:G2,')
    events=['cycles:u']+['armv8_cortex_a53/'+v+'/u' for v in ('bus_access','mem_access','l1d_tlb_refill','br_mis_pred','l1i_cache_refill')]
    for key in list(files):
        if key.endswith('.perf'):files[key]=''.join('1000,,'+ev+',5,100.00,,\n' for ev in events)

def perf_change(old,new):
    def change(files):
        g2(files)
        key='p/c-acc-r01.perf';assert old in files[key]
        files[key]=files[key].replace(old,new,1)
    return change

cases=[
 ('healthy',None,True,''),
 ('clock-inside-1MHz',row({'clock_after':1400999999}),True,''),
 ('clock-exactly-1MHz-unflagged',row({'clock_after':1401000000}),False,'does not match its probes'),
 ('clock-exactly-1MHz-flagged',row({'clock_after':1401000000,'flag':'clock-changed;clock-not-nominal'}),True,''),
 ('constant-1MHz-low-unflagged',row({'clock_before':1399000000,'clock_after':1399000000}),False,'does not match its probes'),
 ('constant-1MHz-low-flagged',row({'clock_before':1399000000,'clock_after':1399000000,'flag':'clock-not-nominal'}),True,''),
 ('zero-throttle-padding',row({'throttled_before':'0x00000','throttled_after':'0x00000'}),True,''),
 ('uppercase-throttle-flagged',row({'throttled_before':'0xA','flag':'throttled=0xA/0x0'}),True,''),
 ('negative-cpu-percent',row({'cpu_pct':'-1'}),False,'no valid rate'),
 ('fractional-fault-count',row({'major_faults':'0.5'}),False,'no valid rate'),
 ('zero-rss',row({'max_rss_kb':'0'}),False,'no valid rate'),
 ('flagged-nan-wall',row({'clock_after':1200000000,'flag':'clock-changed;clock-not-nominal','wall_s':'nan'}),False,'impossible field'),
 ('G2-healthy',g2,True,''),
 ('G2-missing',perf_change('1000,,armv8_cortex_a53/bus_access/u,5,100.00,,\n',''),False,'missing from group G2'),
 ('G2-runtime-nan',perf_change('cycles:u,5,','cycles:u,nan,'),False,'no valid running time'),
 ('G2-runtime-negative',perf_change('cycles:u,5,','cycles:u,-1,'),False,'no valid running time'),
 ('G2-percent-inf',perf_change('cycles:u,5,100.00','cycles:u,5,inf'),False,'no valid running time'),
 ('G2-normalized-duplicate',perf_change('1000,,cycles:u,5,100.00,,\n','1000,,cycles:u,5,100.00,,\n1000,,cycles,5,100.00,,\n'),False,'duplicate perf event'),
]
with tempfile.TemporaryDirectory(prefix='m06r2-boundary-') as tmp:
    for name,mutate,accepted,reason in cases:
        root=Path(tmp)/name/'session';q=summary._make_session(str(root),mutate)
        cells,probs=summary.load(str(root),summary.read_qemu(q))
        assert bool(probs)!=accepted,(name,probs)
        if reason:assert any(reason in msg for msg in probs),(name,probs)
        if accepted:summary.report(cells,summary.read_qemu(q),'')
        print('PROBE boundary '+name+': '+('ACCEPTED' if accepted else 'REFUSED for '+reason))
for value in (-1,0,999999999999999):
    text=m6_trace.synth();first=next(v for v in text.splitlines() if v.startswith('trace: sample 0 '))
    text=text.replace(first,first.rsplit(' ',1)[0]+' '+str(value))
    try:m6_trace.parse(text)
    except m6_trace.TraceError:print('PROBE trace sample index '+str(value)+': TraceError')
    else:raise AssertionError(value)
print('INDEPENDENT_BOUNDARY_PROBES_PASSED')
