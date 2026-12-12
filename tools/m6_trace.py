#!/usr/bin/env python3
"""Parse and validate one Milestone 6 trace (dev tool; PLAN.md, Milestone 6).

A trace is the stderr of a traced build: tests/bench/trace_forward.s for the assembly
engine, tests/bench/run_trace.patch for run.c. Both write the same lines:

    trace: entry_ns <ns>
    trace: fwd <i> <begin_ns> <end_ns>
    trace: sample <j> <ns> <forward calls so far>
    trace: prompt_tokens <P>                      (run.c only: the tokenizer's count)
    trace: exit_ns <ns>
    trace: end fwd=<N> sample=<S> overflow=<0|1> clock_err=<0|1>

Both engines run the same step: forward, then (a forced prompt token, or a sampling
call), then the BOS check, decode and write. Sampling is called after every forward
from position P-1 on, so P = forward calls before the first sampling call, and
S = N - P + 1. Everything else is rejected, never repaired.

    m6_trace.py <stderr-file>     prints key=value metrics, exit 0; or the reason, exit 1
    m6_trace.py --self-test
"""
import re
import sys

LINE = re.compile(r'^trace: (.*)$')


class TraceError(Exception):
    pass


def parse(text):
    entry = exit_ = end = ptok = None
    fwd, smp = [], []
    for raw in text.splitlines():
        m = LINE.match(raw)
        if not m:
            continue                                    # the engine's own stderr lines
        f = m.group(1).split()
        if not f:
            raise TraceError('empty trace line')
        k = f[0]
        try:
            if k == 'entry_ns' and len(f) == 2:
                if entry is not None:
                    raise TraceError('duplicate entry_ns')
                entry = int(f[1])
            elif k == 'exit_ns' and len(f) == 2:
                if exit_ is not None:
                    raise TraceError('duplicate exit_ns')
                exit_ = int(f[1])
            elif k == 'prompt_tokens' and len(f) == 2:
                if ptok is not None:
                    raise TraceError('duplicate prompt_tokens')
                ptok = int(f[1])
            elif k == 'fwd' and len(f) == 4:
                fwd.append(tuple(int(x) for x in f[1:]))
            elif k == 'sample' and len(f) == 4:
                smp.append(tuple(int(x) for x in f[1:]))
            elif k == 'end' and len(f) == 5:
                if end is not None:
                    raise TraceError('duplicate end line')
                kv = dict(x.split('=', 1) for x in f[1:])
                if sorted(kv) != ['clock_err', 'fwd', 'overflow', 'sample']:
                    raise TraceError('malformed end line')
                end = {a: int(b) for a, b in kv.items()}
            else:
                raise TraceError('unknown trace line: ' + raw)
        except ValueError:
            raise TraceError('non-integer field: ' + raw)
    if entry is None or exit_ is None or end is None:
        raise TraceError('incomplete trace (entry, exit or end line missing)')
    if end['overflow'] != 0:
        raise TraceError('trace overflow: more calls than the buffer holds')
    if end['clock_err'] != 0:
        raise TraceError('a clock read failed during the run')
    n, s = end['fwd'], end['sample']
    # Compare the counts with the records first, so a corrupt count never sizes a range
    # (review M06-06).
    if n != len(fwd) or [x[0] for x in fwd] != list(range(n)):
        raise TraceError('forward records are not 0..%d' % (n - 1))
    if s != len(smp) or [x[0] for x in smp] != list(range(s)):
        raise TraceError('sampling records are not 0..%d' % (s - 1))
    if n < 2 or s < 1:
        raise TraceError('no generated token (fwd=%d sample=%d)' % (n, s))
    if entry <= 0:
        raise TraceError('entry time missing')
    prev = entry
    for i, b, e in fwd:
        if not (prev <= b <= e):
            raise TraceError('forward %d out of order' % i)
        prev = e
    if exit_ < prev:
        raise TraceError('exit before the last forward ended')
    p = smp[0][2]
    if not 1 <= p <= n:
        raise TraceError('first sampling call after %d forwards, outside 1..%d' % (p, n))
    for j, t, k in smp:
        if k != p + j:
            raise TraceError('sampling call %d after %d forwards, expected %d' % (j, k, p + j))
        if not 1 <= k <= n:
            raise TraceError('sampling call %d after %d forwards, outside 1..%d' % (j, k, n))
        if not (fwd[k - 1][2] <= t <= exit_) or (k < n and t > fwd[k][1]):
            raise TraceError('sampling call %d is not between its forwards' % j)
    if s != n - p + 1:
        raise TraceError('sample count %d is not N - P + 1 = %d' % (s, n - p + 1))
    if n <= p:
        raise TraceError('the first sampled token ended the run (N=%d, P=%d): no TTFT' % (n, p))
    if ptok is not None and ptok != p:
        raise TraceError('tokenizer says %d prompt tokens, trace shows P=%d' % (ptok, p))
    ns = 1e-9
    load = fwd[0][1] - entry
    ttft = smp[0][1] - entry
    prompt_s = (fwd[p - 1][2] - fwd[0][1]) * ns
    gen_s = (fwd[n - 1][2] - fwd[p - 1][2]) * ns
    if prompt_s <= 0 or gen_s <= 0:
        raise TraceError('zero-length phase')
    return {
        'N': n, 'P': p, 'S': s, 'prompt_tokens': ptok,
        'load_ms': load / 1e6, 'ttft_ms': ttft / 1e6, 'total_ms': (exit_ - entry) / 1e6,
        'prompt_tps': p / prompt_s, 'gen_tps': (n - p) / gen_s,
        'fwd_ms': [(e - b) / 1e6 for _, b, e in fwd],
    }


def fmt(r):
    keys = ['N', 'P', 'S', 'load_ms', 'ttft_ms', 'total_ms', 'prompt_tps', 'gen_tps']
    out = []
    for k in keys:
        v = r[k]
        out.append('%s=%s' % (k, ('%.6f' % v) if isinstance(v, float) else v))
    return ' '.join(out)


def synth(n=6, p=3, entry=1000, ptok=None, **over):
    """A valid synthetic trace; keyword overrides plant one defect each."""
    t = entry + 500
    lines = ['achieved tok/s: 1.0', '', 'trace: entry_ns %d' % entry]
    fw, sm = [], []
    for i in range(n):
        b, e = t, t + 100
        fw.append('trace: fwd %d %d %d' % (i, b, e))
        t = e + 10
        if i >= p - 1:
            sm.append('trace: sample %d %d %d' % (i - (p - 1), e + 5, i + 1))
    lines += fw + sm
    if ptok is not None:
        lines.append('trace: prompt_tokens %d' % ptok)
    lines.append('trace: exit_ns %d' % (t + 50))
    lines.append('trace: end fwd=%d sample=%d overflow=%d clock_err=%d' % (
        n, len(sm), over.get('overflow', 0), over.get('clock_err', 0)))
    return '\n'.join(lines) + '\n'


def self_test():
    ok = synth()
    r = parse(ok)
    assert (r['N'], r['P'], r['S']) == (6, 3, 4), r
    assert parse(synth(ptok=3))['P'] == 3
    # name: (defective trace, the reason it must be rejected for)
    controls = {
        'overflow': (synth(overflow=1), 'overflow'),
        'clock error': (synth(clock_err=1), 'clock read failed'),
        'missing end': (ok.replace('trace: end', 'trace-x: end'), 'incomplete'),
        'missing entry': (ok.replace('trace: entry_ns', 'xtrace: entry_ns'), 'incomplete'),
        'duplicate entry': (ok.replace('trace: fwd 0', 'trace: entry_ns 1000\ntrace: fwd 0'), 'duplicate entry'),
        'forward gap': (ok.replace('trace: fwd 2 ', 'trace: fwd 7 '), 'forward records'),
        'forward out of order': (ok.replace('trace: fwd 1 1610 1710', 'trace: fwd 1 1610 1500'), 'out of order'),
        'non-integer': (ok.replace('trace: fwd 0 1500', 'trace: fwd 0 15x0'), 'non-integer'),
        'unknown line': (ok + 'trace: bogus 1\n', 'unknown trace line'),
        'sample count': (ok.replace('sample=4', 'sample=3'), 'sampling records'),
        'tokenizer P mismatch': (synth(ptok=2), 'tokenizer says'),
        'sample at wrong forward': (re.sub(r'(trace: sample 1 \d+) 4\b', r'\1 5', ok), 'expected 4'),
        'first token ended the run': (synth(n=3, p=3), 'no TTFT'),
        'end line malformed': (ok.replace('overflow=0', 'overfl=0'), 'malformed end'),
        # review M06-06: out-of-range counts are refused, never an IndexError
        'first sample index 999': (re.sub(r'(trace: sample 0 \d+) 3\b', r'\1 999', ok), 'outside 1..6'),
        'last sample index past N': (re.sub(r'(trace: sample 3 \d+) 6\b', r'\1 7', ok), 'expected 6'),
        'huge forward count': (ok.replace('fwd=6 ', 'fwd=999999999999 '), 'forward records'),
    }
    failed = []
    for name, (text, why) in controls.items():
        try:
            parse(text)
            failed.append(name + ' (accepted)')
        except TraceError as e:
            if why not in str(e):
                failed.append('%s (rejected for "%s", expected "%s")' % (name, e, why))
        except Exception as e:          # any other exception is a defect, not a refusal
            failed.append('%s (crashed: %r)' % (name, e))
    if failed:
        print('m6_trace self-test FAILED: ' + '; '.join(failed), file=sys.stderr)
        return 1
    print('m6_trace self-test passed (a valid trace parsed; %d defective traces rejected)' % len(controls))
    return 0


def main(argv):
    if len(argv) == 2 and argv[1] == '--self-test':
        return self_test()
    if len(argv) != 2:
        print(__doc__, file=sys.stderr)
        return 2
    try:
        with open(argv[1], encoding='utf-8', errors='strict') as f:
            r = parse(f.read())
    except (OSError, UnicodeDecodeError, TraceError) as e:
        print('m6_trace: %s: %s' % (argv[1], e), file=sys.stderr)
        return 1
    print(fmt(r))
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
