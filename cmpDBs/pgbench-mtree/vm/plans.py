#!/usr/bin/env python3
"""Read the auto_explain plans of the role ace from the jsonlog files of
this node and report the queries that read more rows than they return.

Usage: plans.py [--log-dir DIR] [--since MINUTES] [--top N] [--min-rows N]

For each plan the script walks all plan nodes and counts the rows that a
scan node read: (Actual Rows + Rows Removed by Filter + Rows Removed by
Index Recheck) x Actual Loops. It reports, per query:
  plans, total rows read, max rows read in one plan, shared buffers, time,
  and the flags of its scan nodes:
  SEQ        Seq Scan on a user table (public) or a tree table (pgedge_ace);
             'SEQ!' when the planner had no other path ("Disabled": true)
  FILTER     Rows Removed by Filter >= 10 x rows returned and >= MIN-ROWS
  JOINF      Rows Removed by Join Filter >= MIN-ROWS
  NOCOND     Index Scan / Index Only Scan with no Index Cond, >= MIN-ROWS
  LEAFLVL    Bitmap Heap Scan on a tree table whose Recheck Cond is only
             node_level = 0, with >= MIN-ROWS rows read (hypotheses H1-H3)
The plans come from ALTER ROLE ace SET auto_explain.log_min_duration
(plans.sh on); pgbench is not in them.
"""
import argparse
import glob
import json
import os
import re
import sys
import time
from collections import defaultdict

def norm_query(q):
    q = re.sub(r"\s+", " ", q or "").strip()
    q = re.sub(r"'(?:[^']|'')*'", "?", q)
    q = re.sub(r"\b\d+(\.\d+)?\b", "?", q)
    return q

def walk(node, out, min_rows):
    loops = node.get("Actual Loops", 1) or 1
    rows = node.get("Actual Rows", 0) or 0
    removed = (node.get("Rows Removed by Filter", 0) or 0) + \
        (node.get("Rows Removed by Index Recheck", 0) or 0)
    ntype = node.get("Node Type", "")
    rel = node.get("Relation Name")
    schema = node.get("Schema", "")
    if rel:
        rel_full = (schema + "." if schema else "") + rel
        read = (rows + removed) * loops
        out["read"] += read
        tree = (rel.startswith("ace_mtree_") and rel != "ace_mtree_metadata") or rel.startswith("bm_")
        user = rel.startswith("pgbench") or rel == "pgbm_pair"
        if ntype == "Seq Scan" and (tree or user):
            out["flags"].add(("SEQ!" if node.get("Disabled") else "SEQ") + ":" + rel)
        if removed * loops >= min_rows and removed >= 10 * max(rows, 1):
            out["flags"].add("FILTER:" + rel)
        if ntype in ("Index Scan", "Index Only Scan") and "Index Cond" not in node \
                and rows * loops >= min_rows:
            out["flags"].add("NOCOND:" + rel)
        if ntype == "Bitmap Heap Scan" and tree:
            cond = node.get("Recheck Cond", "")
            if re.fullmatch(r"\(?\(?node_level = 0\)?\)?", cond.strip()) and read >= min_rows:
                out["flags"].add("LEAFLVL:" + rel)
    jf = node.get("Rows Removed by Join Filter", 0) or 0
    if jf * loops >= min_rows:
        out["flags"].add("JOINF:" + node.get("Node Type", "?"))
    for child in node.get("Plans", []) or []:
        walk(child, out, min_rows)

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--log-dir", default=None)
    ap.add_argument("--since", type=float, default=0, help="minutes back; 0 = all")
    ap.add_argument("--top", type=int, default=25)
    ap.add_argument("--min-rows", type=int, default=1000)
    a = ap.parse_args()
    log_dir = a.log_dir
    if not log_dir:
        cands = glob.glob("/var/lib/postgresql/*/main/log")
        if not cands:
            sys.exit("no log directory; pass --log-dir")
        log_dir = cands[0]
    since = time.time() - a.since * 60 if a.since else 0
    stats = defaultdict(lambda: {"plans": 0, "read": 0, "max_read": 0, "blks": 0,
                                 "ms": 0.0, "flags": set(), "query": ""})
    n_plans = 0
    for f in sorted(glob.glob(os.path.join(log_dir, "*.json"))):
        if since and os.path.getmtime(f) < since:
            continue
        with open(f, errors="replace") as fh:
            for line in fh:
                if '"plan:' not in line and "plan:\\n" not in line:
                    continue
                try:
                    e = json.loads(line)
                except ValueError:
                    continue
                if e.get("user") != "ace":
                    continue
                msg = e.get("message", "")
                m = re.match(r"duration: ([\d.]+) ms\s+plan:\s*(\{.*)", msg, re.S)
                if not m:
                    continue
                if since:
                    ts = e.get("timestamp", "")
                    try:
                        t = time.mktime(time.strptime(ts[:19], "%Y-%m-%d %H:%M:%S"))
                        if t < since:
                            continue
                    except ValueError:
                        pass
                try:
                    p = json.loads(m.group(2))
                except ValueError:
                    continue
                n_plans += 1
                q = norm_query(p.get("Query Text", ""))
                key = str(e.get("query_id") or "") or q[:200]
                out = {"read": 0, "flags": set()}
                plan = p.get("Plan", {})
                walk(plan, out, a.min_rows)
                s = stats[key]
                s["plans"] += 1
                s["read"] += out["read"]
                s["max_read"] = max(s["max_read"], out["read"])
                s["blks"] += (plan.get("Shared Hit Blocks", 0) or 0) + (plan.get("Shared Read Blocks", 0) or 0)
                s["ms"] += float(m.group(1))
                s["flags"] |= out["flags"]
                s["query"] = q
    print(f"node log: {log_dir}; plans of role ace: {n_plans}")
    if not stats:
        return
    rows = sorted(stats.items(), key=lambda kv: kv[1]["read"], reverse=True)[:a.top]
    print(f"{'plans':>7} {'rows read':>12} {'max/plan':>10} {'read/plan':>10} {'buffers':>10} {'ms':>9}  flags | query")
    for key, s in rows:
        flags = ",".join(sorted(s["flags"])) or "-"
        print(f"{s['plans']:>7} {s['read']:>12} {s['max_read']:>10} {s['read'] // s['plans']:>10} "
              f"{s['blks']:>10} {s['ms']:>9.0f}  {flags} | {s['query'][:160]}")

if __name__ == "__main__":
    main()
