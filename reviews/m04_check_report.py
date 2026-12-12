"""Final evidence/artifact consistency checks; no production changes or builds."""
import ast
import hashlib
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]
SHA = "19af304b0d1f2551326dd5161e74c87362cd4eac"
primary = (ROOT / "reviews/m04-candidate-evidence.txt").read_text()
mutation = (ROOT / "reviews/m04-mutation-evidence.txt").read_text()
extra = (ROOT / "reviews/m04-adversarial-evidence.txt").read_text()
report = (ROOT / "reviews/milestone-04.md").read_text()
tree = Path(re.search(r"M04_WORKSPACE=(.*)", primary).group(1)) / "checkout"
with (ROOT / "reviews/m04-artifact-check.txt").open("w", buffering=1) as log:
    def checked(label, condition):
        assert condition, label
        print("PASS " + label, file=log)
    # The shared source is a Windows Git checkout; use its native Git/settings.
    # Linux Git interprets the existing reference checkout's CRLF files differently.
    checked("exact candidate SHA in source checkout", subprocess.check_output(["git.exe", "rev-parse", "HEAD"], cwd=ROOT).decode().strip() == SHA)
    checked("existing source/review files unchanged", subprocess.check_output(["git.exe", "diff", "--exit-code"], cwd=ROOT) == b"")
    checked("no staged changes", subprocess.check_output(["git.exe", "diff", "--cached", "--exit-code"], cwd=ROOT) == b"")
    status = subprocess.check_output(["git.exe", "status", "--porcelain", "-uall"], cwd=ROOT).decode().splitlines()
    checked("all new files confined to reviews", all(line.startswith("?? reviews/") for line in status))
    checked("complete primary validation", "M04 CANDIDATE CHECKS COMPLETED" in primary)
    for suite, count in (("unit",766),("fault-injection",48),("kernel",431),("tokenizer/sampler",78),("generation/clock",104),("ownership/signal",283),("cli",105)):
        checked(f"{suite} count", f"{suite} tests: {count} passed, 0 failed" in primary)
    checked("complete 86-mutation audit", "INDEPENDENT_MUTATION_AUDIT=86/86" in mutation and "M04 STAGED MUTATION AUDIT COMPLETED" in mutation)
    entries = re.findall(r"^\[(\d+)\] (.*)$", mutation, re.M)
    checked("86 unique completed mutants", len(entries) == 86 and {int(i) for i,_ in entries} == set(range(1,87)))
    checked("no build/setup errors or unexpected timeouts", all("KILLED" in line for _,line in entries))
    checked("only expected FIFO hang", [(i,line) for i,line in entries if "hang" in line.lower()] == [("13", "drop O_NONBLOCK (FIFO hang): KILLED by expected FIFO hang in unit")])
    checked("adversarial checks complete", "M04 ADVERSARIAL CHECKS COMPLETED" in extra)
    checked("mask defect and bounded watchdog reproduced", "BLOCKED_SIGBUS_POLICY_VIOLATION=1" in extra and "blocked-before-init: exit=-1 signal=9 watchdog-timeout=1 exact-diagnostic=0 stderr=<empty>" in extra)
    checked("syscall controls pass", "SYSCALL_BOUNDARY_FAILURES=0" in extra)
    checked("delayed disconnect control passes", "result=-32 writes=2 EAGAIN=1 ppoll=1 revents=0x8 layout/alignment-errors=0 ABI=preserved PASS" in extra)
    checked("report final verdict and SHA", "**Final verdict: REVISE.**" in report and SHA in report and "Review in progress" not in report)
    checked("report mutation result", "86/86" in report)
    for path in (ROOT / "reviews").glob("m04*.py"):
        ast.parse(path.read_text(), filename=str(path))
    checked("reviewer Python syntax", True)
    for link in re.findall(r"\]\(([^)]+)\)", report):
        if not link.startswith("https://"):
            checked("report link " + link, (ROOT / "reviews" / link).is_file())
    checked("temporary checkout still exact and clean", subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=tree).decode().strip() == SHA and not subprocess.check_output(["git", "status", "--porcelain"], cwd=tree))
    digest = hashlib.sha256((tree / "build/arm-llm").read_bytes()).hexdigest()
    checked("verified production binary unchanged", digest == "a568834775c50c26b12d92876f46a6b374b3b9329a1b521a5cf0d499b42416e5" and digest in report)
    print("M04 FINAL ARTIFACT CHECKS COMPLETED", file=log)
