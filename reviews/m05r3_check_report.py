"""Verify final round-3 report, source isolation, evidence and study links."""
import ast
import hashlib
from pathlib import Path
import re
import subprocess

ROOT=Path(__file__).resolve().parents[1]
SHA="f1387f16b5f1a239f9ac2c40317fbfa1c28e6f45"
primary=(ROOT/"reviews/m05r3-candidate-evidence.txt").read_text()
mutation=(ROOT/"reviews/m05r3-mutation-evidence.txt").read_text()
report=(ROOT/"reviews/milestone-05.md").read_text()
TREE=Path(re.search(r"M05R3_WORKSPACE=(.*)",primary).group(1))/"checkout"
STUDY=ROOT.parent/"ARM64-LLM-Study"
def git(*args,cwd=ROOT,native=True):
    return subprocess.check_output(["git.exe" if native else "git",*args],cwd=cwd)
with (ROOT/"reviews/m05r3-artifact-check.txt").open("w",buffering=1) as log:
    def check(label,okay):
        assert okay,label
        print("PASS "+label,file=log,flush=True)
    check("source HEAD unchanged",git("rev-parse","HEAD").decode().strip()==SHA)
    check("only canonical tracked report modified",git("diff","--name-only").decode().strip()=="reviews/milestone-05.md")
    check("no staged changes",not git("diff","--cached","--name-only"))
    lines=git("status","--porcelain","-uall").decode().splitlines()
    check("all repository changes confined to reviews",all(s[3:].startswith("reviews/") for s in lines))
    old=git("show",SHA+":reviews/milestone-05.md")
    check("round-2 archive byte exact",(ROOT/"reviews/milestone-05-round-2.md").read_bytes()==old)
    check("round-1 archive preserved",not git("diff","--","reviews/milestone-05-round-1.md"))
    check("main validation complete","M05R3 CANDIDATE CHECKS COMPLETED" in primary)
    for suite,count in (("unit",766),("fault-injection",48),("kernel",1096),("kernel",1100),("tokenizer/sampler",78),("generation/clock",104),("ownership/signal",289),("cli",105)):
        check(f"{suite} {count}",f"{suite} tests: {count} passed, 0 failed" in primary)
    for marker in ("check_mm_params self-test passed","count_positions self-test passed","count_engine_calls self-test passed",
                   "pi_ab_run controls passed","all 5 planted defects are caught","the engine makes all 255 forward calls",
                   "fixture-check self-test passed","ab_summary self-test: 10/10"):
        check(marker,marker in primary)
    entries=re.findall(r"^\[(\d+)\] (.*)$",mutation,re.M)
    check("99 exact unique mutant detections",len(entries)==99 and {int(i) for i,_ in entries}==set(range(1,100)) and all("KILLED" in s for _,s in entries))
    check("mutation audit complete","INDEPENDENT_MUTATION_AUDIT=99/99" in mutation and "M05R3 STAGED MUTATION AUDIT COMPLETED" in mutation)
    check("only documented expected FIFO timeout",[(i,s) for i,s in entries if "hang" in s.lower()]==[("13","drop O_NONBLOCK (FIFO hang): KILLED by expected FIFO hang in unit")])
    staged=Path(re.search(r"M05R3_STAGED_MUTANTS=(.*)",mutation).group(1))
    with (ROOT/"reviews/m05r3-new-mutant-assertions.txt").open("w") as out:
        for n in (25,*range(92,100)):
            data=(staged/f"mutant{n:02d}"/"kernels.txt").read_text()
            check(f"matmul mutant {n} killed by assertions",data.startswith("status=1\n") and "FAIL" in data and "kernel tests:" in data)
            out.write(f"MUTANT {n}\n{data}\n")
    evidence={}
    for name,marker in {"gate":"M05R3 GATE PROBES COMPLETED","helper":"M05R3 INDEPENDENT HELPER PROBES COMPLETED",
                        "counter":"M05R3 DIRECT COUNTER PROBES COMPLETED","workload":"M05R3 WORKLOAD AUDIT COMPLETED",
                        "benchmark":"M05R3 BENCHMARK AUDIT COMPLETED","noop":"M05R3 NOOP BUILD PROBE COMPLETED"}.items():
        evidence[name]=(ROOT/f"reviews/m05r3-{name}-evidence.txt").read_text()
        check(name+" evidence complete",marker in evidence[name])
    helper=evidence["helper"]
    check("9 real board-script prompt paths",helper.count("ACTUAL_BOARD_SCRIPT_PROMPT_CONTROL=")==9)
    check("7 individual remote status controls",helper.count("INDEPENDENT_REMOTE_FAILURE_CONTROL=")==7)
    check("both count status controls",helper.count("INDEPENDENT_COUNT_FAILURE_CONTROL=")==2)
    check("all 6 failed-build controls rejected",helper.count("INDEPENDENT_BUILD_FAILURE_CONTROL=")==6)
    check("4 invalid tokens refused before remote action",helper.count("INDEPENDENT_INVALID_TOKEN_CONTROL=")==4)
    check("new counter 64/222/255",all(f"actual_calls={n};" in evidence["counter"] for n in (64,222,255)))
    check("wrapped forward ABI and numerical probe","468 passed, 0 failed, 204 ABI-checked calls" in evidence["counter"])
    check("all exit statuses preserved",all(f"COUNTER_EXIT_CONTROL status={n}; calls=0;" in evidence["counter"] for n in (0,1,2)))
    check("three independently counted engines",evidence["workload"].count("calls=255, stdout-sha256=")==3)
    check("archived binary reproduced","ARCHIVED_ATTENTION_SHA256=8ce3a46dd7f312c5" in evidence["workload"])
    check("21 native datasets audited","PASS recomputed 21 complete 10-pair A/B logs" in evidence["benchmark"])
    canonical=(ROOT/"reviews/m05r3-mutator-controls.txt").read_text()
    check("canonical mutator healthy and setup controls","M05R3 CANONICAL MUTATOR CONTROLS COMPLETED" in canonical and "[00] healthy control (no mutation): every suite passes" in canonical and "mutation test: 1/1 mutants killed (subset)" in canonical and "SETUP ERROR: no generated models" in canonical)
    check("exact clean candidate checkout",git("rev-parse","HEAD",cwd=TREE,native=False).decode().strip()==SHA and not git("status","--porcelain",cwd=TREE,native=False))
    check("production/harness/oracles unchanged from round 1",not git("diff","--name-only","c1076c9",SHA,"--","src/","tests/harness/","tests/oracle/",cwd=TREE,native=False))
    check("registered mutants unchanged from round 2",not git("diff","--name-only","ad7f69e",SHA,"--","tools/mutation_test.py",cwd=TREE,native=False))
    release=(TREE/"build/arm-llm").read_bytes()
    digest=hashlib.sha256(release).hexdigest()
    check("production hash and length",digest=="4dfcd6d55a7a69ae47d453459dfc083fddce6c7299f3ea3e7b1d50f19dec11bb" and len(release)==211712 and digest in report)
    check("independent release rebuild matches",release==(TREE/"build/repro/arm-llm").read_bytes())
    symbols=subprocess.check_output(["aarch64-linux-gnu-nm","-a",TREE/"build/arm-llm"])
    check("no counter wrapper in production",b"__wrap_" not in symbols and b"fwd_calls" not in symbols)
    check("report SHA date verdict",SHA in report and "2026-12-01" in report and "**Final verdict: APPROVED.**" in report)
    for number in range(1,13): check(f"M05-{number:02d} accounted for",f"M05-{number:02d}" in report)
    for path in (ROOT/"reviews").glob("m05r3*.py"): ast.parse(path.read_text(),filename=str(path))
    check("reviewer Python syntax",True)
    for path in (ROOT/"reviews/milestone-05.md",STUDY/"05-AdvSIMD-and-Controlled-Optimization.md",STUDY/"README.md",STUDY/"Glossary.md"):
        content=path.read_text()
        for link in re.findall(r"\]\(([^)]+)\)",content):
            if link.startswith(("http://","https://")): continue
            check(path.name+" link "+link,(path.parent/link.split("#")[0]).is_file())
    guide=(STUDY/"05-AdvSIMD-and-Controlled-Optimization.md").read_text()
    check("study guide tied to exact approval",SHA in guide and "**APPROVED**" in guide and "did not operate the physical Pi" in guide)
    print("M05R3 FINAL ARTIFACT CHECKS COMPLETED",file=log,flush=True)
print("M05R3 FINAL ARTIFACT CHECKS COMPLETED")
