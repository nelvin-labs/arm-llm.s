"""Independently recompute committed A/B data; no board access or timing claims."""
import csv
import hashlib
import math
from pathlib import Path
import statistics
import subprocess
import sys

ROOT=Path(__file__).resolve().parents[1]
TREE=Path(sys.argv[1]).resolve()
assert subprocess.check_output(["git","rev-parse","HEAD"],cwd=TREE).decode().strip()=="c1076c98f0ab4cb2fbd79aca5bc3532bc528d01c"
EXTRA=TREE.parent/"benchmark-audit"
EXTRA.mkdir(exist_ok=True)
with (ROOT/"reviews/m05-benchmark-evidence.txt").open("w",buffering=1) as log:
    print("Recomputation of repository-supplied hardware records; reviewer has not run physical-Pi timing",file=log)
    count=0
    for path in sorted((TREE/"bench/m5").glob("*.csv")):
        rows=list(csv.DictReader(path.open(newline="")))
        if "pair" not in rows[0]: continue
        labels=list(dict.fromkeys(r["label"] for r in rows))
        assert len(labels)==2 and len(rows)==20
        pairs={}
        for row in rows:
            assert row["flag"]=="ok" and row["throttled_before"]==row["throttled_after"]=="0x0"
            assert all(abs(int(row[k])-1400000000)<1000000 for k in ("clock_before","clock_after"))
            assert abs(int(row["clock_before"])-int(row["clock_after"]))<1000000
            assert all(math.isfinite(float(row[k])) for k in ("temp_before","temp_after","tok_s","wall_s"))
            assert float(row["tok_s"])>0 and float(row["wall_s"])>0
            assert len(row["stdout_sha256"])==64
            pair=pairs.setdefault(int(row["pair"]),{})
            assert row["label"] not in pair
            pair[row["label"]]=float(row["tok_s"])
        assert set(pairs)==set(range(1,11)) and all(set(p)==set(labels) for p in pairs.values())
        la,lb=labels
        med={label:statistics.median(float(r["tok_s"]) for r in rows if r["label"]==label) for label in labels}
        gain=100*(med[lb]/med[la]-1)
        wins=sum(p[lb]>p[la] for p in pairs.values())
        keep=gain>=3 and wins>=8
        temps=[float(r[k]) for r in rows for k in ("temp_before","temp_after")]
        recorded=path.with_suffix(".txt").read_text()
        assert f"median {gain:+.2f} %" in recorded and f"{wins}/10 pairs" in recorded
        assert f"keep rule: {'KEEP' if keep else 'DROP'} {lb}" in recorded
        print(f"{path.name}: {la}={med[la]:.6f}; {lb}={med[lb]:.6f}; gain={gain:+.6f}%; wins={wins}/10; {'KEEP' if keep else 'DROP'}; temps={min(temps)}..{max(temps)}",file=log)
        count+=1
    print(f"PASS recomputed {count} complete 10-pair A/B logs; no duplicates/missing pairs/flagged or invalid records",file=log)
    print("Recorded native RSS: n64 61264 KiB = %.8f MiB; n255 63440 KiB = %.8f MiB"%(61264/1024,63440/1024),file=log)
    # Reproduce the complete longer-output digest on the exact local binaries.
    common=[TREE/"reference/stories15M.bin","-z",TREE/"reference/llama2.c/tokenizer.bin","-t","0","-n","255","-i","Once upon a time"]
    hashes=[]
    for name in ("build/arm-llm","build/test/arm-llm-scalar"):
        args=["qemu-aarch64","-cpu","cortex-a53",TREE/name,*common]
        print("COMMAND: "+" ".join(map(str,args)),file=log)
        p=subprocess.run(list(map(str,args)),cwd=TREE,capture_output=True,timeout=300)
        assert p.returncode==0
        digest=hashlib.sha256(p.stdout).hexdigest()
        hashes.append(digest)
        print(f"PASS {name}: exit=0; stdout-bytes={len(p.stdout)}; stdout-sha256={digest}",file=log)
    native=list(csv.DictReader((TREE/"bench/m5/final-n255.csv").open(newline="")))
    assert hashes[0]==hashes[1] and all(r["stdout_sha256"]==hashes[0] for r in native)
    print("PASS both 255-step local outputs equal all recorded final-native output hashes",file=log)
    print("M05 BENCHMARK AUDIT COMPLETED",file=log)
