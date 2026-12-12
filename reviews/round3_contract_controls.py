"""Offline retest of ownership clearing and RSS controls on exact round-3 checkout."""
from pathlib import Path

root=Path(__file__).resolve().parents[1]
source=(root/"reviews/round2_contract_controls.py").read_text()
source=source.replace("e2260a55312394d210aed23583430ac76a130200","2a914e8b55027a3d80685efaa25369330ab7d8c1")
source=source.replace("ROUND2_WORKSPACE","ROUND3_WORKSPACE").replace("round2-candidate-evidence.txt","round3-candidate-evidence.txt")
scope={"__file__":str(root/"reviews/round3_contract_controls.py"),"__name__":"__main__"}
exec(compile(source,"round3_contract_fixture","exec"),scope)
p=scope["run"](["qemu-aarch64","-cpu","cortex-a53",scope["EXTRA"]/"ownership"])
assert b"total_bytes=0\n" in p.stdout
assert b"dim=0x0\n" in p.stdout
print("PASS exact round-2 ownership probes now show cleared fields",flush=True)
print("ROUND 3 CONTRACT CONTROLS COMPLETED",flush=True)
