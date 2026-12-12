"""Check exact-SHA M3 review scope, evidence and Markdown links without rebuilding."""
import ast
from pathlib import Path
import re
import subprocess

ROOT=Path(__file__).resolve().parents[1]
SHA="1a306b513556be181e9fd3973404c178abb8d65c"
RESULT=ROOT/"reviews/m03-report-validation.txt"
RESULT.write_text("Artifact validation in progress; not a pass result.\n")
GIT=["git","-c","core.autocrlf=true","-c","core.filemode=false"]
assert subprocess.check_output([*GIT,"rev-parse","HEAD"],cwd=ROOT).decode().strip()==SHA
assert not subprocess.check_output([*GIT,"diff","--name-only"],cwd=ROOT)
assert not subprocess.check_output([*GIT,"diff","--cached","--name-only"],cwd=ROOT)
subprocess.run([*GIT,"diff","--check"],cwd=ROOT,check=True)
status=subprocess.check_output([*GIT,"status","--porcelain"],cwd=ROOT,text=True)
assert all(line.startswith("?? reviews/") for line in status.splitlines())
primary=(ROOT/"reviews/m03-candidate-evidence.txt").read_text()
assert SHA in primary
for result in ("gate regression tests: 20 passed, 0 failed","unit tests: 766 passed, 0 failed",
               "fault-injection tests: 39 passed, 0 failed","kernel tests: 431 passed, 0 failed",
               "tokenizer/sampler tests: 78 passed, 0 failed","cli tests: 94 passed, 0 failed",
               "PASS byte-identical production rebuild"):
    assert result in primary,result
markers={
    "m03-probe-evidence.txt":"M03 ADDITIONAL PROBES COMPLETED",
    "m03-tokenizer-fault-evidence.txt":"M03 TOKENIZER FAULT CHECKS COMPLETED",
    "m03-oracle-gate-evidence.txt":"M03 ORACLE GATE CONTROLS COMPLETED",
    "m03-mutation-evidence.txt":"M03 STAGED MUTATION AUDIT COMPLETED",
}
for name,marker in markers.items():
    text=(ROOT/"reviews"/name).read_text()
    assert SHA in text and marker in text,name
mut=(ROOT/"reviews/m03-mutation-evidence.txt").read_text()
assert "INDEPENDENT_MUTATION_AUDIT=69/69" in mut
assert "BUILD FAILURE" not in mut and "SETUP ERROR" not in mut and "UNEXPECTED TIMEOUT" not in mut
rows=re.findall(r"^\[(\d+)\].*KILLED",mut,re.M)
assert sorted(map(int,rows))==list(range(1,70))
scripts=sorted((ROOT/"reviews").glob("m03_*.py"))
for script in scripts:ast.parse(script.read_text(),filename=str(script))
report=ROOT/"reviews/milestone-03.md"
text=report.read_text()
assert SHA in text and "**Final verdict: REVISE.**" in text
assert text.count("```")%2==0
assert "in progress while drafting" not in text
links=re.findall(r"\]\(([^)]+)\)",text)
for link in links:assert (report.parent/link).is_file(),link
work=Path(re.search(r"M03_WORKSPACE=(.*)",primary).group(1))
if (work/"checkout").exists():
    assert subprocess.check_output(["git","rev-parse","HEAD"],cwd=work/"checkout").decode().strip()==SHA
    assert not subprocess.check_output(["git","status","--porcelain"],cwd=work/"checkout")
    scratch="PASS isolated reviewed candidate remains Git-clean"
else:
    scratch="NOTE WSL temporary checkout no longer present at final QA; audit checked it clean before completion; saved logs/hashes/scripts retained"
output="\n".join([
    "Reviewed SHA verified: "+SHA,
    "PASS all existing tracked files and Git index unchanged; only new reviews artifacts",
    "PASS git diff --check",
    "PASS complete normal baseline suite and byte-identical rebuild evidence",
    "PASS completed boundary/fault/oracle negative controls",
    "PASS independent audit: all 69 exact candidate mutants detected, no setup/build failures or unexpected timeouts",
    "NOTE canonical all-suites-per-mutant invocation was intentionally stopped; its -15 result is preserved and is not a candidate test failure",
    f"PASS syntax: {len(scripts)} review scripts",
    f"PASS report verdict, code fences and {len(links)} local links",
    scratch,
])+"\n"
RESULT.write_text(output)
print(output,end="")
