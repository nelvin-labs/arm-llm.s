"""Archive round 1 or verify round-2 review artifacts without modifying implementation."""
import ast
import hashlib
from pathlib import Path
import re
import subprocess
import sys
ROOT=Path(__file__).resolve().parents[1]
SHA="ad7f69ecc5af07baf45ac35b2c937fd5f99eced9"
old=subprocess.check_output(["git.exe","show",SHA+":reviews/milestone-05.md"],cwd=ROOT)
archive=ROOT/"reviews/milestone-05-round-1.md"
if "--archive" in sys.argv:
    assert not archive.exists() or archive.read_bytes()==old
    archive.write_bytes(old)
    print("PASS round-1 report archived byte for byte from candidate Git blob")
    sys.exit(0)
primary=(ROOT/"reviews/m05r2-candidate-evidence.txt").read_text()
mutation=(ROOT/"reviews/m05r2-mutation-evidence.txt").read_text()
report=(ROOT/"reviews/milestone-05.md").read_text()
TREE=Path(re.search(r"M05R2_WORKSPACE=(.*)",primary).group(1))/"checkout"
with (ROOT/"reviews/m05r2-artifact-check.txt").open("w",buffering=1) as log:
    def check(label,okay):
        assert okay,label
        print("PASS "+label,file=log)
    def git(*args,cwd=ROOT,native=True):
        return subprocess.check_output(["git.exe" if native else "git",*args],cwd=cwd)
    check("source SHA unchanged",git("rev-parse","HEAD").decode().strip()==SHA)
    check("only canonical report modified",git("diff","--name-only").decode().strip()=="reviews/milestone-05.md")
    check("no staged changes",not git("diff","--cached","--name-only"))
    lines=git("status","--porcelain","-uall").decode().splitlines()
    check("all repository changes under reviews",all(s[3:].startswith("reviews/") for s in lines))
    check("round-1 archive exact",archive.read_bytes()==old)
    check("primary complete","M05R2 CANDIDATE CHECKS COMPLETED" in primary)
    for suite,count in (("unit",766),("fault-injection",48),("kernel",1096),("kernel",1100),("tokenizer/sampler",78),("generation/clock",104),("ownership/signal",289),("cli",105)):
        check(f"{suite} {count}",f"{suite} tests: {count} passed, 0 failed" in primary)
    check("new full-suite controls completed","matmul parameter transitions:" in primary and "fixture-check self-test passed" in primary and "stream_read input checks:" in primary and "ab_summary self-test: 10/10" in primary)
    entries=re.findall(r"^\[(\d+)\] (.*)$",mutation,re.M)
    check("99 unique detections",len(entries)==99 and {int(i) for i,_ in entries}==set(range(1,100)) and all("KILLED" in s for _,s in entries))
    check("mutation audit complete","INDEPENDENT_MUTATION_AUDIT=99/99" in mutation and "M05R2 STAGED MUTATION AUDIT COMPLETED" in mutation)
    check("only expected FIFO timeout",[(i,s) for i,s in entries if "hang" in s.lower()]==[("13","drop O_NONBLOCK (FIFO hang): KILLED by expected FIFO hang in unit")])
    staged=Path(re.search(r"M05R2_STAGED_MUTANTS=(.*)",mutation).group(1))
    with (ROOT/"reviews/m05r2-new-mutant-assertions.txt").open("w") as out:
        for n in (25,*range(92,100)):
            data=(staged/f"mutant{n:02d}"/"kernels.txt").read_text()
            check(f"matmul mutant {n} assertion detection",data.startswith("status=1\n") and "FAIL" in data and "kernel tests:" in data)
            out.write(f"MUTANT {n}\n{data}\n")
    markers={"gate":"M05R2 GATE PROBES COMPLETED","failure":"M05R2 FAILURE PROPAGATION PROBES COMPLETED",
        "benchmark":"M05R2 BENCHMARK AUDIT COMPLETED","workload":"M05R2 WORKLOAD AUDIT COMPLETED",
        "output":"M05R2 OUTPUT NONINJECTIVITY PROOF COMPLETED","prompt":"M05R2 PROMPT QUOTING PROBE COMPLETED",
        "noop":"M05R2 NOOP BUILD PROBE COMPLETED"}
    evidence={}
    for name,marker in markers.items():
        evidence[name]=(ROOT/f"reviews/m05r2-{name}-evidence.txt").read_text()
        check(name+" evidence complete",marker in evidence[name])
    check("all three engine counts direct",evidence["workload"].count("DIRECT_ENGINE_COUNT ")==3 and evidence["workload"].count("calls=255, stdout-sha256=")==3)
    check("archived binary reproduced","ARCHIVED_ATTENTION_SHA256=8ce3a46dd7f312c5" in evidence["workload"])
    check("21 hardware datasets audited","PASS recomputed 21 complete 10-pair A/B logs" in evidence["benchmark"])
    check("three new defects reproduced","fail-all-reused=1; SCRIPT_EXIT=0" in evidence["failure"] and "emulator-exit=37; SCRIPT_EXIT=0" in evidence["failure"] and "pairs=1; SCRIPT_EXIT=0" in evidence["failure"] and "valid token choices" in evidence["output"])
    check("prompt quoting defect reproduced","prompt text became a shell command" in evidence["prompt"] and "prompt-case=apostrophe" in evidence["prompt"])
    canonical=(ROOT/"reviews/m05r2-mutator-controls.txt").read_text()
    check("canonical mutator controls complete","M05R2 CANONICAL MUTATOR CONTROLS COMPLETED" in canonical and "[00] healthy control (no mutation): every suite passes" in canonical and "mutation test: 1/1 mutants killed (subset)" in canonical and "SETUP ERROR: no generated models" in canonical)
    check("temporary checkout exact and clean",git("rev-parse","HEAD",cwd=TREE,native=False).decode().strip()==SHA and not git("status","--porcelain",cwd=TREE,native=False))
    check("production and numerical harness/oracles unchanged",not git("diff","--name-only","c1076c9",SHA,"--","src/","tests/harness/","tests/oracle/",cwd=TREE,native=False))
    digest=hashlib.sha256((TREE/"build/arm-llm").read_bytes()).hexdigest()
    check("production binary unchanged",digest=="4dfcd6d55a7a69ae47d453459dfc083fddce6c7299f3ea3e7b1d50f19dec11bb" and digest in report)
    check("report final exact SHA/date/verdict",SHA in report and "2026-12-01" in report and "**Final verdict: REVISE.**" in report and "Review in progress" not in report and "Audit pending" not in report)
    for number in range(1,12): check(f"finding M05-{number:02d} accounted for",f"M05-{number:02d}" in report)
    for path in (ROOT/"reviews").glob("m05r2*.py"): ast.parse(path.read_text(),filename=str(path))
    check("reviewer Python syntax",True)
    for link in re.findall(r"\]\(([^)]+)\)",report):
        if not link.startswith("https://"): check("report link "+link,(ROOT/"reviews"/link).is_file())
    print("M05R2 FINAL ARTIFACT CHECKS COMPLETED",file=log)
