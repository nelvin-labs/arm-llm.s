"""Archive previous report or check final round-2 review artifacts, without builds."""
import ast
import hashlib
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
SHA = "3a5e8c8cc2dfdebafbd9677e6154d20ace946e53"
archive = ROOT / "reviews/milestone-04-round-1.md"
old = subprocess.check_output(["git.exe", "show", SHA + ":reviews/milestone-04.md"], cwd=ROOT)
if "--archive" in sys.argv:
    assert not archive.exists() or archive.read_bytes() == old
    archive.write_bytes(old)
    print("PASS round-1 report archived byte for byte from candidate Git blob")
    sys.exit(0)
primary = (ROOT / "reviews/m04r2-candidate-evidence.txt").read_text()
mutation = (ROOT / "reviews/m04r2-mutation-evidence.txt").read_text()
extra = (ROOT / "reviews/m04r2-adversarial-evidence.txt").read_text()
report = (ROOT / "reviews/milestone-04.md").read_text()
tree = Path(re.search(r"M04R2_WORKSPACE=(.*)", primary).group(1)) / "checkout"
with (ROOT / "reviews/m04r2-artifact-check.txt").open("w", buffering=1) as log:
    def checked(label, condition):
        assert condition, label
        print("PASS " + label, file=log)
    def git(*args):
        return subprocess.check_output(["git.exe", *args], cwd=ROOT).decode().strip()
    checked("source checkout exact SHA", git("rev-parse", "HEAD") == SHA)
    checked("only canonical report modified", git("diff", "--name-only") == "reviews/milestone-04.md")
    checked("no staged changes", not git("diff", "--cached", "--name-only"))
    changed = subprocess.check_output(["git.exe", "status", "--porcelain", "-uall"], cwd=ROOT).decode().splitlines()
    checked("all repository changes under reviews", all(line[3:].startswith("reviews/") for line in changed))
    checked("round-1 archive exact", archive.read_bytes() == old)
    checked("primary validation complete", "M04R2 CANDIDATE CHECKS COMPLETED" in primary)
    for suite, count in (("unit",766),("fault-injection",48),("kernel",431),("tokenizer/sampler",78),("generation/clock",104),("ownership/signal",289),("cli",105)):
        checked(suite + " count", f"{suite} tests: {count} passed, 0 failed" in primary)
    entries = re.findall(r"^\[(\d+)\] (.*)$", mutation, re.M)
    checked("91 unique detected mutations", len(entries) == 91 and {int(i) for i,_ in entries} == set(range(1,92)) and all("KILLED" in line for _,line in entries))
    checked("mutation completion", "INDEPENDENT_MUTATION_AUDIT=91/91" in mutation and "M04R2 STAGED MUTATION AUDIT COMPLETED" in mutation)
    checked("only expected FIFO hang", [(i,line) for i,line in entries if "hang" in line.lower()] == [("13", "drop O_NONBLOCK (FIFO hang): KILLED by expected FIFO hang in unit")])
    mutants = Path(re.search(r"M04R2_STAGED_MUTANTS=(.*)", mutation).group(1))
    with (ROOT / "reviews/m04r2-new-mutant-assertions.txt").open("w") as assertions:
        for number in range(87,92):
            content = (mutants / f"mutant{number:02d}" / "own.txt").read_text()
            checked(f"new mutant {number} fails assertions", content.startswith("status=1\n") and "FAIL tests/harness/own_test.c:" in content)
            assertions.write(f"MUTANT {number}\n{content}\n")
    checked("adversarial checks complete", "M04R2 ADVERSARIAL CHECKS COMPLETED" in extra)
    checked("original mask reproduction fixed", "BLOCKED_SIGBUS_POLICY_VIOLATION=0" in extra and "blocked-before-init: exit=1 signal=0 watchdog-timeout=0 exact-diagnostic=1" in extra)
    checked("additional policy cases pass", "INDEPENDENT_POLICY_CASES=18/18" in extra and "before=0001000000000040 after=0001000000000000" in extra)
    checked("startup fault CLI passes", "PASS startup rt_sigprocmask error is reported before model open" in extra)
    checked("final approved report", "**Final verdict: APPROVED.**" in report and SHA in report and "Review in progress" not in report)
    checked("report mutation result", "91/91" in report)
    for path in (ROOT / "reviews").glob("m04r2*.py"):
        ast.parse(path.read_text(), filename=str(path))
    checked("reviewer Python syntax", True)
    for link in re.findall(r"\]\(([^)]+)\)", report):
        if not link.startswith("https://"):
            checked("report link " + link, (ROOT / "reviews" / link).is_file())
    checked("temporary checkout exact and clean", subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=tree).decode().strip() == SHA and not subprocess.check_output(["git", "status", "--porcelain"], cwd=tree))
    digest = hashlib.sha256((tree / "build/arm-llm").read_bytes()).hexdigest()
    checked("production binary unchanged", digest == "d68a983d702f61bc342a12ddf0f6e3292750728b089aa0b2c24ed0b952040c27" and digest in report)
    study = ROOT.parent / "ARM64-LLM-Study"
    guide = study / "04-System-Interface-and-Failure-Handling.md"
    checked("study guide baseline and verdict", SHA in guide.read_text() and "APPROVED" in guide.read_text())
    for name in ("README.md", "Glossary.md"):
        checked("study index/glossary link " + name, guide.name in (study / name).read_text())
    print("M04R2 FINAL ARTIFACT CHECKS COMPLETED", file=log)
