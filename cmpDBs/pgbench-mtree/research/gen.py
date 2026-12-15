#!/usr/bin/env python3
"""Write run.sql: EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) of the counter
update of mtree listen, for several statement variants, batch sizes, plan
modes and tree tables (setup.sql). Each run is its own transaction, rolled
back, and the table is vacuumed after it, so the runs do not see the dead
rows of each other.

Variants:
  V0  the statement of ACE main d354125: text arrays, a cast per element,
      LATERAL leaf lookup per key, GROUP BY leaf, UPDATE ... FROM
  V1  typed key array, the same lookup, and the UPDATE takes the leaves as
      node_position = ANY (ARRAY(SELECT ...)) on the primary key
  S0  the lookup of V0 only (no UPDATE): the cost of finding the leaves
"""
import random

# table -> (key type, key literal in a typed array)
TABLES = {"t": ("integer", "{key}"), "t50": ("integer", "{key}"), "tc": ("pgbm_research.kt", '"({key},1)"')}

def lookup_v0(tab, comp):
    keyexpr = "ROW(k.k1::integer, k.k2::integer)::pgbm_research.kt" if comp else "k.k1::integer"
    cols = "k1, k2" if comp else "k1"
    arrays = "$1::text[], $2::text[], $3::text[]" if comp else "$1::text[], $2::text[]"
    return f"""WITH pkeys_to_update AS (
    SELECT k.op, {keyexpr} AS pkey FROM unnest({arrays}) AS k(op, {cols})
),
blocks_to_update AS (
    SELECT l.node_position,
           SUM(CASE WHEN p.op = 'insert' THEN 1 ELSE 0 END) AS insert_count,
           SUM(CASE WHEN p.op = 'delete' THEN 1 ELSE 0 END) AS delete_count
    FROM pkeys_to_update p
    CROSS JOIN LATERAL (
        SELECT coalesce((
            SELECT mt.node_position FROM pgbm_research.{tab} mt
            WHERE mt.node_level = 0 AND mt.range_start <= p.pkey
              AND (mt.range_end IS NULL OR mt.range_end > mt.range_start)
            ORDER BY mt.range_start DESC, mt.node_position DESC LIMIT 1), 0) AS node_position
    ) l
    GROUP BY l.node_position
)"""

def v0(tab, typ, comp):
    return lookup_v0(tab, comp) + f"""
UPDATE pgbm_research.{tab} mt
SET dirty = true,
    inserts_since_tree_update = mt.inserts_since_tree_update + b.insert_count,
    deletes_since_tree_update = mt.deletes_since_tree_update + b.delete_count,
    last_modified = current_timestamp
FROM blocks_to_update b
WHERE mt.node_level = 0 AND mt.node_position = b.node_position"""

def s0(tab, typ, comp):
    return lookup_v0(tab, comp) + "\nSELECT count(*) FROM blocks_to_update"

def v1(tab, typ, comp):
    return f"""WITH k AS (
    SELECT u.op, u.key FROM unnest($1::text[], $2::{typ}[]) AS u(op, key)
),
b AS MATERIALIZED (
    SELECT coalesce((
               SELECT mt.node_position FROM pgbm_research.{tab} mt
               WHERE mt.node_level = 0 AND mt.range_start <= k.key
                 AND (mt.range_end IS NULL OR mt.range_end > mt.range_start)
               ORDER BY mt.range_start DESC, mt.node_position DESC LIMIT 1), 0) AS pos,
           count(*) FILTER (WHERE k.op = 'insert') AS ins,
           count(*) FILTER (WHERE k.op = 'delete') AS del
    FROM k GROUP BY 1
)
UPDATE pgbm_research.{tab} mt
SET dirty = true,
    inserts_since_tree_update = mt.inserts_since_tree_update + b.ins,
    deletes_since_tree_update = mt.deletes_since_tree_update + b.del,
    last_modified = current_timestamp
FROM b
WHERE mt.node_level = 0
  AND mt.node_position = ANY (ARRAY(SELECT pos FROM b))
  AND mt.node_position = b.pos"""

def arr(vals):
    return "{" + ",".join(vals) + "}"

random.seed(42)
L = 100000
REPS = 3
out = ["\\pset pager off", "\\pset tuples_only on", "\\pset format unaligned", "SET enable_seqscan = off;"]
for tab, (typ, keyfmt) in TABLES.items():
    comp = tab == "tc"
    for k in (1, 10, 100, 1000, 10000):
        keys = [random.randint(1, 10 * L) for _ in range(k)]
        ops = [random.choice(["update"] * 8 + ["insert", "delete"]) for _ in range(k)]
        variants = [("S0", s0), ("V0", v0), ("V1", v1)] if tab != "t50" else [("V0", v0)]
        for vname, vf in variants:
            for mode in ("force_custom_plan", "force_generic_plan"):
                if vname == "V1":
                    params = [arr(ops), arr(keyfmt.format(key=x) for x in keys)]
                else:
                    params = [arr(ops), arr(str(x) for x in keys)]
                    if comp:
                        params.append(arr("1" for _ in keys))
                ptypes = ", ".join(["text[]"] * len(params))
                args = ", ".join("'" + p + "'" for p in params)
                out.append("DEALLOCATE ALL;")
                out.append(f"SET plan_cache_mode = {mode};")
                out.append(f"PREPARE q({ptypes}) AS {vf(tab, typ, comp)};")
                for rep in range(REPS):
                    out.append(f"\\echo ### {tab} {vname} k={k} mode={mode.replace('force_', '').replace('_plan', '')} rep={rep}")
                    out.append("BEGIN;")
                    out.append(f"EXPLAIN (ANALYZE, BUFFERS, TIMING OFF, SUMMARY ON, FORMAT JSON) EXECUTE q({args});")
                    out.append("ROLLBACK;")
                    if vname != "S0":
                        out.append(f"VACUUM pgbm_research.{tab};")
open("run.sql", "w").write("\n".join(out) + "\n")
