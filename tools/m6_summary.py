#!/usr/bin/env python3
"""Validate a Milestone 6 board session and write its summary (dev tool; PLAN.md, M6).

    m6_summary.py <session-dir> <qemu-outputs.txt> [<buildinfo.txt>]
    m6_summary.py --self-test

<session-dir> is a session fetched by tools/pi_m6_run.sh: schedule.txt, one <cell>.csv
per cell, and <cell>/<label>-rNN.{err,time,perf}. <qemu-outputs.txt> comes from
tools/m6_qemu_check.sh (workload build N P stdout-sha256).

Nothing is repaired or guessed. The session is refused (exit 1, every problem listed)
if any of these fail:
  - every scheduled cell has its CSV, with the exact header, every (round, label) once,
    in the scheduled Latin-square order, and no unexpected rows or labels
  - every engine run exited 0; every measurement is finite and possible: a positive rate
    and wall time, non-negative integer counts, CPU time within the wall time, a
    temperature in 0-100 C, a hexadecimal throttle word (review M06-01)
  - each run's flag is the one its own probes imply (exit status, a clock change of 1 MHz
    or more, a clock 1 MHz or more off 1.4 GHz, throttle bits), so a flagging defect
    on the board cannot pass a throttled or down-clocked run as unflagged (M06-05)
  - at least ceil(0.8 * rounds) runs per (cell, build) are unflagged
  - each build's stdout is identical in every run of a workload, equals its QEMU output
    (determinism), and a traced build's equals its unmodified build's
  - every trace passes tools/m6_trace.py, with the same N and P as under QEMU
  - every perf record has exactly the six events of its group, each once, as a
    non-negative integer count, with a positive running time, counted 100 % of the time
    (no multiplexing, no <not counted>) (M06-04)
Speed ratios are printed only between builds that executed the same positions (N).
"""
import csv
import glob
import math
import os
import re
import statistics as st
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import m6_trace  # noqa: E402

HEADER = ('cell,mode,cache,round,label,clock_before,clock_after,temp_before,temp_after,throttled_before,'
          'throttled_after,exit,tok_s,wall_s,max_rss_kb,major_faults,minor_faults,user_s,sys_s,cpu_pct,'
          'vol_cs,invol_cs,stdout_sha256,flag').split(',')
NAME = re.compile(r'^[A-Za-z0-9._-]+$')
BUILDS = ['c-acc', 'c-fast', 'asm-scalar', 'asm-neon']
POSITIONS = [0, 31, 63, 127, 191, 254]
NOMINAL_HZ = 1400000000          # BCM2837B0 ARM clock (CLAUDE.md)
CLOCK_TOL_HZ = 1000000           # the board script's clock-change threshold
CPU_TOL_S = 0.05                 # /usr/bin/time rounds to 0.01 s
# The event groups tools/pi_m6_bench.sh schedules, by normalized name.
GROUPS = {
    'G1': {'cycles', 'instructions', 'l1d_cache_refill', 'l1d_cache', 'l2d_cache', 'l2d_cache_refill'},
    'G2': {'cycles', 'bus_access', 'mem_access', 'l1d_tlb_refill', 'br_mis_pred', 'l1i_cache_refill'},
}


class Refused(Exception):
    pass


def fin(x):
    """A finite float; ValueError otherwise (nan, inf, NA, text)."""
    v = float(x)
    if not math.isfinite(v):
        raise ValueError(x)
    return v


def count(x):
    """A non-negative integer written as plain digits; ValueError otherwise."""
    if not re.fullmatch(r'[0-9]+', x):
        raise ValueError(x)
    return int(x)


def expected_flag(d):
    """The flag tools/pi_m6_bench.sh must have written, derived from the run's probes."""
    parts = []
    if d['exit'] != 0:
        parts.append('exit=%d' % d['exit'])
    if abs(d['clock_before'] - d['clock_after']) >= CLOCK_TOL_HZ:
        parts.append('clock-changed')
    if max(abs(d['clock_before'] - NOMINAL_HZ), abs(d['clock_after'] - NOMINAL_HZ)) >= CLOCK_TOL_HZ:
        parts.append('clock-not-nominal')
    if int(d['throttled_before'], 16) or int(d['throttled_after'], 16):
        parts.append('throttled=%s/%s' % (d['throttled_before'], d['throttled_after']))
    return ';'.join(parts) or 'ok'


def base(label):
    return label[:-6] if label.endswith('-trace') else label


def med(xs):
    return st.median(xs) if xs else float('nan')


def read_schedule(path):
    cells = []
    with open(path, encoding='utf-8') as f:
        for line in f:
            fl = line.split()
            if not fl or fl[0].startswith('#'):
                continue
            if len(fl) < 7:
                raise Refused('schedule: short line: ' + line.strip())
            cell, mode, cache, pfile, steps, rounds = fl[:6]
            cells.append({'cell': cell, 'mode': mode, 'cache': cache, 'workload': pfile.rsplit('.', 1)[0],
                          'steps': int(steps), 'rounds': int(rounds), 'labels': fl[6:]})
    if not cells:
        raise Refused('schedule: no cells')
    return cells


def read_qemu(path):
    q = {}
    with open(path, encoding='utf-8') as f:
        for line in f:
            if line.startswith('#') or not line.strip():
                continue
            w, b, n, p, sha = line.split()
            q[(w, b)] = {'N': int(n), 'P': int(p), 'sha': sha}
    return q


def load(session, qemu):
    probs = []
    cells = read_schedule(os.path.join(session, 'schedule.txt'))
    names = {c['cell'] for c in cells}
    for extra in sorted(glob.glob(os.path.join(session, '*.csv'))):
        if os.path.basename(extra)[:-4] not in names:
            probs.append('unexpected record %s (not in the schedule)' % os.path.basename(extra))
    shas = {}       # (workload, build) -> set of board stdout hashes
    for c in cells:
        c['rows'], c['traces'], c['perf'] = [], {}, {}
        path = os.path.join(session, c['cell'] + '.csv')
        if not os.path.isfile(path):
            probs.append('%s: no CSV (cell incomplete)' % c['cell'])
            continue
        with open(path, newline='', encoding='utf-8') as f:
            rows = list(csv.reader(f))
        if not rows or rows[0] != HEADER:
            probs.append('%s: wrong CSV header' % c['cell'])
            continue
        k = len(c['labels'])
        want = [(r, c['labels'][(i + r - 1) % k]) for r in range(1, c['rounds'] + 1) for i in range(k)]
        got = []
        for row in rows[1:]:
            if len(row) != len(HEADER):
                probs.append('%s: malformed row %s' % (c['cell'], row))
                continue
            d = dict(zip(HEADER, row))
            # Every row's board metadata must be valid, flagged or not (review M06-01).
            try:
                d['round'] = count(d['round'])
                d['exit'] = count(d['exit'])
                for fld in ('clock_before', 'clock_after'):
                    d[fld] = count(d[fld])
                for fld in ('temp_before', 'temp_after'):
                    d[fld] = fin(d[fld])
                    if not 0 < d[fld] < 100:
                        raise ValueError(fld)
                for fld in ('throttled_before', 'throttled_after'):
                    if not re.fullmatch(r'0x[0-9a-fA-F]+', d[fld]):
                        raise ValueError(fld)
                d['wall_s'] = fin(d['wall_s'])
                if not d['wall_s'] > 0:
                    raise ValueError('wall_s')
            except ValueError:
                probs.append('%s: non-numeric or impossible field in %s' % (c['cell'], row))
                continue
            if (d['cell'], d['mode'], d['cache']) != (c['cell'], c['mode'], c['cache']):
                probs.append('%s: row belongs to %s/%s/%s' % (c['cell'], d['cell'], d['mode'], d['cache']))
            got.append((d['round'], d['label']))
            if d['exit'] != 0:
                probs.append('%s: %s round %d exited %d' % (c['cell'], d['label'], d['round'], d['exit']))
            want_flag = expected_flag(d)
            if d['flag'] != want_flag:
                probs.append('%s: %s round %d: flag "%s" does not match its probes (expected "%s")' % (
                    c['cell'], d['label'], d['round'], d['flag'], want_flag))
            d['ok'] = d['flag'] == 'ok' and want_flag == 'ok'
            if d['ok']:
                try:
                    d['tok_s'] = fin(d['tok_s'])
                    if not d['tok_s'] > 0:
                        raise ValueError('tok_s')
                    if c['mode'] == 'run':
                        for fld in ('max_rss_kb', 'major_faults', 'minor_faults', 'vol_cs', 'invol_cs'):
                            d[fld] = count(d[fld])
                        for fld in ('user_s', 'sys_s', 'cpu_pct'):
                            d[fld] = fin(d[fld])
                            if d[fld] < 0:
                                raise ValueError(fld)
                        if d['max_rss_kb'] == 0 or d['user_s'] + d['sys_s'] > d['wall_s'] + CPU_TOL_S:
                            raise ValueError('rss or cpu time')
                except ValueError:
                    probs.append('%s: %s round %d has no valid rate or time record' % (c['cell'], d['label'], d['round']))
                    d['ok'] = False
            shas.setdefault((c['workload'], base(d['label'])), set()).add(d['stdout_sha256'])
            c['rows'].append(d)
        if got != want:
            probs.append('%s: runs are not the scheduled rounds x labels in Latin-square order' % c['cell'])
        need = math.ceil(0.8 * c['rounds'])
        for lab in c['labels']:
            n_ok = sum(1 for d in c['rows'] if d['label'] == lab and d['ok'])
            if n_ok < need:
                probs.append('%s: %s has %d unflagged runs, needs %d' % (c['cell'], lab, n_ok, need))
        for d in c['rows']:
            stem = os.path.join(session, c['cell'], '%s-r%02d' % (d['label'], d['round']))
            if d['label'].endswith('-trace'):
                try:
                    with open(stem + '.err', encoding='utf-8') as f:
                        t = m6_trace.parse(f.read())
                except (OSError, m6_trace.TraceError) as e:
                    probs.append('%s: %s round %d: trace rejected: %s' % (c['cell'], d['label'], d['round'], e))
                    continue
                qv = qemu.get((c['workload'], base(d['label'])))
                if qv and (t['N'], t['P']) != (qv['N'], qv['P']):
                    probs.append('%s: %s round %d: N=%d P=%d, QEMU N=%d P=%d' % (
                        c['cell'], d['label'], d['round'], t['N'], t['P'], qv['N'], qv['P']))
                c['traces'].setdefault(d['label'], []).append((d, t))
            if c['mode'].startswith('perf'):
                try:
                    ev = read_perf(stem + '.perf', c['mode'].split(':', 1)[1])
                except (OSError, Refused) as e:
                    probs.append('%s: %s round %d: %s' % (c['cell'], d['label'], d['round'], e))
                    continue
                c['perf'].setdefault(d['label'], []).append((d, ev))
    for (w, b), s in sorted(shas.items()):
        qv = qemu.get((w, b))
        if len(s) != 1:
            probs.append('%s %s: stdout differs between runs on the board' % (w, b))
        elif qv is None:
            probs.append('%s %s: no QEMU output recorded' % (w, b))
        elif s != {qv['sha']}:
            probs.append('%s %s: board stdout differs from the QEMU stdout' % (w, b))
    return cells, probs


def read_perf(path, group):
    """The counts of one perf stat -x, record: exactly the group's six events (M06-04)."""
    if group not in GROUPS:
        raise Refused('unknown perf group %s' % group)
    ev = {}
    with open(path, encoding='utf-8') as f:
        for line in f:
            if not line.strip() or line.startswith('#'):
                continue
            fl = line.rstrip('\n').split(',')
            if len(fl) < 5:
                raise Refused('malformed perf line: ' + line.strip())
            value, event, runtime, pct = fl[0], fl[2], fl[3], fl[4]
            name = re.sub(r'^armv8_cortex_a53/(.*)/u$|^(.*):u$', lambda m: m.group(1) or m.group(2), event)
            try:
                v = count(value)
            except ValueError:
                raise Refused('perf event %s not counted (%s)' % (event, value))
            try:
                p = fin(pct)
                rt = count(runtime)
            except ValueError:
                raise Refused('perf event %s has no valid running time or percentage' % event)
            if p != 100.0:
                raise Refused('perf event %s counted only %.2f %% of the time' % (event, p))
            if rt == 0:
                raise Refused('perf event %s never ran' % event)
            if name not in GROUPS[group]:
                raise Refused('unexpected perf event %s for group %s' % (event, group))
            if name in ev:
                raise Refused('duplicate perf event %s' % event)
            ev[name] = v
    missing = GROUPS[group] - set(ev)
    if missing:
        raise Refused('perf events missing from group %s: %s' % (group, ', '.join(sorted(missing))))
    return ev


def fmt_rate(xs):
    m = med(xs)
    return '%8.3f [%7.3f-%7.3f] %5.2f%%' % (m, min(xs), max(xs), 100 * (max(xs) - min(xs)) / m)


def report(cells, qemu, buildinfo):
    out = []
    p = out.append
    p('# Milestone 6 benchmark summary (generated by tools/m6_summary.py; do not edit)')
    p('')
    p('Rates are medians of unflagged runs, [min-max] and spread (max-min)/median. Ratios are')
    p('of medians and are printed only between builds that executed the same positions N.')
    flagged = sum(1 for c in cells for d in c['rows'] if not d['ok'])
    total = sum(len(c['rows']) for c in cells)
    temps = [x for c in cells for d in c['rows'] for x in (d['temp_before'], d['temp_after'])]
    p('Runs: %d, flagged and excluded: %d. Temperature range %.1f-%.1f C.' % (total, flagged, min(temps), max(temps)))
    for mode, cache, title in (('run', 'warm', 'Warm page cache'), ('run', 'cold', 'Cold page cache (dropped before each run)')):
        sel = [c for c in cells if c['mode'] == mode and c['cache'] == cache
               and not any(lab.endswith('-trace') for lab in c['labels'])]
        if not sel:
            continue
        p('')
        p('## %s: unmodified executables' % title)
        for c in sel:
            w = c['workload']
            p('')
            p('### %s (%s, -n %d), %d rounds' % (w, c['cell'], c['steps'], c['rounds']))
            p('%-11s %4s %-38s %9s %9s %8s %8s %7s %6s' % ('build', 'N', 'achieved tok/s', 'wall s', 'RSS MiB',
                                                       'maj flt', 'min flt', 'user s', 'CPU %'))
            meds = {}
            for lab in c['labels']:
                ok = [d for d in c['rows'] if d['label'] == lab and d['ok']]
                rates = [d['tok_s'] for d in ok]
                meds[lab] = med(rates)
                p('%-11s %4d %-38s %9.3f %9.2f %8.0f %8.0f %7.3f %6.0f' % (
                    lab, qemu[(w, lab)]['N'], fmt_rate(rates), med([d['wall_s'] for d in ok]),
                    max(d['max_rss_kb'] for d in ok) / 1024, med([d['major_faults'] for d in ok]),
                    med([d['minor_faults'] for d in ok]), med([d['user_s'] for d in ok]),
                    med([d['cpu_pct'] for d in ok])))
            line = []
            for a in c['labels']:
                for b in ('asm-scalar', 'c-acc', 'c-fast'):
                    if a != b and b in meds and qemu[(w, a)]['N'] == qemu[(w, b)]['N']:
                        line.append('%s/%s %.3fx' % (a, b, meds[a] / meds[b]))
            if line:
                p('ratios (same N): ' + '; '.join(line))
            short = [lab for lab in c['labels'] if qemu[(w, lab)]['N'] != max(qemu[(w, x)]['N'] for x in c['labels'])]
            if short:
                p('NOTE: %s executed fewer positions; no whole-run ratio against it (see the common prefix below)'
                  % ', '.join(short))
    tr = [c for c in cells if c['mode'] == 'run' and any(lab.endswith('-trace') for lab in c['labels'])]
    if tr:
        p('')
        p('## Breakdown from the traced executables (medians)')
        p('TTFT ends when the first generated token has been chosen (decode and write excluded).')
        for c in tr:
            w = c['workload']
            p('')
            p('### %s %s (%s), %d rounds' % (w, c['cache'], c['cell'], c['rounds']))
            p('%-17s %4s %4s %10s %10s %11s %11s %12s' % ('build', 'N', 'P', 'load ms', 'TTFT ms', 'prompt t/s',
                                                         'gen t/s', 'overhead'))
            for lab in c['labels']:
                ts = [t for d, t in c['traces'].get(lab, []) if d['ok']]
                if not ts:
                    continue
                unmod = [d['tok_s'] for u in cells if u['mode'] == 'run' and u['cache'] == c['cache']
                         and u['workload'] == w for d in u['rows'] if d['label'] == base(lab) and d['ok']]
                mine = [d['tok_s'] for d, t in c['traces'][lab] if d['ok']]
                ov = 'n/a'
                if unmod:
                    pct = 100 * (med(mine) - med(unmod)) / med(unmod)
                    ov = '%+.2f%%%s' % (pct, '' if abs(pct) <= 1 else ' >1%')
                p('%-17s %4d %4d %10.2f %10.2f %11.3f %11.3f %12s' % (
                    lab, ts[0]['N'], ts[0]['P'], med([t['load_ms'] for t in ts]), med([t['ttft_ms'] for t in ts]),
                    med([t['prompt_tps'] for t in ts]), med([t['gen_tps'] for t in ts]), ov))
            ns = {lab: v[0][1]['N'] for lab, v in c['traces'].items() if v}
            if ns:
                p('forward ms at position ' + ', '.join(str(x) for x in POSITIONS) + ':')
                for lab, v in c['traces'].items():
                    ts = [t for d, t in v if d['ok']]
                    cols = ['%7.2f' % med([t['fwd_ms'][x] for t in ts]) if x < ts[0]['N'] else '      -'
                            for x in POSITIONS]
                    p('  %-17s %s' % (lab, ' '.join(cols)))
                if len(set(ns.values())) > 1:
                    m = min(ns.values())
                    p('common prefix, positions 0..%d (builds executed different N):' % (m - 1))
                    for lab, v in c['traces'].items():
                        ts = [t for d, t in v if d['ok']]
                        p('  %-17s %10.2f ms' % (lab, med([sum(t['fwd_ms'][:m]) for t in ts])))
    pc = [c for c in cells if c['mode'].startswith('perf')]
    if pc:
        p('')
        p('## Counters (perf stat, user space only, warm; medians)')
        for c in pc:
            p('')
            p('### %s %s (%s), %d rounds' % (c['workload'], c['mode'], c['cell'], c['rounds']))
            for lab in c['labels']:
                evs = [e for d, e in c['perf'].get(lab, []) if d['ok']]
                if not evs:
                    continue
                keys = sorted(evs[0])
                vals = {k: med([e[k] for e in evs]) for k in keys}
                extra = ''
                if 'instructions' in vals and 'cycles' in vals:
                    extra = '  IPC %.3f' % (vals['instructions'] / vals['cycles'])
                p('  %-11s %s%s' % (lab, '  '.join('%s %.4g' % (k, vals[k]) for k in keys), extra))
    p('')
    p('## Output (stdout SHA-256, identical on the board and under QEMU)')
    for (w, b), v in sorted(qemu.items()):
        p('  %-3s %-11s N=%-3d P=%-3d %s' % (w, b, v['N'], v['P'], v['sha']))
    if buildinfo:
        p('')
        p('## Executables')
        p(buildinfo.rstrip())
    return '\n'.join(out) + '\n'


# ---------------------------------------------------------------- self-test
def _make_session(root, mutate=None):
    """A small valid session: one warm run cell, one traced cell, one perf cell."""
    os.makedirs(root)
    sched = ['# test', 'a run warm w1.txt 8 5 c-acc asm-neon', 't run warm w1.txt 8 5 c-acc-trace asm-neon-trace',
             'p perf:G1 warm w1.txt 8 3 c-acc asm-neon']
    qemu = {('w1', 'c-acc'): (8, 3, 'aa' * 32), ('w1', 'asm-neon'): (8, 3, 'aa' * 32)}
    files = {'schedule.txt': '\n'.join(sched) + '\n'}
    for line in sched[1:]:
        cell, mode, cache, pfile, steps, rounds, *labels = line.split()
        rows = [','.join(HEADER)]
        for r in range(1, int(rounds) + 1):
            for i in range(len(labels)):
                lab = labels[(i + r - 1) % len(labels)]
                rate = 30.0 + r * 0.01 if 'neon' in lab else 15.0 + r * 0.01
                rows.append(','.join(str(x) for x in [
                    cell, mode, cache, r, lab, 1400000000, 1400000000, 45.0, 47.0, '0x0', '0x0', 0, rate, 2.5,
                    63000 if mode == 'run' else 'NA', 0 if mode == 'run' else 'NA', 900 if mode == 'run' else 'NA',
                    2.4 if mode == 'run' else 'NA', 0.05 if mode == 'run' else 'NA', 99 if mode == 'run' else 'NA',
                    1 if mode == 'run' else 'NA', 3 if mode == 'run' else 'NA', 'aa' * 32, 'ok']))
                stem = '%s/%s-r%02d' % (cell, lab, r)
                if lab.endswith('-trace'):
                    files[stem + '.err'] = m6_trace.synth(n=8, p=3)
                if mode.startswith('perf'):         # the complete G1 group (review M06-04)
                    files[stem + '.perf'] = ('# started\n\n1000,,cycles:u,5,100.00,,\n'
                                             '900,,instructions:u,5,100.00,0.90,insn per cycle\n'
                                             '30,,armv8_cortex_a53/l1d_cache_refill/u,5,100.00,,\n'
                                             '400,,armv8_cortex_a53/l1d_cache/u,5,100.00,,\n'
                                             '60,,armv8_cortex_a53/l2d_cache/u,5,100.00,,\n'
                                             '20,,armv8_cortex_a53/l2d_cache_refill/u,5,100.00,,\n')
        files[cell + '.csv'] = '\n'.join(rows) + '\n'
    qtxt = '# qemu\n' + ''.join('%s %s %d %d %s\n' % (w, b, n, p_, s) for (w, b), (n, p_, s) in qemu.items())
    files['../qemu.txt'] = qtxt
    if mutate:
        mutate(files)
    for name, text in files.items():
        path = os.path.normpath(os.path.join(root, name))
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, 'w', encoding='utf-8') as f:
            f.write(text)
    return os.path.normpath(os.path.join(root, '../qemu.txt'))


def _sub(name, old, new, count=1):
    def m(files):
        assert old in files[name], (name, old)
        files[name] = files[name].replace(old, new, count)
    return m


def self_test():
    import tempfile
    tmp = tempfile.mkdtemp(prefix='m6sum-')

    def run(tag, mutate=None):
        root = os.path.join(tmp, tag, 'session')
        q = _make_session(root, mutate)
        cells, probs = load(root, read_qemu(q))
        return cells, probs, q

    cells, probs, q = run('healthy')
    if probs:
        print('m6_summary self-test FAILED: healthy session refused: %s' % probs, file=sys.stderr)
        return 1
    text = report(cells, read_qemu(q), '')
    if 'asm-neon/c-acc' not in text or 'IPC 0.900' not in text:
        print('m6_summary self-test FAILED: report lacks the expected ratio or IPC:\n' + text, file=sys.stderr)
        return 1

    def drop_line(name, prefix):
        def m(files):
            lines = files[name].split('\n')
            i = next(k for k, x in enumerate(lines) if x.startswith(prefix))
            del lines[i]
            files[name] = '\n'.join(lines)
        return m

    def swap_rows(files):
        lines = files['a.csv'].split('\n')
        lines[1], lines[2] = lines[2], lines[1]
        files['a.csv'] = '\n'.join(lines)

    def flag_two(files):        # two runs dropped to 1.2 GHz, flagged as the probes imply
        lines = files['a.csv'].split('\n')
        n = 0
        for k, x in enumerate(lines):
            if ',asm-neon,' in x and n < 2:
                x = x.replace(',1400000000,1400000000,', ',1400000000,1200000000,', 1)
                lines[k] = x[:-2] + 'clock-changed;clock-not-nominal'
                n += 1
        files['a.csv'] = '\n'.join(lines)

    def field(name, col, old, new):     # replace one CSV field of the first run of asm-neon
        def m(files):
            lines = files[name].split('\n')
            k = next(i for i, x in enumerate(lines) if ',asm-neon,' in x)
            fl = lines[k].split(',')
            assert fl[HEADER.index(col)] == old, (col, fl)
            fl[HEADER.index(col)] = new
            lines[k] = ','.join(fl)
            files[name] = '\n'.join(lines)
        return m

    def perf_line(name, old, new):
        return _sub(name, old, new)

    controls = {
        'missing cell': (lambda f: f.pop('a.csv'), 'no CSV'),
        'unexpected record': (lambda f: f.__setitem__('zz.csv', ','.join(HEADER) + '\n'), 'unexpected record'),
        'wrong header': (_sub('a.csv', 'stdout_sha256', 'sha'), 'wrong CSV header'),
        'missing run': (drop_line('a.csv', 'a,run,warm,3,'), 'Latin-square order'),
        'order changed': (swap_rows, 'Latin-square order'),
        'engine failed': (_sub('a.csv', ',0x0,0x0,0,', ',0x0,0x0,1,'), 'exited 1'),
        'no rate': (_sub('a.csv', ',30.01,', ',NA,'), 'no valid rate'),
        'too many flagged': (flag_two, 'unflagged runs, needs 4'),
        # review M06-01: non-finite and impossible measurements
        'NaN rate': (field('a.csv', 'tok_s', '30.01', 'nan'), 'no valid rate'),
        'positive infinite rate': (field('a.csv', 'tok_s', '30.01', 'inf'), 'no valid rate'),
        'negative infinite rate': (field('a.csv', 'tok_s', '30.01', '-inf'), 'no valid rate'),
        'NaN wall time': (field('a.csv', 'wall_s', '2.5', 'nan'), 'impossible field'),
        'zero wall time': (field('a.csv', 'wall_s', '2.5', '0.0000'), 'impossible field'),
        'NaN temperature': (field('a.csv', 'temp_before', '45.0', 'nan'), 'impossible field'),
        'inf temperature': (field('a.csv', 'temp_after', '47.0', 'inf'), 'impossible field'),
        'negative clock': (field('a.csv', 'clock_before', '1400000000', '-1400000000'), 'impossible field'),
        'malformed throttle word': (field('a.csv', 'throttled_after', '0x0', 'zero'), 'impossible field'),
        'negative RSS': (field('a.csv', 'max_rss_kb', '63000', '-63000'), 'no valid rate'),
        'negative fault count': (field('a.csv', 'major_faults', '0', '-1'), 'no valid rate'),
        'NaN CPU time': (field('a.csv', 'user_s', '2.4', 'nan'), 'no valid rate'),
        'CPU time beyond wall time': (field('a.csv', 'user_s', '2.4', '9.4'), 'no valid rate'),
        # review M06-05: the flag must be the one the probes imply
        'throttled but marked ok': (field('a.csv', 'throttled_after', '0x0', '0x1'), 'does not match its probes'),
        'clock changed but marked ok': (field('a.csv', 'clock_after', '1400000000', '1200000000'),
                                        'does not match its probes'),
        'clock off nominal but marked ok': (lambda f: (field('a.csv', 'clock_before', '1400000000', '1200000000')(f),
                                                       field('a.csv', 'clock_after', '1400000000', '1200000000')(f)),
                                            'expected "clock-not-nominal"'),
        'unknown flag reason': (field('a.csv', 'flag', 'ok', 'hot'), 'does not match its probes'),
        # review M06-04: exactly the group's six events, each once
        'perf event missing': (perf_line('p/c-acc-r01.perf', '20,,armv8_cortex_a53/l2d_cache_refill/u,5,100.00,,\n', ''),
                               'missing from group G1: l2d_cache_refill'),
        'perf event duplicated': (perf_line('p/c-acc-r01.perf', '1000,,cycles:u,5,100.00,,\n',
                                            '1000,,cycles:u,5,100.00,,\n7,,cycles:u,5,100.00,,\n'), 'duplicate perf event'),
        'perf event unexpected': (perf_line('p/c-acc-r01.perf', 'armv8_cortex_a53/l1d_cache/u',
                                            'armv8_cortex_a53/bus_access/u'), 'unexpected perf event'),
        'perf count not an integer': (perf_line('p/c-acc-r01.perf', '1000,,cycles', '1e309,,cycles'), 'not counted'),
        'perf never ran': (perf_line('p/c-acc-r01.perf', '1000,,cycles:u,5,', '1000,,cycles:u,0,'), 'never ran'),
        'stdout varies': (_sub('a.csv', 'aa' * 32, 'ab' * 32), 'differs between runs'),
        'board differs from QEMU': (_sub('../qemu.txt', 'aa' * 32, 'bb' * 32, 2), 'differs from the QEMU'),
        'trace rejected': (_sub('t/asm-neon-trace-r02.err', 'overflow=0', 'overflow=1'), 'trace rejected'),
        'trace N differs from QEMU': (_sub('../qemu.txt', 'w1 asm-neon 8 3', 'w1 asm-neon 9 3'), 'QEMU N=9'),
        'perf not counted': (_sub('p/c-acc-r01.perf', '1000,,cycles', '<not counted>,,cycles'), 'not counted'),
        'perf multiplexed': (_sub('p/c-acc-r02.perf', '5,100.00,,\n', '5,62.50,,\n'), 'only 62.50'),
        'wrong cell in row': (_sub('a.csv', 'a,run,warm,1,', 'a,run,cold,1,'), 'row belongs to'),
    }
    failed = []
    for name, (mutate, why) in controls.items():
        try:
            _, probs, _ = run(re.sub(r'\W', '_', name), mutate)
        except Exception as e:          # a crash is not a refusal
            failed.append('%s (crashed: %r)' % (name, e))
            continue
        if not any(why in x for x in probs):
            failed.append('%s (problems: %s; expected "%s")' % (name, probs, why))
    if failed:
        print('m6_summary self-test FAILED:\n  ' + '\n  '.join(failed), file=sys.stderr)
        return 1
    print('m6_summary self-test passed (a healthy session summarised; %d defective sessions refused '
          'for the right reason)' % len(controls))
    return 0


def main(argv):
    if len(argv) == 2 and argv[1] == '--self-test':
        return m6_trace.self_test() or self_test()
    if len(argv) not in (3, 4):
        print(__doc__, file=sys.stderr)
        return 2
    try:
        qemu = read_qemu(argv[2])
        cells, probs = load(argv[1], qemu)
    except (OSError, ValueError, Refused) as e:
        print('m6_summary: %s' % e, file=sys.stderr)
        return 1
    if probs:
        print('m6_summary: session refused (%d problems):' % len(probs), file=sys.stderr)
        for x in probs:
            print('  ' + x, file=sys.stderr)
        return 1
    buildinfo = ''
    if len(argv) == 4:
        with open(argv[3], encoding='utf-8') as f:
            buildinfo = f.read()
    sys.stdout.write(report(cells, qemu, buildinfo))
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
