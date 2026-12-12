"""Check review artifacts without rebuilding or changing candidate files."""
import ast
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]
SHA = "3d4ef84475abbd17cf62bf407b13d2d33849cf99"
# Match Windows checkout interpretation for this read-only WSL inspection.
# These per-command options do not write Git configuration.
GIT = ["git", "-c", "core.autocrlf=true", "-c", "core.filemode=false"]
assert subprocess.check_output([*GIT, "rev-parse", "HEAD"], cwd=ROOT, text=True).strip() == SHA
assert not subprocess.check_output([*GIT, "diff", "--name-only"], cwd=ROOT, text=True)
assert not subprocess.check_output([*GIT, "diff", "--cached", "--name-only"], cwd=ROOT, text=True)
subprocess.run([*GIT, "diff", "--check"], cwd=ROOT, check=True)
status = subprocess.check_output([*GIT, "status", "--porcelain"], cwd=ROOT, text=True)
assert all(line.startswith("?? reviews/") for line in status.splitlines())
report = ROOT / "reviews/milestone-02.md"
content = report.read_text()
assert SHA in content and "**Final verdict: REVISE.**" in content
assert content.count("```") % 2 == 0
links = re.findall(r"\]\(([^)]+)\)", content)
for link in links:
    assert (report.parent / link).is_file(), link
scripts = sorted((ROOT / "reviews").glob("m02_*.py"))
for script in scripts:
    ast.parse(script.read_text(), filename=str(script))
markers = {
    "m02-candidate-evidence.txt": "M02 CANDIDATE CHECKS COMPLETED",
    "m02-numeric-probe-evidence.txt": "M02 ADDITIONAL NUMERICAL PROBES COMPLETED",
    "m02-rope-short-evidence.txt": "M02 REAL-MODEL ROPE REPRODUCTION COMPLETED",
    "m02-rope-evidence.txt": "M02 REAL-MODEL ROPE REPRODUCTION COMPLETED",
    "m02-finite-evidence.txt": "M02 FINITE AUDIT COMPLETED",
}
for name, marker in markers.items():
    assert marker in (ROOT / "reviews" / name).read_text(), name
lines = [
    "Reviewed SHA verified: " + SHA,
    "PASS existing tracked files and Git index unchanged; git diff --check",
    f"PASS report verdict, fenced code blocks, {len(links)} local links",
    f"PASS Python syntax: {len(scripts)} review scripts",
    f"PASS completion markers: {len(markers)} independent evidence logs",
    "PASS changes limited to new review artifacts",
]
output = "\n".join(lines) + "\n"
(ROOT / "reviews/m02-report-validation.txt").write_text(output)
print(output, end="")
