"""Offline review artifact integrity checks; no production changes or network."""
import ast
import hashlib
from pathlib import Path
import re
import subprocess

ROOT=Path(__file__).resolve().parents[1]
SHA="e2260a55312394d210aed23583430ac76a130200"
for number,verdict in [("00","APPROVED"),("01","REVISE")]:
    canonical=ROOT/f"reviews/milestone-{number}.md"
    assert canonical.read_bytes()==(ROOT/f"reviews/milestone-{number}-round-2.md").read_bytes()
    text=canonical.read_text()
    assert SHA in text and f"**{verdict}" in text
    old=subprocess.check_output(["git","show",f"{SHA}:reviews/milestone-{number}.md"],cwd=ROOT)
    assert old==(ROOT/f"reviews/milestone-{number}-round-1.md").read_bytes()
    assert sum(line.startswith("```") for line in text.splitlines())%2==0
    for target in re.findall(r"\]\(([^)]+)\)",text):
        if not target.startswith(("https://","http://","#")):
            assert (canonical.parent/target).exists(),target
    print(f"PASS M{number}: canonical round-2 verdict, local links, exact archived round-1 bytes",flush=True)
for path in (ROOT/"reviews").glob("round2_*.py"):
    ast.parse(path.read_text(),filename=str(path))
    print(f"PASS Python syntax: {path.name}",flush=True)
for name,marker in [("round2-candidate-evidence.txt","ROUND 2 CANDIDATE CHECKS COMPLETED"),
                    ("round2-adversarial-evidence.txt","ADDITIONAL ROUND-2 PROBES COMPLETED"),
                    ("round2-contract-evidence.txt","CONTRACT CONTROLS COMPLETED"),
                    ("round2-m0-controls-evidence.txt","M0 ROUND-2 POSITIVE/NEGATIVE CONTROLS COMPLETED"),
                    ("round2-offline-build-evidence.txt","OFFLINE PREPARATION AND PRODUCTION BUILD COMPLETED")]:
    assert marker in (ROOT/"reviews"/name).read_text()
    print(f"PASS completed evidence: {name}",flush=True)
scope=["src","tools","tests","Makefile","PLAN.md","ARCHITECTURE.md","README.md","AGENTS.md","CLAUDE.md"]
subprocess.run(["git","diff","--exit-code",SHA,"--",*scope],cwd=ROOT,check=True)
print("PASS production, existing tests/tooling and engineering instructions unchanged",flush=True)
log=(ROOT/"reviews/round2-candidate-evidence.txt").read_text()
tree=Path(re.search(r"ROUND2_WORKSPACE=(.*)",log).group(1))/"checkout"
assert not subprocess.check_output(["git","status","--porcelain"],cwd=tree)
assert hashlib.sha256((tree/"build/arm-llm").read_bytes()).hexdigest()=="7e2d231205786f8f8e95a1670bb0419f0cfce620787a4a5462e5a8a351224f31"
print("PASS isolated candidate tree remains clean and reviewed production hash unchanged",flush=True)
print("ROUND 2 REPORT VALIDATION COMPLETED",flush=True)
