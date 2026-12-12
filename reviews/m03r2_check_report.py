"""Check second-round M3 evidence and reports; no builds or candidate edits."""
import ast
import hashlib
from pathlib import Path
import re
import subprocess

ROOT=Path(__file__).resolve().parents[1]
SHA="d20f00ff9004a04062a77e77e479ea584bfe189f"
RESULT=ROOT/"reviews/m03r2-report-validation.txt"
RESULT.write_text("Artifact validation in progress; not a pass result.\n")
GIT=["git","-c","core.autocrlf=true","-c","core.filemode=false"]
assert subprocess.check_output([*GIT,"rev-parse","HEAD"],cwd=ROOT).decode().strip()==SHA
assert subprocess.check_output([*GIT,"diff","--name-only"],cwd=ROOT,text=True).splitlines()==["reviews/milestone-03.md"]
assert not subprocess.check_output([*GIT,"diff","--cached","--name-only"],cwd=ROOT)
subprocess.run([*GIT,"diff","--check"],cwd=ROOT,check=True)
old=subprocess.check_output([*GIT,"show",SHA+":reviews/milestone-03.md"],cwd=ROOT)
assert (ROOT/"reviews/milestone-03-round-1.md").read_bytes()==old
status=subprocess.check_output([*GIT,"status","--porcelain"],cwd=ROOT,text=True)
assert all(line.startswith("?? reviews/") or line==" M reviews/milestone-03.md" for line in status.splitlines())
markers={"m03r2-candidate-evidence.txt":"M03R2 CANDIDATE CHECKS COMPLETED",
         "m03r2-mutation-evidence.txt":"M03R2 STAGED MUTATION AUDIT COMPLETED",
         "m03r2-probe-evidence.txt":"M03R2 INDEPENDENT PROBES COMPLETED",
         "m03r2-leak-control-evidence.txt":"M03R2 LEAK NEGATIVE CONTROL COMPLETED"}
for name,marker in markers.items():
    text=(ROOT/"reviews"/name).read_text()
    assert SHA in text and marker in text,name
primary=(ROOT/"reviews/m03r2-candidate-evidence.txt").read_text()
for expected in ("unit tests: 766 passed, 0 failed","kernel tests: 431 passed, 0 failed",
                 "tokenizer/sampler tests: 78 passed, 0 failed","generation/clock tests: 104 passed, 0 failed",
                 "cli tests: 101 passed, 0 failed","PASS byte-identical production rebuild"):
    assert expected in primary,expected
mutation=(ROOT/"reviews/m03r2-mutation-evidence.txt").read_text()
assert "INDEPENDENT_MUTATION_AUDIT=73/73" in mutation
assert sorted(map(int,re.findall(r"^\[(\d+)\].*KILLED",mutation,re.M)))==list(range(1,74))
for unexpected in ("BUILD FAILURE","SETUP ERROR","UNEXPECTED TIMEOUT","NOT DETECTED","SURVIVED"):
    assert unexpected not in mutation,unexpected
probes=(ROOT/"reviews/m03r2-probe-evidence.txt").read_text()
assert "M03R2_INDEPENDENT_CHECKS passed=97 failed=0 abi_calls=38" in probes
assert probes.count("PASS independent oracle ")==6
scripts=sorted((ROOT/"reviews").glob("m03r2_*.py"))
for script in scripts:ast.parse(script.read_text(),filename=str(script))
report=ROOT/"reviews/milestone-03.md"
text=report.read_text()
assert SHA in text and "**Final verdict: APPROVED**" in text
study=ROOT.parent/"ARM64-LLM-Study"
docs=[report,study/"03-Tokenizer-Sampling-and-Generation.md",study/"README.md",study/"Glossary.md"]
links=0
for doc in docs:
    content=doc.read_text()
    assert content.count("```")%2==0,doc
    for link in re.findall(r"\]\(([^)]+)\)",content):
        if link.startswith(("https:","http:")):continue
        target=link.split("#",1)[0]
        if target:assert (doc.parent/target).is_file(),(doc,target)
        links+=1
guide=docs[1].read_text()
assert SHA in guide and "## Worked answers" in guide and "### Advanced" in guide
work=Path(re.search(r"M03R2_WORKSPACE=(.*)",primary).group(1))
digest=re.search(r"PRODUCTION_SHA256=([0-9a-f]{64})",primary).group(1)
assert digest=="6ad94fd5977346078b4b65ea245ff2ab062213f98294fe0407e97c94292732ab"
assert "PASS isolated candidate Git status clean" in primary
if (work/"checkout").exists():
    assert subprocess.check_output(["git","rev-parse","HEAD"],cwd=work/"checkout").decode().strip()==SHA
    assert not subprocess.check_output(["git","status","--porcelain"],cwd=work/"checkout")
    binary=(work/"checkout/build/arm-llm").read_bytes()
    assert hashlib.sha256(binary).hexdigest()==digest
    assert binary==(work/"checkout/build/repro/arm-llm").read_bytes()
    scratch="PASS live temporary candidate cleanliness and production hash/rebuild bytes rechecked"
else:
    scratch="NOTE temporary checkout no longer present; clean status/hash/byte equality checked during completed run; saved evidence retained"
output="\n".join([
    "Reviewed SHA verified: "+SHA,
    "PASS round-1 report archived byte for byte",
    "PASS only tracked repository change is the canonical M3 report; Git index unchanged",
    "PASS git diff --check; production/test/instruction files untouched",
    "PASS completed baseline, 73/73 exact candidate mutations, independent clock/cleanup/oracle controls",
    "PASS extra leak negative control: committed suite blind spot distinguished from actual candidate behavior",
    f"PASS syntax: {len(scripts)} round-2 review scripts",
    f"PASS {len(docs)} report/study documents, {links} local links and balanced code fences",
    "PASS exact SHA, approval verdict and study exercise/answer sections",
    scratch,
])+"\n"
RESULT.write_text(output)
print(output,end="")
