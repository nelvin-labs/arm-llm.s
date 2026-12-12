"""Check new review/study links, Python syntax and the exact educational examples."""
import ast
from pathlib import Path
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
STUDY = ROOT.parent / "ARM64-LLM-Study"
files = [ROOT / "AGENTS.md", ROOT / "reviews/milestone-00.md",
         ROOT / "reviews/milestone-01.md", *STUDY.glob("*.md")]
for path in files:
    content = path.read_text()
    assert sum(line.startswith("```") for line in content.splitlines()) % 2 == 0, path
    for target in re.findall(r"\]\(([^)]+)\)", content):
        if target.startswith(("https://", "http://", "#")):
            continue
        assert (path.parent / target).exists(), (path, target)
    print(f"PASS Markdown fences/local links: {path.relative_to(ROOT.parent)}", flush=True)
for path in (ROOT / "reviews").glob("*.py"):
    ast.parse(path.read_text(), filename=str(path))
    print(f"PASS Python syntax: {path.name}", flush=True)
guide = (STUDY / "00-Development-Environment.md").read_text()
assert len(re.findall(r"^## (?:[1-9]|10)\. ", guide, re.M)) == 10
exercise_section = guide.split("### Exercise 2 — Reproduce", 1)[1]
setup = re.search(r"```bash\n(.*?)```", exercise_section, re.S).group(1)
answers = guide.split("## Worked answers", 1)[1]
solution = re.search(r"```bash\n(.*?)```", answers, re.S).group(1)
script = setup + "\n" + solution + '\nprintf "EXERCISE_BINARY=%s/no-newline\\n" "$scratch"\n'
print("COMMAND: execute exact exercise-2 setup and worked-answer Bash blocks", flush=True)
p = subprocess.run(["bash", "-euc", script], cwd=ROOT, capture_output=True, timeout=30)
print(p.stdout.decode(), end="", flush=True)
print(p.stderr.decode(), end="", flush=True)
assert p.returncode == 0
assert "Expected: byte sequences differ" in p.stdout.decode()
binary = re.search(r"EXERCISE_BINARY=(.*)", p.stdout.decode()).group(1)
checker = Path(tempfile.mkdtemp(prefix="arm64-study-checker-")) / "checker.py"
checker.write_text(re.search(r"```python\n(.*?)```", answers, re.S).group(1))
primary = (ROOT / "reviews/milestone-0-evidence.txt").read_text()
workspace = Path(re.search(r"ISOLATED_WORKSPACE=(.*)", primary).group(1))
for name, artifact, expected in [("original", workspace / "checkout/build/smoke", 0),
                                 ("missing newline", binary, 1)]:
    print(f"COMMAND: exercise-3 Python checker against {name}", flush=True)
    result = subprocess.run(["python3", checker, artifact], capture_output=True, timeout=30)
    print(result.stdout.decode() + result.stderr.decode(), end="", flush=True)
    print(f"EXIT={result.returncode}", flush=True)
    assert result.returncode == expected
print("ARTIFACT VALIDATION COMPLETED", flush=True)
