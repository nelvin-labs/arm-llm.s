"""Final artifact/evidence consistency checks; no production changes or builds."""
import ast
import hashlib
from pathlib import Path
import re
import subprocess

ROOT=Path(__file__).resolve().parents[1]
SHA="c1076c98f0ab4cb2fbd79aca5bc3532bc528d01c"
primary=(ROOT/"reviews/m05-candidate-evidence.txt").read_text()
mutation=(ROOT/"reviews/m05-mutation-evidence.txt").read_text()
report=(ROOT/"reviews/milestone-05.md").read_text()
TREE=Path(re.search(r"M05_WORKSPACE=(.*)",primary).group(1))/"checkout"
with (ROOT/"reviews/m05-artifact-check.txt").open("w",buffering=1) as log:
    def check(label,okay):
        assert okay,label
        print("PASS "+label,file=log)
    def git(*args,cwd=ROOT,windows=True):
        return subprocess.check_output(["git.exe" if windows else "git",*args],cwd=cwd)
    check("source SHA unchanged",git("rev-parse","HEAD").decode().strip()==SHA)
    check("existing files unchanged",not git("diff","--name-only"))
    check("no staged changes",not git("diff","--cached","--name-only"))
    lines=git("status","--porcelain","-uall").decode().splitlines()
    check("all new files under reviews",all(s.startswith("?? reviews/") for s in lines))
    check("primary run complete","M05 CANDIDATE CHECKS COMPLETED" in primary)
    for suite,count in (("unit",766),("fault-injection",48),("kernel",1096),("kernel",1100),("tokenizer/sampler",78),("generation/clock",104),("ownership/signal",289),("cli",105)):
        check(f"{suite} {count}",f"{suite} tests: {count} passed, 0 failed" in primary)
    check("99-mutant completion","INDEPENDENT_MUTATION_AUDIT=99/99" in mutation and "M05 STAGED MUTATION AUDIT COMPLETED" in mutation)
    entries=re.findall(r"^\[(\d+)\] (.*)$",mutation,re.M)
    check("99 unique detections",len(entries)==99 and {int(i) for i,_ in entries}==set(range(1,100)) and all("KILLED" in s for _,s in entries))
    check("only expected FIFO timeout",[(i,s) for i,s in entries if "hang" in s.lower()]==[("13","drop O_NONBLOCK (FIFO hang): KILLED by expected FIFO hang in unit")])
    extra=Path(re.search(r"M05_STAGED_MUTANTS=(.*)",mutation).group(1))
    with (ROOT/"reviews/m05-new-mutant-assertions.txt").open("w") as out:
        for i in (25,*range(92,100)):
            data=(extra/f"mutant{i:02d}"/"kernels.txt").read_text()
            check(f"matmul mutant {i} assertion detection",data.startswith("status=1\n") and "FAIL" in data and "kernel tests:" in data)
            out.write(f"MUTANT {i}\n{data}\n")
    markers={"variant":"M05 INDEPENDENT VARIANTS COMPLETED: 45/45",
        "gate":"M05 GATE PROBES COMPLETED","scalar-gate":"M05 SCALAR GATE PROBE COMPLETED",
        "benchmark":"M05 BENCHMARK AUDIT COMPLETED","stream":"M05 STREAM BOUNDARY PROBE COMPLETED",
        "workload":"M05 WORKLOAD COUNT COMPLETED"}
    evidence={}
    for name,marker in markers.items():
        evidence[name]=(ROOT/f"reviews/m05-{name}-evidence.txt").read_text()
        check(name+" probe complete",marker in evidence[name])
    check("45 x 1608 calls pass",evidence["variant"].count("cases=1608 failures=0")==45)
    check("scalar failure reproduced","emulator exit 37" in evidence["scalar-gate"])
    check("ISA status false pass reproduced","ISA_RC=1; KERNEL_RC=0; GATE_EXIT=0" in evidence["gate"])
    check("stale/invalid configuration reproduced","invalid-A3-exit=0" in evidence["gate"])
    check("sample-count false KEEP reproduced","SUMMARY_CONTROL=one-pair; ACCEPTED_KEEP=1" in evidence["gate"])
    check("benchmark overflow reproduced","index 64 out of bounds" in evidence["stream"])
    check("both 222-call outcomes confirmed",evidence["workload"].count("actual-forward-calls=222")==2)
    check("19 native datasets audited","PASS recomputed 19 complete 10-pair A/B logs" in evidence["benchmark"])
    check("exact candidate and clean clone",git("rev-parse","HEAD",cwd=TREE,windows=False).decode().strip()==SHA and not git("status","--porcelain",cwd=TREE,windows=False))
    for name in ("kernels","attention"):
        check("frozen scalar Git-blob provenance "+name,
            git("show",f"3a5e8c8:src/asm/{name}.s",cwd=TREE,windows=False)==
            git("show",SHA+f":tests/oracle/{name}_scalar.s",cwd=TREE,windows=False))
    check("production attention unchanged",git("show","3a5e8c8:src/asm/attention.s",cwd=TREE,windows=False)==git("show",SHA+":src/asm/attention.s",cwd=TREE,windows=False))
    digest=hashlib.sha256((TREE/"build/arm-llm").read_bytes()).hexdigest()
    check("binary unchanged",digest=="4dfcd6d55a7a69ae47d453459dfc083fddce6c7299f3ea3e7b1d50f19dec11bb" and digest in report)
    check("report final and exact SHA","**Final verdict: REVISE.**" in report and SHA in report and "still in progress" not in report and "Audit pending" not in report)
    for number in range(1,8): check(f"finding M05-{number:02d}",f"M05-{number:02d}" in report)
    for path in (ROOT/"reviews").glob("m05*.py"): ast.parse(path.read_text(),filename=str(path))
    check("reviewer Python syntax",True)
    for link in re.findall(r"\]\(([^)]+)\)",report):
        if not link.startswith("https://"): check("report link "+link,(ROOT/"reviews"/link).is_file())
    print("M05 FINAL ARTIFACT CHECKS COMPLETED",file=log)
