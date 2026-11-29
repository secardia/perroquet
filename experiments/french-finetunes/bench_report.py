"""Summarize results/bench/*.json (from bench.sh): latency and memory per variant, medians over rounds.

python3 bench_report.py
"""

import json
import statistics as st
from collections import defaultdict
from pathlib import Path

runs = defaultdict(list)
for f in sorted(Path(__file__).parent.glob("results/bench/*.json")):
    b = json.loads(f.read_text())
    runs[f"{b['model']}-{b['precision']}"].append(b)

print(
    "| Variant | median latency | p90 | RTFx | load (cached) | process footprint | system memory (loaded, after run) |"
)
print("|---|---|---|---|---|---|---|")
for v, bs in runs.items():
    times = [t for b in bs for t in b["times"]]
    q = st.quantiles(times, n=10)
    rtfx = st.median(sum(b["durations"]) / sum(b["times"]) for b in bs)
    med = lambda k, bs=bs: st.median(b[k] for b in bs)
    sys_l = [b["sysLoaded"] - b["sysBefore"] for b in bs]
    sys_a = [b["sysAfter"] - b["sysBefore"] for b in bs]
    print(
        f"| {v} | {1000 * st.median(times):.0f} ms | {1000 * q[8]:.0f} ms | {rtfx:.0f}× | {med('loadSeconds'):.2f} s "
        f"| {med('mbAfter') - med('mbBefore'):.0f} MB | {st.median(sys_l):+.0f} MB, {st.median(sys_a):+.0f} MB "
        f"(range {min(sys_a):+.0f}…{max(sys_a):+.0f}) |"
    )
