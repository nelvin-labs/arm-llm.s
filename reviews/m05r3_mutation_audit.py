"""Audit all 99 unchanged candidate mutants, stopping after a meaningful detection.

The full unmodified candidate test suite must have passed first. Existing harnesses
are unmodified; targeted CLI controls are checked on the positive candidate before
being used on mutants. Build/setup errors and unexpected timeouts do not count.
"""
from concurrent.futures import ThreadPoolExecutor
import hashlib
import importlib.util
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import threading

ROOT = Path(__file__).resolve().parents[1]
SHA = "f1387f16b5f1a239f9ac2c40317fbfa1c28e6f45"
primary = (ROOT / "reviews/m05r3-candidate-evidence.txt").read_text()
assert "cli tests: 105 passed, 0 failed" in primary
assert "tokenizer/sampler tests: 78 passed, 0 failed" in primary
WORK = Path(re.search(r"M05R3_WORKSPACE=(.*)", primary).group(1))
TREE = WORK / "checkout"
assert subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=TREE).decode().strip() == SHA
EXTRA = Path(tempfile.mkdtemp(prefix="staged-mutants-", dir=WORK))
spec = importlib.util.spec_from_file_location("candidate_mutations", TREE / "tools/mutation_test.py")
module = importlib.util.module_from_spec(spec)
sys.dont_write_bytecode = True
spec.loader.exec_module(module)
assert len(module.MUTANTS) == 99
MODEL = TREE / "reference/stories15M.bin"
TOK = TREE / "reference/llama2.c/tokenizer.bin"
MODELS = TREE / "build/test/models"
Q = ["qemu-aarch64", "-cpu", "cortex-a53"]
LOGPATH = ROOT / "reviews/m05r3-mutation-evidence.txt"
lock = threading.Lock()

with LOGPATH.open("w", buffering=1) as log:
    def note(s):
        with lock:
            print(s, file=log, flush=True)
            print(s, flush=True)

    def execute(args, cwd=TREE, timeout=180, env=None):
        try:
            p = subprocess.run(list(map(str,args)), cwd=cwd, capture_output=True, timeout=timeout, env=env)
            return p.returncode,p.stdout,p.stderr
        except subprocess.TimeoutExpired as e:
            return "timeout",e.stdout or b"",e.stderr or b""

    note(f"REVIEWED_COMMIT={SHA}\nM05R3_STAGED_MUTANTS={EXTRA}")
    note("99 exact candidate mutation tuples; build/setup failures excluded; four workers; stop at first detecting test")
    # Targeted CLI controls, all independently validated on the healthy candidate.
    # Reference commands must exit zero; their stdout is preserved exactly.
    def reference(name, args):
        rc,out,err=execute([*Q,TREE / "build/test/run_ref_a64",MODEL,"-z",TOK,*args])
        assert rc==0,(name,rc,err)
        (EXTRA / (name+".stdout")).write_bytes(out)
        note(f"PASS strict reference {name}: exit 0, stdout sha256={hashlib.sha256(out).hexdigest()}")
        return out

    fixture=(TREE / "tests/fixtures/reference/greedy_stdout.txt").read_bytes()
    bosargs=["-t","1.0","-p","0.9","-s","27","-n","120","-i","Once upon a time"]
    clampargs=["-n","16","-t","0","-i","Once"]
    defaultargs=["-s","5","-n","24"]
    # Reuse actual bytes saved by the completed baseline's canonical CLI comparison
    # only through fresh strict reference invocations, never through a guessed result.
    bos=reference("bos-stop",bosargs)
    clamp=reference("clamp",clampargs)
    defaults=reference("default-top-p",defaultargs)
    controls={
        "summary":(["--info"],0,b"",(TREE / "tests/cli/expected/stories15M.txt").read_bytes().rstrip(b"\n")),
        "forced":(["-t","0","-n","64","-i","Once upon a time"],0,fixture,None),
        "bos":(bosargs,0,bos,None),
        "printable":(["-t","0","-n","2","-i","\x01"],0,b"\n",None),
        "prompt":(["-c","4","-t","0","-i","Once upon a time there was a girl"],1,b"",b"arm-llm: error: prompt does not fit in the context length"),
        "clamp":(["-c","16","-n","1000","-t","0","-i","Once"],0,clamp,None),
        "defaults":(defaultargs,0,defaults,None),
    }
    controls["brokenpipe"]=([],1,b"",None)
    def cli(binary,key):
        if key=="brokenpipe":
            r,w=os.pipe();os.close(r)
            try:
                p=subprocess.Popen([*Q,str(binary),str(MODELS/"valid_gqa_unshared.bin"),"-z",str(MODELS/"tok_gqa50.bin"),"-t","0","-s","42","-n","2","-i","a"],cwd=TREE,stdout=w,stderr=subprocess.PIPE)
            finally:
                os.close(w)
            try:
                _,err=p.communicate(timeout=30);rc=p.returncode
            except subprocess.TimeoutExpired:
                p.kill();_,err=p.communicate();rc="timeout"
            okay=rc==1 and err==b"arm-llm: error: cannot write generated text to stdout (errno=32)\n"
            return okay,(rc,b"",err)
        args,wrc,wout,werr=controls[key]
        actual=execute([*Q,binary,MODEL,"-z",TOK,*args])
        rc,out,err=actual
        if rc=="timeout":return False,actual
        okay=rc==wrc and out==wout and (werr is None or err.rstrip(b"\n")==werr)
        return okay,actual

    for key in controls:
        okay,actual=cli(TREE / "build/arm-llm",key)
        assert okay,(key,actual)
        note(f"PASS positive candidate CLI control: {key}")

    def one(index,mutation):
        rel,old,new,desc=mutation
        tree=EXTRA / f"mutant{index:02d}"
        tree.mkdir()
        for part in ("src","tests","tools"):
            shutil.copytree(TREE / part,tree / part)
        shutil.copyfile(TREE / "Makefile",tree / "Makefile")
        (tree / "reference").symlink_to(TREE / "reference")
        source=tree / "src/asm" / rel
        contents=source.read_text()
        if contents.count(old)!=1:return False,f"[{index:02d}] SETUP ERROR {desc}"
        source.write_text(contents.replace(old,new))
        build=["make","-s","build/arm-llm","build/test/harness","build/test/fault_test","build/test/kernel_test","build/test/tok_test","build/test/gen_test","build/test/own_test"]
        rc,out,err=execute(build,cwd=tree,timeout=300)
        (tree / "build-result.txt").write_bytes(str(rc).encode()+b"\n"+out+err)
        if rc!=0:return False,f"[{index:02d}] BUILD FAILURE (not a detection) {desc}"

        if 70 <= index <= 73:
            rc,out,err=execute([*Q,tree / "build/test/gen_test",MODELS],cwd=tree,timeout=180)
            (tree / "gen.txt").write_bytes(f"status={rc}\n".encode()+out+err)
            killed=rc not in (0,"timeout")
            return killed,f"[{index:02d}] {desc}: {'KILLED' if killed else 'NOT DETECTED'} by gen (status {rc})"
        if 74 <= index <= 91 and index != 77:
            name="fault" if index in (78,79,80) else "own"
            args=[*Q,tree / ("build/test/fault_test" if name=="fault" else "build/test/own_test"),MODEL]
            if name=="own":args.append(TOK)
            args.append(MODELS)
            rc,out,err=execute(args,cwd=tree,timeout=180)
            (tree / (name+".txt")).write_bytes(f"status={rc}\n".encode()+out+err)
            killed=rc not in (0,"timeout")
            return killed,f"[{index:02d}] {desc}: {'KILLED' if killed else 'NOT DETECTED'} by {name} (status {rc})"
        if rel=="main.s":
            key="brokenpipe" if index==77 else "summary" if "summary" in desc else "clamp" if "clamped" in desc else "defaults"
            okay,actual=cli(tree / "build/arm-llm",key)
            rc,out,err=actual
            (tree / "detection.txt").write_bytes(f"CLI {key}; status={rc}\n".encode()+out+err)
            return (not okay and rc!="timeout"),f"[{index:02d}] {desc}: {'KILLED' if not okay and rc!='timeout' else 'NOT DETECTED'} by positive-checked CLI {key} (status {rc})"
        if rel=="generate.s":
            key="forced" if "forced" in desc else "bos" if "BOS" in desc else "printable" if "unprintable" in desc else "prompt"
            okay,actual=cli(tree / "build/arm-llm",key)
            rc,out,err=actual
            (tree / "detection.txt").write_bytes(f"CLI {key}; status={rc}\n".encode()+out+err)
            return (not okay and rc!="timeout"),f"[{index:02d}] {desc}: {'KILLED' if not okay and rc!='timeout' else 'NOT DETECTED'} by positive-checked CLI {key} (status {rc})"
        if rel in ("tokenizer.s","sampler.s") or "parse_f32" in desc:
            suites=[("tokens",[*Q,tree / "build/test/tok_test",TOK,MODELS])]
        elif rel in ("kernels.s","attention.s","forward.s","rope.s","mathf.s"):
            suites=[("kernels",[*Q,tree / "build/test/kernel_test",MODEL,MODELS,TOK,TREE / "tests/fixtures/reference/greedy_stdout.txt"])]
        else:
            suites=[("unit",[*Q,tree / "build/test/harness",MODEL,MODELS]),
                    ("fault",[*Q,tree / "build/test/fault_test",MODEL,MODELS]),
                    ("kernels",[*Q,tree / "build/test/kernel_test",MODEL,MODELS,TOK,TREE / "tests/fixtures/reference/greedy_stdout.txt"])]
        for name,args in suites:
            rc,out,err=execute(args,cwd=tree,timeout=45 if name=="unit" else 300,
                               env=dict(os.environ,KTEST_QUICK="1"))
            (tree / (name+".txt")).write_bytes(f"status={rc}\n".encode()+out+err)
            if rc=="timeout":
                expected=name=="unit" and "O_NONBLOCK" in desc
                return expected,f"[{index:02d}] {desc}: {'KILLED by expected FIFO hang' if expected else 'UNEXPECTED TIMEOUT (not a detection)'} in {name}"
            if rc!=0:return True,f"[{index:02d}] {desc}: KILLED by {name} (status {rc})"
        return False,f"[{index:02d}] {desc}: SURVIVED selected existing suites"

    results=[]
    def logged(index,m):
        result=one(index,m)
        note(result[1])
        return result
    with ThreadPoolExecutor(max_workers=4) as pool:
        futures=[pool.submit(logged,i,m) for i,m in enumerate(module.MUTANTS,1)]
        results=[f.result() for f in futures]
    killed=sum(result[0] for result in results)
    note(f"INDEPENDENT_MUTATION_AUDIT={killed}/99")
    assert killed==99
    assert not subprocess.check_output(["git","status","--porcelain"],cwd=TREE)
    note("M05R3 STAGED MUTATION AUDIT COMPLETED")
