#!/usr/bin/env python3
"""Read the output of run.sql; print one line per case with the median of
its runs: planning and execution time, shared buffers, the join of the
UPDATE and the scans of the tree table."""
import json, re, statistics, sys
from collections import OrderedDict

def walk(n, acc, depth=0):
    t = n.get("Node Type")
    rel = n.get("Relation Name")
    if rel in ("t", "t50", "tc") and t in ("Seq Scan", "Bitmap Heap Scan", "Index Scan", "Index Only Scan"):
        idx = n.get("Index Name", "")
        loops = n.get("Actual Loops", 1)
        rows = (n.get("Actual Rows", 0) + n.get("Rows Removed by Filter", 0)
                + n.get("Rows Removed by Index Recheck", 0)) * loops
        acc.append(f"{t.replace(' Scan', '')}({idx.split('_')[-1] if idx else rel}) x{loops}")
    if depth <= 1 and t in ("Nested Loop", "Hash Join", "Merge Join"):
        acc.insert(0, t)
    for c in n.get("Plans", []) or []:
        walk(c, acc, depth + 1)

cases = OrderedDict()
head, buf = None, []
for line in open(sys.argv[1]):
    if line.startswith("### "):
        head = re.sub(r" rep=\d+", "", line[4:].strip())
        buf = []
        continue
    if line.startswith("ERROR") or line.startswith("psql:"):
        print("!!", head, line.strip())
        continue
    buf.append(line)
    s = "".join(buf).strip()
    if head and s.startswith("[") and s.endswith("]"):
        try:
            cases.setdefault(head, []).append(json.loads(s)[0])
            buf = []
        except ValueError:
            pass

print(f"{'case':38} {'plan ms':>8} {'exec ms':>9} {'us/key':>7} {'buffers':>8}  plan")
for head, runs in cases.items():
    k = int(re.search(r"k=(\d+)", head).group(1))
    pt = statistics.median(r.get("Planning Time", 0) for r in runs)
    et = statistics.median(r["Execution Time"] for r in runs)
    bf = statistics.median(r["Plan"].get("Shared Hit Blocks", 0) + r["Plan"].get("Shared Read Blocks", 0)
                           + r["Plan"].get("Shared Dirtied Blocks", 0) * 0 for r in runs)
    acc = []
    walk(runs[-1]["Plan"], acc)
    print(f"{head:38} {pt:8.3f} {et:9.3f} {1000 * et / k:7.1f} {int(bf):8d}  {'; '.join(acc)}")
