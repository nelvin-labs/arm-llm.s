"""Stop only the review-owned redundant canonical mutation run, retain its files."""
from pathlib import Path
import os
import re
import signal

ROOT = Path(__file__).resolve().parents[1]
WORK = Path(re.search(r"M03_WORKSPACE=(.*)", (ROOT / "reviews/m03-candidate-evidence.txt").read_text()).group(1))
assert WORK.parent == Path("/tmp") and WORK.name.startswith("arm-llm-m03-review-")
processes = {}
for entry in Path("/proc").iterdir():
    if not entry.name.isdigit():
        continue
    try:
        cmd=(entry / "cmdline").read_bytes().split(b"\0")
        stat=(entry / "stat").read_text().rsplit(")",1)[1].split()
        processes[int(entry.name)] = (int(stat[1]),cmd)
    except (OSError,ValueError,IndexError):
        continue
parents=[pid for pid,(_,cmd) in processes.items() if b"tools/mutation_test.py" in cmd and str(WORK / "mutants").encode() in cmd]
assert len(parents)==1,parents
descendants=set(parents)
while True:
    found={pid for pid,(ppid,_) in processes.items() if ppid in descendants}
    if found<=descendants:
        break
    descendants |= found
for pid in descendants-set(parents):
    try:
        cwd=(Path("/proc") / str(pid) / "cwd").resolve(strict=True)
        assert cwd.is_relative_to(WORK / "mutants"),(pid,cwd)
    except FileNotFoundError:
        pass
lines=["Canonical all-suites-per-mutant run stopped in favor of short-circuit detection.",
       "No canonical 69/69 result claimed; baseline make test/debug/ELF/rebuild finished successfully.",
       "Target: " + str(WORK / "mutants")]
for pid in sorted(descendants,reverse=True):
    try:
        os.kill(pid,signal.SIGTERM)
        lines.append(f"Sent SIGTERM to verified review-owned PID {pid}")
    except ProcessLookupError:
        pass
output="\n".join(lines)+"\n"
(ROOT / "reviews/m03-mutation-orchestration.txt").write_text(output)
print(output,end="")
