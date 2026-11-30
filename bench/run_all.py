"""Run every model x EP combination in its own process; collect results to out/results.json."""

import json
import os
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
COMBOS = [
    (m, ep)
    for m in ["piper", "piper-static", "kokoro-fp32", "kokoro-int8"]
    for ep in ["cpu", "qnn"]
]
only = set(sys.argv[1:])  # optional: model names to run

results = []
out_file = HERE / "out" / "results.json"
if out_file.exists():
    results = [r for r in json.loads(out_file.read_text()) if only and r["model"] not in only]

env = dict(os.environ, PYTHONIOENCODING="utf-8")
for model, ep in COMBOS:
    if only and model not in only:
        continue
    print(f"== {model} / {ep}", flush=True)
    p = subprocess.run(
        [sys.executable, str(HERE / "tts_bench.py"), "--model", model, "--ep", ep],
        capture_output=True, text=True, encoding="utf-8", errors="replace", env=env,
    )
    line = next((l for l in p.stdout.splitlines() if l.startswith("RESULT_JSON ")), None)
    if line:
        r = json.loads(line[len("RESULT_JSON "):])
    else:
        tail = [l for l in p.stderr.splitlines() if "DSP_INFO" not in l][-15:]
        r = {"model": model, "ep": ep, "ok": False, "error": f"process exit {p.returncode}: " + "\n".join(tail)}
    print(json.dumps(r)[:400], flush=True)
    results.append(r)

out_file.parent.mkdir(exist_ok=True)
out_file.write_text(json.dumps(results, indent=2))
