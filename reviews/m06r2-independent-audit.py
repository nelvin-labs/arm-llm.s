#!/usr/bin/env python3
"""Independent M06 review probes; dev-only, no production writes or board access."""
from pathlib import Path
import csv, hashlib, math, re, statistics, subprocess, sys, tempfile
ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT/'tools'))
import m6_summary as summary
import m6_trace

def actual_records():
    session=ROOT/'bench/m6/full1'
    rows=[d for p in sorted(session.glob('*.csv')) for d in csv.DictReader(p.open())]
    problems=[]
    groups={
        'perf:G1':{'cycles','instructions','l1d_cache_refill','l1d_cache','l2d_cache','l2d_cache_refill'},
        'perf:G2':{'cycles','bus_access','mem_access','l1d_tlb_refill','br_mis_pred','l1i_cache_refill'},
    }
    for d in rows:
        stem=session/d['cell']/(d['label']+'-r'+d['round'].zfill(2))
        rates=re.findall(r'^achieved tok/s:\s*([0-9.]+)$',Path(str(stem)+'.err').read_text(),re.M)
        if len(rates)!=1 or float(rates[0])!=float(d['tok_s']):problems.append(('rate',str(stem)))
        if d['mode']=='run':
            t=Path(str(stem)+'.time').read_text().strip().splitlines()[-1].split()
            for k,v in zip(['user_s','sys_s','cpu_pct','max_rss_kb','major_faults','minor_faults','vol_cs','invol_cs'],t[1:]):
                if float(v.rstrip('%'))!=float(d[k]):problems.append(('time',str(stem),k))
        else:
            events={}
            for row in csv.reader(Path(str(stem)+'.perf').open()):
                if not row or row[0].startswith('#'):continue
                event=re.sub(r'^armv8_cortex_a53/(.*)/u$|^(.*):u$',lambda m:m.group(1) or m.group(2),row[2])
                if event in events or float(row[4])!=100 or not math.isfinite(float(row[0])):problems.append(('perf value',str(stem),event))
                events[event]=float(row[0])
            if set(events)!=groups[d['mode']]:problems.append(('perf events',str(stem)))
        if d['flag']=='ok' and (abs(int(d['clock_before'])-int(d['clock_after']))>=1000000 or any(int(d[k],16)!=0 for k in ('throttled_before','throttled_after'))):
            problems.append(('flag',str(stem)))
    trace_metrics=[]
    position_metrics={}
    for d in rows:
        if not d['label'].endswith('-trace'):continue
        text=(session/d['cell']/(d['label']+'-r'+d['round'].zfill(2)+'.err')).read_text()
        forwards=[tuple(map(int,x)) for x in re.findall(r'^trace: fwd (\d+) (\d+) (\d+)$',text,re.M)]
        samples=[tuple(map(int,x)) for x in re.findall(r'^trace: sample (\d+) (\d+) (\d+)$',text,re.M)]
        position_metrics[(d['cell'],d['label'],d['round'])]=[(e-b)/1e6 for _,b,e in forwards]
        entry=int(re.search(r'^trace: entry_ns (\d+)$',text,re.M)[1])
        n=len(forwards);p=samples[0][2]
        assert n=={'w1':64,'w2':255,'w3':255}[d['cell'].split('-')[1]]
        assert p=={'w1':5,'w2':10,'w3':129}[d['cell'].split('-')[1]]
        assert len(samples)==n-p+1
        assert [x[0] for x in forwards]==list(range(n))
        assert [x[0] for x in samples]==list(range(len(samples)))
        for i,(j,stamp,k) in enumerate(samples):
            assert k==p+j and forwards[k-1][2]<=stamp and (k==n or stamp<=forwards[k][1])
        trace_metrics.append((d,(forwards[0][1]-entry)/1e6,(samples[0][1]-entry)/1e6,p*1e9/(forwards[p-1][2]-forwards[0][1]),(n-p)*1e9/(forwards[-1][2]-forwards[p-1][2])))
    overhead=[]
    for cell in sorted({d['cell'] for d,_a,_b,_c,_e in trace_metrics}):
        for label in [b+'-trace' for b in summary.BUILDS]:
            ts=[v for v in trace_metrics if v[0]['cell']==cell and v[0]['label']==label]
            actual=statistics.median(float(v[0]['tok_s']) for v in ts)
            comparison=statistics.median(float(d['tok_s']) for d in rows if d['cell']==cell[2:] and d['label']==label[:-6])
            overhead.append(100*(actual-comparison)/comparison)
    print('TRACE independent checks:',len(trace_metrics),'traces; overhead range pct',min(overhead),max(overhead))
    published=(ROOT/'bench/m6/summary.txt').read_text()
    phase_lines=0
    for cell in sorted({v[0]['cell'] for v in trace_metrics}):
        workload=cell.split('-')[1]
        n={'w1':64,'w2':255,'w3':255}[workload];p={'w1':5,'w2':10,'w3':129}[workload]
        for label in [b+'-trace' for b in summary.BUILDS]:
            ts=[v for v in trace_metrics if v[0]['cell']==cell and v[0]['label']==label]
            actual=statistics.median(float(v[0]['tok_s']) for v in ts)
            comparison=statistics.median(float(d['tok_s']) for d in rows if d['cell']==cell[2:] and d['label']==label[:-6])
            ov='%+.2f%%'%(100*(actual-comparison)/comparison)
            line='%-17s %4d %4d %10.2f %10.2f %11.3f %11.3f %12s'%(label,n,p,*[statistics.median(v[k] for v in ts) for k in (1,2,3,4)],ov)
            assert line in published, ('phase table mismatch',cell,line)
            cols=[]
            for pos in (0,31,63,127,191,254):
                cols.append('%7.2f'%statistics.median(position_metrics[(cell,label,v[0]['round'])][pos] for v in ts) if pos<n else '      -')
            position_line='  %-17s %s'%(label,' '.join(cols))
            assert position_line in published, ('per-position mismatch',cell,position_line)
            phase_lines+=1
    print('PHASE independent comparisons:',phase_lines,'published phase-table and 24 per-position rows match')

    print('ACTUAL:',len(rows),'rows; raw stderr/time/perf-set/flag discrepancies =',len(problems),problems[:5])
    for cache in ('warm','cold'):
        for w in ('w1','w2','w3'):
            rates={b:statistics.median(float(d['tok_s']) for d in rows if d['cell']==w+'-'+cache and d['label']==b) for b in summary.BUILDS}
            print('RATES',cache,w,rates,'neon/O2',rates['asm-neon']/rates['c-acc'],'neon/Ofast',rates['asm-neon']/rates['c-fast'])
    assert len(rows)==432 and not problems

def mutate_row(files,changes,all_rows=False):
    lines=list(csv.reader(files['a.csv'].splitlines()))
    for line in lines[1:] if all_rows else lines[1:2]:
        for key,value in changes.items():line[summary.HEADER.index(key)]=str(value)
    files['a.csv']='\n'.join(','.join(row) for row in lines)+'\n'

def parser_probes():
    tests={
        'control':None,
        'throttled_but_marked_ok':lambda f:mutate_row(f,{'throttled_before':'0x1','throttled_after':'0x1'}),
        'clock_changed_but_marked_ok':lambda f:mutate_row(f,{'clock_after':1200000000}),
        'infinite_rate':lambda f:mutate_row(f,{'tok_s':'inf'},True),
        'nan_wall_time':lambda f:mutate_row(f,{'wall_s':'nan'},True),
        'negative_RSS':lambda f:mutate_row(f,{'max_rss_kb':-1},True),
        'nan_temperature':lambda f:mutate_row(f,{'temp_before':'nan'},True),
        'missing_perf_event_all_runs':lambda f:[f.__setitem__(k,'\n'.join(x for x in v.splitlines() if ',instructions:u,' not in x)+'\n') for k,v in list(f.items()) if k.endswith('.perf')],
        'duplicate_perf_cycles':lambda f:[f.__setitem__(k,v+'99999,,cycles:u,5,100.00,,\n') for k,v in list(f.items()) if k.endswith('.perf')],
    }
    with tempfile.TemporaryDirectory(prefix='m06-review-parser-') as tmp:
        for name,mutate in tests.items():
            root=Path(tmp)/name/'session'
            def prepare(files):
                # Round 2 already provides the complete six-event G1 fixture.
                if mutate:mutate(files)
            q=summary._make_session(str(root),prepare)
            cells,probs=summary.load(str(root),summary.read_qemu(q))
            try:
                report=summary.report(cells,summary.read_qemu(q),'') if not probs else ''
                print('PROBE',name,'ACCEPTED' if not probs else 'REFUSED',repr(probs[:2]),'nonfinite_output=',bool(re.search(r'\b(?:nan|inf)\b',report)))
                assert bool(probs)==(name!='control'), (name,probs)
                expected={'throttled_but_marked_ok':'does not match its probes','clock_changed_but_marked_ok':'does not match its probes',
                          'missing_perf_event_all_runs':'missing from group G1','duplicate_perf_cycles':'duplicate perf event',
                          'nan_wall_time':'impossible field','nan_temperature':'impossible field',
                          'infinite_rate':'no valid rate','negative_RSS':'no valid rate'}
                if name in expected:assert any(expected[name] in msg for msg in probs),(name,probs)
                assert not re.search(r'\b(?:nan|inf)\b',report)
            except Exception as e:raise AssertionError(('PROBE CRASH',name,type(e).__name__,str(e))) from e
        real=m6_trace.synth()
        first=next(x for x in real.splitlines() if x.startswith('trace: sample 0 '))
        real=real.replace(first,first.rsplit(' ',1)[0]+' 999')
        try:m6_trace.parse(real)
        except m6_trace.TraceError as e:print('TRACE sample-index-999: TraceError',str(e))
        else:raise AssertionError('sample index 999 accepted')

if __name__=='__main__':
    actual_records()
    parser_probes()
