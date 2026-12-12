"""Focused positive/negative controls for the unchanged CLI reference helper."""
import json
from pathlib import Path
import re
import shlex
import subprocess
import tempfile

ROOT=Path(__file__).resolve().parents[1]
SHA="1a306b513556be181e9fd3973404c178abb8d65c"
WORK=Path(re.search(r"M03_WORKSPACE=(.*)",(ROOT/"reviews/m03-candidate-evidence.txt").read_text()).group(1))
TREE=WORK/"checkout"
assert subprocess.check_output(["git","rev-parse","HEAD"],cwd=TREE).decode().strip()==SHA
EXTRA=Path(tempfile.mkdtemp(prefix="oracle-gate-",dir=WORK))
model=TREE/"build/test/models/valid_mqa_shared.bin"
tok=TREE/"build/test/models/tok_mqa20.bin"
prefix=(TREE/"tests/cli/run_cli_tests.sh").read_text().split("# --- --info:",1)[0]
source=EXTRA/"oracle.c"
source.write_text('#define main pinned_main\n#include '+json.dumps(str(TREE/"build/ref/run.c"))+'\n#undef main\nint main(int argc,char **argv){int rc=pinned_main(argc,argv);return rc?rc:42;}\n')
with (ROOT/"reviews/m03-oracle-gate-evidence.txt").open("w",buffering=1) as log:
    def run(args,expected=0):
        print("COMMAND: "+" ".join(map(str,args)),file=log,flush=True)
        p=subprocess.run(list(map(str,args)),cwd=TREE,capture_output=True,timeout=60)
        log.write(p.stdout.decode(errors="replace")+p.stderr.decode(errors="replace"))
        print(f"EXIT={p.returncode}",file=log,flush=True)
        assert p.returncode==expected
        return p
    print(f"REVIEWED_COMMIT={SHA}\nM03_ORACLE_GATE={EXTRA}",file=log,flush=True)
    outs=[]
    for kind in ("healthy","exit42"):
        bindir=EXTRA/kind
        (bindir/"test").mkdir(parents=True)
        (bindir/"arm-llm").symlink_to(TREE/"build/arm-llm")
        oracle=bindir/"test/run_ref_a64"
        if kind=="healthy":
            oracle.symlink_to(TREE/"build/test/run_ref_a64")
        else:
            run(["aarch64-linux-gnu-gcc","-static","-O2","-w","-mcpu=cortex-a53",source,"-lm","-o",oracle])
        p=run(["qemu-aarch64","-cpu","cortex-a53",oracle,model,"-z",tok,"-t","0","-n","2"],0 if kind=="healthy" else 42)
        outs.append(p.stdout)
        script=EXTRA/(kind+".sh")
        script.write_text(prefix+'\nMODEL='+shlex.quote(str(model))+'\nTOK='+shlex.quote(str(tok))+r'''
same_as_ref "reference exit control" "-t|0|-n|2" "-t|0|-n|2"
printf 'HELPER_PASS=%s HELPER_FAIL=%s\n' "$pass" "$fail"
[ "$pass" -eq 1 ] && [ "$fail" -eq 0 ]
''')
        run(["bash",script,bindir/"arm-llm",TREE/"reference/stories15M.bin",TREE/"build/test/models"])
    assert outs[0]==outs[1]
    print("VERIFIED: identical reference stdout; actual reference exits 0 and 42; unchanged helper passes both.",file=log,flush=True)
    print("M03 ORACLE GATE CONTROLS COMPLETED",file=log,flush=True)
print((ROOT/"reviews/m03-oracle-gate-evidence.txt").read_text(),end="")
