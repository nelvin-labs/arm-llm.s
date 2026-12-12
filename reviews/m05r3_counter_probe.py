"""Check the new assembly counter independently, including ABI and exit behavior."""
import hashlib
import os
from pathlib import Path
import re
import subprocess
import sys
ROOT=Path(__file__).resolve().parents[1]
TREE=Path(sys.argv[1]).resolve()
EXTRA=TREE.parent/"counter-probes"; EXTRA.mkdir(exist_ok=True)
Q=["qemu-aarch64","-cpu","cortex-a53"]
MODEL=TREE/"reference/stories15M.bin"
TOK=TREE/"reference/llama2.c/tokenizer.bin"
COUNT=TREE/"build/test/arm-llm-count"
with (ROOT/"reviews/m05r3-counter-evidence.txt").open("w",buffering=1) as log:
    def run(args,expected=0,env=None,timeout=300):
        print("COMMAND: "+repr(list(map(str,args))),file=log)
        p=subprocess.run(list(map(str,args)),cwd=TREE,capture_output=True,env=env,timeout=timeout)
        print(f"EXIT={p.returncode}; stdout bytes={len(p.stdout)}\n"+p.stderr.decode(errors="replace"),file=log)
        assert p.returncode==expected
        return p
    for n,prompt,want in ((64,"Once upon a time",64),(255,"Once upon a time",222),(255,"Lily and Tom went to the big forest",255)):
        args=[MODEL,"-z",TOK,"-t","0","-n",str(n),"-i",prompt]
        counted=run([*Q,COUNT,*args])
        plain=run([*Q,TREE/"build/arm-llm",*args])
        assert counted.stdout==plain.stdout
        assert re.findall(rb"^engine forward calls: ([0-9]+)$",counted.stderr,re.M)==[str(want).encode()]
        digest=hashlib.sha256(counted.stdout).hexdigest()
        print(f"CANDIDATE_ENGINE_COUNTER steps={n}; actual_calls={want}; stdout_sha256={digest}; stdout equals uninstrumented production",file=log)
        if n==64:
            assert counted.stdout==(TREE/"tests/fixtures/reference/greedy_stdout.txt").read_bytes()
    for args,status,calls in (([MODEL,"--info"],0,0),([EXTRA/"missing-model"],1,0),([],2,0)):
        p=run([*Q,COUNT,*args],expected=status)
        assert re.findall(rb"^engine forward calls: ([0-9]+)$",p.stderr,re.M)==[str(calls).encode()]
        print(f"COUNTER_EXIT_CONTROL status={status}; calls={calls}; original exit preserved",file=log)
    # Independently run the existing ABI canaries through the wrapper, not just the
    # unwrapped implementation used by make test. Test-only link, no source edits.
    modules="sys io str arith arena mapfile model state mathf kernels attention rope forward tokenizer sampler generate signal".split()
    objects=[TREE/"build/obj"/(n+".o") for n in modules]
    binary=EXTRA/"kernel-test-wrapped"
    run(["aarch64-linux-gnu-gcc","-static","-O1","-g","-Wall","-Wextra","-Werror","-ffp-contract=off","-mcpu=cortex-a53",
         "-I","tests/harness","-DMM_ACC=2","-Wl,--wrap=llm_forward,--wrap=sys_exit_group","-o",binary,
         "tests/harness/kernel_test.c","tests/harness/abi_probe.s","build/test/runc_ref.o",*objects,"build/test/count_forward.o","-lm"])
    p=run([*Q,binary,MODEL,TREE/"build/test/models",TOK,TREE/"tests/fixtures/reference/greedy_stdout.txt"],env=dict(os.environ,KTEST_QUICK="1"))
    text=p.stdout.decode(); print(text,file=log)
    assert "0 failed" in text and "ABI-checked calls into assembly" in text
    print("PASS independent wrapped-forward numerical and AAPCS64 canary run",file=log)
    run(["bash","tools/count_engine_calls.sh","255","Once upon a time","Lily and Tom went to the big forest"])
    print("M05R3 DIRECT COUNTER PROBES COMPLETED",file=log)
