"""Offline validation of round-3 report metadata, evidence and local links."""
import ast
from pathlib import Path
import re
import subprocess

ROOT=Path(__file__).resolve().parents[1]
SHA="2a914e8b55027a3d80685efaa25369330ab7d8c1"
assert subprocess.check_output(["git","rev-parse",SHA],cwd=ROOT).decode().strip()==SHA
for number,verdict in [("00","APPROVED"),("01","REVISE")]:
    path=ROOT/f"reviews/milestone-{number}.md"
    text=path.read_text()
    assert path.read_bytes()==(ROOT/f"reviews/milestone-{number}-round-3.md").read_bytes()
    assert SHA in text and f"**{verdict}" in text
    assert sum(line.startswith("```") for line in text.splitlines())%2==0
    for target in re.findall(r"\]\(([^)]+)\)",text):
        if not target.startswith(("https://","http://","#")):
            assert (path.parent/target).exists(),target
    for earlier in [1,2]:
        assert (ROOT/f"reviews/milestone-{number}-round-{earlier}.md").exists()
    print(f"PASS M{number}: exact candidate/verdict, round-3 canonical copy, earlier reports, local links",flush=True)
for file,marker in [("round3-candidate-evidence.txt","ROUND 3 CANDIDATE CHECKS COMPLETED"),
                    ("round3-adversarial-evidence.txt","ZERO_TAIL_SCAN_EXIT=0"),
                    ("round3-contract-evidence.txt","ROUND 3 CONTRACT CONTROLS COMPLETED"),
                    ("round3-fix-experiment-evidence.txt","ROUND 3 SCRATCH FIX EXPERIMENT COMPLETED")]:
    assert marker in (ROOT/"reviews"/file).read_text()
    print(f"PASS completed evidence: {file}",flush=True)
for path in (ROOT/"reviews").glob("round3_*.py"):
    ast.parse(path.read_text(),filename=str(path))
    print(f"PASS Python syntax: {path.name}",flush=True)
for tool in ["aarch64-linux-gnu-as","aarch64-linux-gnu-ld","aarch64-linux-gnu-gcc","qemu-aarch64"]:
    print(subprocess.check_output([tool,"--version"]).decode().splitlines()[0],flush=True)
subprocess.run(["git","diff","--check"],cwd=ROOT,check=True)
print("ROUND 3 REPORT VALIDATION COMPLETED",flush=True)
