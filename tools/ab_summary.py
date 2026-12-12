#!/usr/bin/env python3
"""Milestone 5: summarise an A/B CSV from tools/pi_ab.sh and apply the keep rule.

    ab_summary.py <csv> [labelA labelB]
    ab_summary.py --self-test

Keep rule (PLAN.md, Milestone 5, decision 4): the candidate B is kept only if
  - its median tok/s is at least 3 % above A's,
  - at least 8 of 10 pairs (80 %) favour it, and
  - no run is flagged (clock change, throttling, non-zero exit).
Accuracy is judged separately, by the QEMU suites, before a variant is timed.

Review M05-05: the data must first be a valid A/B record, or no KEEP/DROP is given:
  - exactly two labels; every row's label is one of them;
  - every pair number holds exactly one row of each label (no duplicates, no gaps);
  - at least MIN_PAIRS (10) pairs;
  - every tok/s and wall time a finite positive number.
An invalid record prints INVALID with the reasons and exits with status 2.
Flagged runs make the record valid but the decision DROP (as before).
"""
import csv
import io
import math
import statistics
import sys

MIN_PAIRS = 10


def validate(rows, la, lb):
    """Returns a list of reasons the record is not a valid A/B record (empty if valid)."""
    bad = []
    labels = set(r.get("label") for r in rows)
    if labels != {la, lb}:
        bad.append(f"labels {sorted(map(str, labels))}, expected exactly [{la!r}, {lb!r}]")
    pairs = {}
    for r in rows:
        pairs.setdefault(r.get("pair"), []).append(r.get("label"))
        for key in ("tok_s", "wall_s"):
            try:
                v = float(r.get(key, ""))
                if not math.isfinite(v) or v <= 0:
                    raise ValueError
            except ValueError:
                bad.append(f"pair {r.get('pair')} {r.get('label')}: {key}={r.get(key)!r} is not a finite positive number")
    for p, labs in sorted(pairs.items(), key=lambda kv: str(kv[0])):
        if sorted(labs) != sorted([la, lb]):
            bad.append(f"pair {p}: labels {labs}, expected one {la!r} and one {lb!r}")
    if len(pairs) < MIN_PAIRS:
        bad.append(f"{len(pairs)} pairs, at least {MIN_PAIRS} required")
    return bad


def summarise(rows, la, lb, out):
    """Prints the summary; returns 'KEEP', 'DROP' or 'INVALID'."""
    bad = validate(rows, la, lb)
    if bad:
        print("INVALID A/B record (no keep decision):", file=out)
        for b in bad:
            print("  - " + b, file=out)
        return "INVALID"
    flagged = [r for r in rows if r["flag"] != "ok"]
    ok = [r for r in rows if r["flag"] == "ok"]
    tps = {lab: [float(r["tok_s"]) for r in ok if r["label"] == lab] for lab in (la, lb)}
    shas = {lab: sorted({r["stdout_sha256"][:12] for r in rows if r["label"] == lab}) for lab in (la, lb)}
    pairs = {}
    for r in ok:
        pairs.setdefault(r["pair"], {})[r["label"]] = float(r["tok_s"])
    full = [p for p in pairs.values() if la in p and lb in p]
    wins = sum(1 for p in full if p[lb] > p[la])
    temps = [float(r[k]) for r in rows for k in ("temp_before", "temp_after")]
    for lab in (la, lb):
        v = tps[lab]
        if not v:
            print(f"{lab:>14}: every run flagged", file=out)
            continue
        print(f"{lab:>14}: n={len(v):2d}  median {statistics.median(v):8.3f} tok/s  "
              f"min {min(v):8.3f}  max {max(v):8.3f}  spread {100 * (max(v) - min(v)) / statistics.median(v):.2f} %"
              f"  stdout {','.join(shas[lab])}", file=out)
    if not tps[la] or not tps[lb]:
        print(f"keep rule: DROP {lb} (flagged runs)", file=out)
        return "DROP"
    gain = 100 * (statistics.median(tps[lb]) / statistics.median(tps[la]) - 1)
    print(f"{lb} vs {la}: median {gain:+.2f} %, {wins}/{len(full)} pairs favour {lb}; "
          f"{len(flagged)} flagged runs; temperature {min(temps):.1f}-{max(temps):.1f} C", file=out)
    keep = gain >= 3.0 and wins >= 0.8 * len(full) and not flagged
    verdict = "KEEP" if keep else "DROP"
    print(f"keep rule: {verdict} {lb}", file=out)
    return verdict


HEADER = ("pair,label,clock_before,clock_after,temp_before,temp_after,throttled_before,"
          "throttled_after,tok_s,wall_s,stdout_sha256,flag")


def synth(pairs, a_tps=10.0, b_tps=11.0, extra=""):
    lines = [HEADER]
    for p in range(1, pairs + 1):
        for lab, v in (("A", a_tps), ("B", b_tps)):
            lines.append(f"{p},{lab},1400000000,1400000000,45.0,47.0,0x0,0x0,{v},2.0,abc,ok")
    return "\n".join(lines) + ("\n" + extra if extra else "") + "\n"


def self_test():
    """Controls for review M05-05: only the valid ten-pair record may give KEEP."""
    def verdict(text):
        rows = list(csv.DictReader(io.StringIO(text)))
        return summarise(rows, "A", "B", io.StringIO())

    cases = [
        ("valid, 10 pairs, +10 %", synth(10), "KEEP"),
        ("valid, 10 pairs, +1 %", synth(10, 10.0, 10.1), "DROP"),
        ("one pair", synth(1), "INVALID"),
        ("nine pairs", synth(9), "INVALID"),
        ("incomplete pair (B missing in pair 11)", synth(10, extra="11,A,1400000000,1400000000,45,47,0x0,0x0,10.0,2.0,abc,ok"),
         "INVALID"),
        ("duplicate row", synth(10, extra="3,B,1400000000,1400000000,45,47,0x0,0x0,99.0,2.0,abc,ok"), "INVALID"),
        ("third label", synth(10, extra="11,C,1400000000,1400000000,45,47,0x0,0x0,10.0,2.0,abc,ok"), "INVALID"),
        ("non-numeric rate", synth(10).replace(",11.0,2.0,", ",NA,2.0,", 1), "INVALID"),
        ("infinite rate", synth(10).replace(",11.0,2.0,", ",inf,2.0,", 1), "INVALID"),
        ("flagged run", synth(10).replace(",abc,ok\n", ",abc,throttled=0x50000/0x0\n", 1), "DROP"),
    ]
    fails = 0
    for name, text, want in cases:
        got = verdict(text)
        if got != want:
            fails += 1
            print(f"SELF-TEST FAILED: {name}: got {got}, want {want}", file=sys.stderr)
    print(f"ab_summary self-test: {len(cases) - fails}/{len(cases)} controls pass")
    return 1 if fails else 0


def main() -> int:
    if sys.argv[1:] == ["--self-test"]:
        return self_test()
    rows = list(csv.DictReader(open(sys.argv[1], newline="")))
    labels = list(dict.fromkeys(r["label"] for r in rows))
    if len(sys.argv) > 3:
        la, lb = sys.argv[2], sys.argv[3]
    elif len(labels) >= 2:
        la, lb = labels[0], labels[1]
    else:
        print("INVALID A/B record (no keep decision): fewer than two labels")
        return 2
    verdict = summarise(rows, la, lb, sys.stdout)
    return 2 if verdict == "INVALID" else 0


if __name__ == "__main__":
    sys.exit(main())
