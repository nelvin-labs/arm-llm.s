"""Validate round-2 evidence, report archive and educational artifacts."""
import ast
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]
SHA = "cbbc95bda3906d2b06cc3a3ff0cbc56bb8e1e709"
RESULT = ROOT / "reviews/m02r2-report-validation.txt"
RESULT.write_text("Artifact validation in progress; not a pass result.\n")
GIT = ["git", "-c", "core.autocrlf=true", "-c", "core.filemode=false"]
# Per-command checkout interpretation only: no configuration is written.
assert subprocess.check_output([*GIT, "rev-parse", "HEAD"], cwd=ROOT, text=True).strip() == SHA
assert subprocess.check_output([*GIT, "diff", "--name-only"], cwd=ROOT, text=True).splitlines() == ["reviews/milestone-02.md"]
assert not subprocess.check_output([*GIT, "diff", "--cached", "--name-only"], cwd=ROOT)
subprocess.run([*GIT, "diff", "--check"], cwd=ROOT, check=True)
old = subprocess.check_output([*GIT, "show", SHA + ":reviews/milestone-02.md"], cwd=ROOT)
archive = (ROOT / "reviews/milestone-02-round-1.md").read_bytes()
assert archive == old, "historical report archive changed"
status = subprocess.check_output([*GIT, "status", "--porcelain"], cwd=ROOT, text=True)
assert all(line.startswith("?? reviews/") or line == " M reviews/milestone-02.md" for line in status.splitlines())
report = ROOT / "reviews/milestone-02.md"
s = report.read_text()
assert SHA in s and "**Final verdict: APPROVED**" in s
for name, marker in (("m02r2-candidate-evidence.txt", "M02R2 CANDIDATE CHECKS COMPLETED"),
                     ("m02r2-probe-evidence.txt", "M02R2 ADDITIONAL PROBES COMPLETED")):
    data = (ROOT / "reviews" / name).read_text()
    assert SHA in data and marker in data
primary = (ROOT / "reviews/m02r2-candidate-evidence.txt").read_text()
assert "mutation test: 43/43 mutants killed" in primary
assert "SETUP ERROR" not in primary and "does not build" not in primary
assert "kernel tests: 431 passed, 0 failed" in primary
extra = (ROOT / "reviews/m02r2-probe-evidence.txt").read_text()
assert "ADVERSARIAL_PROBES pass=30 fail=0 abi_calls=4" in extra
assert "kernel tests: 424 passed, 0 failed" in extra
scripts = sorted((ROOT / "reviews").glob("m02r2_*.py"))
for script in scripts:
    ast.parse(script.read_text(), filename=str(script))
study = ROOT.parent / "ARM64-LLM-Study"
docs = [report, study / "02-Scalar-Numerical-Engine.md", study / "README.md", study / "Glossary.md"]
links = 0
for doc in docs:
    content = doc.read_text()
    assert content.count("```") % 2 == 0, doc
    for target in re.findall(r"\]\(([^)]+)\)", content):
        if target.startswith(("http:", "https:")):
            continue
        target = target.split("#", 1)[0]
        if target:
            assert (doc.parent / target).is_file(), (doc, target)
            links += 1
guide = (study / "02-Scalar-Numerical-Engine.md").read_text()
assert SHA in guide and "## Worked answers" in guide and "### 3 — Advanced" in guide
assert "## Research perspective and further reading" in guide
output = "\n".join([
    "Reviewed SHA verified: " + SHA,
    "Reviewer-tool correction: first artifact check stopped on its not-yet-created result-file link; corrected and rerun.",
    "PASS original round-1 report archived byte for byte",
    "PASS only existing tracked change is the canonical M2 report; index unchanged",
    "PASS git diff --check; no production/test/instruction edits",
    "PASS completed full suite and 43/43 mutants without setup/build failures",
    "PASS 30 independent probes and 424 diagnostic-harness checks",
    f"PASS syntax: {len(scripts)} round-2 scripts",
    f"PASS report/study artifacts: {len(docs)} documents, {links} local links, balanced code fences",
    "PASS exact SHA, final verdict and educational exercise/answer sections",
]) + "\n"
RESULT.write_text(output)
print(output, end="")
