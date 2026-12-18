# FK-like selectivity for 1C:Enterprise references — specification

_Draft, December 2026. Target: PostgreSQL 18. Builds on two existing extensions: [pg_refsel](https://github.com/danolivo/pg_refsel) (estimators) and [pg_refstats](https://github.com/danolivo/pg_refstats) (statistics objects created by DDL hooks)._

## 1. Goal

Estimate clauses on 1C references **no worse than the core estimates a declared single-column foreign key**, and switch to a different model where 1C's empty and undefined values make FK semantics wrong.

- **FK model.** A filled reference of kind `N` matches exactly one row of the target table `T(N)`.
- **Empty model.** An empty or undefined value has no partner in any target, and equals every other empty value of the same group.
- **No skew handling.** References are assumed to spread uniformly over the target rows, as the core assumes for FKs. Heavy documents, MCV matching of filled ids and n_distinct of ids are out of scope.
- **Fallback.** Whatever cannot be classified or lacks statistics goes to the operator's original estimator (`eqsel`, `eqjoinsel`). By construction the result is then exactly what the core would give.

The core's own FK estimation (`get_foreign_key_join_selectivity()` in `costsize.c`) is the reference behaviour:

| Core rule | This specification |
| --- | --- |
| matched clauses are estimated by FK semantics | same, for clauses recognised as references |
| inner join: `1 / ref_tuples` | `P(filled kind N) / |T(N)|` |
| semi / anti join with the referenced side inside: `ref_rows / ref_tuples` | `P(filled kind N) · rows(T) / |T(N)|` |
| `fkselec /= s0` for FK columns equated to a constant | kind and type clauses implied by the reference clause get selectivity 1 |
| NULLs in the referencing column are ignored (`XXX` comment) | empty, undefined and NULL values are excluded from matches with a target |
| parameterized scans: no FK knowledge, `1/n_distinct` | same formulas as for the join (see 5.4) |
| two FKs to the same table: no FK rule, `eqjoinsel` | `eqjoinsel`'s formula per kind, with exact empty groups and the FK bound on distinct ids (see 5.3) |

## 2. Terms

**Reference field.** One logical attribute stored in one of four forms (names in lower case, as stored by PostgreSQL):

| Form | Columns | Kind of the referenced object |
| --- | --- | --- |
| single-kind reference | `<f>rref` | fixed, not stored |
| multi-kind reference | `<f>tref`, `<f>rref` | `<f>tref` |
| composite, single-kind reference and primitive types | `<f>_type`, `<f>_rrref`, primitive columns | fixed when `_type` says "reference" |
| composite, multi-kind reference (± primitive types) | `<f>_type`, `<f>_rtref`, `<f>_rrref` (± primitive columns) | `<f>_rtref` |

Temporary tables use the same suffixes (`_q_000_f_000rref`, `_q_000_f_001_type`, …) and are handled identically.

**Kind value.** 4 bytes, big-endian `N` of the target table name `_<word><N>` (or `_<word><N>x<M>` after a restructuring). Kind 0 means "no reference".

**Type value** (`_type`, 1 byte): `0x01` undefined, `0x08` reference, other codes for primitive types (boolean, number, date, string). Verify the codes on each database: the reference code differs between platform versions.

**Empty value `Z`.** 16 zero bytes in the reference column.

**Groups.** Every row of a reference field falls into exactly one group:

| Group | Values | Partner in a target | Equal to |
| --- | --- | --- | --- |
| `U` undefined | `_type = 0x01`, kind 0, `Z` | none | every `U` |
| `P(t)` primitive type `t` | `_type = t`, kind 0, `Z` | none | `P(t)` with the same primitive value (not modelled; see 5.3) |
| `E(N)` empty reference of kind `N` | kind `N`, `Z` | none | every `E(N)` |
| `F(N)` filled reference of kind `N` | kind `N`, id ≠ `Z` | exactly one row of `T(N)` | the same id |
| `NULL` | NULL in the reference column (temporary tables after outer joins) | none | nothing |

For a single-kind field without `_type` only `E`, `F` and `NULL` exist, with `N` taken from the clause (see 3.3).

## 3. Recognition

### 3.1 Columns

Taken unchanged from pg_refsel (`refsel_get_relation_info()`, `kind_column()`, `type_column()`):

| Element | Rule |
| --- | --- |
| reference | `bytea` column whose name ends in `rref`, except `_idrref` |
| kind column | `<x>_rtref` for `<x>_rrref`; `<x>tref` for `<x>rref` |
| type column | `bytea` column `<x>_type` for `<x>_rrref` |
| owner reference of a tabular section | `_<word><N>_idrref`: a single-kind reference to `_<word><N>` |

The rule is verified against the platform's own schema description (`DBSchema`): on a 12 874-table database every column derived from `DBSchema` exists and no column is left unexplained.

### 3.2 Target id

Taken unchanged from pg_refsel (`unique_on()`, `constant_column()`, `table_code()`): a `bytea` column `_idrref` with a unique, unconditional, immediate index on it alone, or together with columns that hold a single value according to their statistics (data-area separators). The kind of a target is `table_code()` of its name; `x<M>` suffixes are accepted.

### 3.3 Target of a reference

As in pg_refsel, the target is **not looked up in metadata; it is the relation on the other side of the clause**:

- **`R.ref = T._idrref`:** the target is `T`; kind `N = table_code(T)`.
- **`A.ref = B.ref`:** for fields with a kind column, `N` comes from the data (groups `F(N)`) and `|T(N)|` from the relation named `_<word><N>` (or its `x1` table, if that is the one with rows). For single-kind fields without a kind column, `N` is taken from the other side if that side knows it (a target, or a field of known kind); if neither side knows it, the filled part falls back (5.6).

This keeps temporary tables, which have no `DBSchema` entry, on the same footing as permanent ones.

## 4. Statistics

### 4.1 Group object (new, created by pg_refstats)

One single-expression statistics object per reference field. The expression is the **group key**: type, kind, and one byte "empty / filled".

```sql
-- multi-kind reference
CREATE STATISTICS <tbl>_<f>_grp ON ((<f>tref ||
    CASE WHEN <f>rref = '\x00000000000000000000000000000000'::bytea
         THEN '\x00'::bytea ELSE '\x01'::bytea END)) FROM <tbl>;

-- composite, multi-kind
CREATE STATISTICS <tbl>_<f>_grp ON ((<f>_type || <f>_rtref ||
    CASE WHEN <f>_rrref = '\x00…00'::bytea THEN '\x00'::bytea ELSE '\x01'::bytea END)) FROM <tbl>;

-- composite, single-kind reference + primitive types
CREATE STATISTICS <tbl>_<f>_grp ON ((<f>_type ||
    CASE WHEN <f>_rrref = '\x00…00'::bytea THEN '\x00'::bytea ELSE '\x01'::bytea END)) FROM <tbl>;

-- single-kind reference: no object; P(Z) and nullfrac come from the column's own statistics
```

Properties:

- **Complete distribution.** The domain is a few dozen values at most, so the MCV list of the expression holds every group with its frequency; `null_frac` gives the `NULL` group. Measured on a synthetic set: group shares 0.504 / 0.212 / 0.213 / 0.071 against true 0.500 / 0.215 / 0.214 / 0.071.
- **No side effects.** No query clause contains the expression, so the core never applies the object; existing estimates do not change.
- **Cheap.** Expression statistics have the per-column kinds only (no combinations); planning reads a list of a few dozen items once per query (cached, see 6.3).
- **Target.** The default target suffices while the number of groups is below 100 (about 45 kinds per field). For fields with more kinds pg_refstats sets `ALTER STATISTICS … SET STATISTICS` accordingly. Note that this raises the `ANALYZE` sample of the whole table.

Created exactly like pg_refstats creates pair objects today: `object_access_hook` + `ProcessUtility_hook` on `CREATE TABLE`, `CREATE TABLE AS`, `SELECT INTO`, `ALTER TABLE ADD/DROP COLUMN`, for permanent and temporary tables; built by the next `ANALYZE` (1C analyzes its temporary tables itself). For existing databases, `pg_refstats_build_all()` + `ANALYZE`.

### 4.2 Existing pair objects

- Keep `ndistinct` on the pair: `estimate_num_groups()` (GROUP BY, DISTINCT, Memoize) benefits, and it costs nothing at planning time.
- Drop `mcv` from the default kinds. The experience recorded in pg_refstats: rare references in restrictions estimated at 1 row, MCV frequencies distorted by block sampling of clustered rows (×9 on one document), planning time ×4 with 5 000-item lists.
- `dependencies` become unnecessary: kind clauses next to a reference clause are handled by the estimator (5.5). With `with_restrict` the core no longer applies extended statistics to `bytea` equalities anyway (6.1).

### 4.3 Other inputs

- **`|T(N)|`:** `RelOptInfo->tuples` of the target relation when it is in the query, otherwise `reltuples` of `_<word><N>` or its `x1` table.
- **`rows(T)`:** `RelOptInfo->rows` of the target in the query.
- **Fallback without a group object:** kind and type shares from the MCV of `_type` / `_rtref` / `tref` (small domains); `P(Z)` from the MCV of the reference column. Groups `E(N)` are then not separable by kind; pg_refsel's current treatment applies (kind 0 exact, non-zero-kind empties as one group matched by the kind distribution).

## 5. Estimation rules

### 5.1 Side distribution

For each side `A` (a reference field of a base relation), take the group shares `P_A(g)` from the group object and condition them on `A`'s own restrictions found in `baserestrictinfo` of `simple_rel_array[varno]`:

- `ref = Z`, `ref <> Z`;
- `kind = c`, `kind IN (…)`;
- `type = c`, `type IN (…)`.

Conditioning means: zero the groups excluded by the restriction and renormalise over the rest. The core multiplies those restrictions into `rows(A)` itself, so the estimator must return a selectivity **among the rows that pass them**. Other restrictions are ignored (independence, as in the core). This is pg_refsel's `condition_side()`; only the source of frequencies changes.

### 5.2 Reference → target: `A.ref = T._idrref`

`P_nz(A, N) = P_A(F(N))`, conditioned as in 5.1.

| Join type | Selectivity |
| --- | --- |
| inner, left, full | `P_nz / |T(N)|` |
| semi / anti, `A` outside, exactly `T` inside | `P_nz · rows(T) / |T(N)|` (the core takes `1 − sel` for anti) |
| semi / anti, `T` outside | fallback |
| parameterized scan of `A` by `T._idrref` | `P_nz / |T(N)|` |
| parameterized scan of `T` by `A.ref` | `P_A,outer(F(N)) / |T(N)|`: expected matches per outer row divided by `|T|` |

When the clause reaches `T._idrref` through an equivalence class (`A.ref` was equated to another member below this join), `P_nz = 1`, as the core does for EC-matched FK keys. This is pg_refsel's existing `match_clause()` + `compute_pnz()`.

### 5.3 Reference = reference: `A.ref = B.ref`

Both sides are reference fields: two registers, a register and a temporary table of keys, two temporary tables. The selectivity is the same for a join and for a parameterized scan: expected matches per pair of rows.

```
S = Σ_g  P_A(g) · P_B(g)                          over empty groups g
  + Σ_N  P_A(F(N)) · P_B(F(N)) / d(N)              over kinds N present on both sides
```

- **Which empty groups exist depends on the compared columns, not on 1C semantics.**
  - Only `ref = ref` compared: every `Z` equals every `Z`, so all empty groups (`U`, `P(t)`, all `E(N)`) form one group.
  - `ref` and `kind` compared: groups by kind (`E(N)`, and kind 0 as one group).
  - `ref`, `kind` and `type` compared (1C's usual expansion of a composite comparison): `U`, each `P(t)` and each `E(N)` separately.
  - "Compared" means equated through an equivalence class, or present as an outer-join clause between the same two relations (pg_refsel's `pair_equated()`).
- **Primitive groups `P(t)` match on the primitive value columns, not on `ref`.** When `type` is compared and both sides are `P(t)`, the reference clause contributes `P_A(P(t)) · P_B(P(t))` (the pair is "equal" in the reference columns); the clauses on `_n`, `_s`, `_t`, `_l` are estimated by the core and multiplied in. This is the core's independence, applied only to primitive values.
- **Filled part.** A filled reference meets only references of its own kind, so the sum runs over kinds present on both sides (kinds absent on one side give 0). Within a kind, the core's own assumption applies: values are uniform over `d(N)` distinct ids, and the smaller set of ids is contained in the larger one (`eqjoinsel`: `1 / max(nd_A, nd_B)`). The only open choice is where `d(N)` comes from:

  | `d(N)` | Source | Error |
  | --- | --- | --- |
  | `max(nd_A(N), nd_B(N))` — the core's choice | n_distinct of each side, split by kind in proportion to the kind's share (pg_refsel 0.1) | sampled: on large clustered tables n_distinct is underestimated 2.5–3.4×, the join is overestimated by the same factor |
  | `|T(N)|` — FK bound | `reltuples` of the target | none from sampling; if both sides reference only a subset of `T(N)`, the join is underestimated by `|T(N)| / |subset|` |
  | per side: exact n_distinct when the whole table fit into the `ANALYZE` sample, `|T(N)|` otherwise; then `max` | both | exact for small temporary tables; `|T(N)|` as soon as one side is large |

  The third row is the default: it is the core's formula with the FK bound substituted where the core's input is known to be unreliable. A GUC (`pg_refsel.filled_denominator = auto | ndistinct | target`) selects the variant for A/B runs; the choice is made on load-run results, not in advance. Any n_distinct used is clamped to `|T(N)|`.
- **Semi / anti join.** `S` becomes the share of outer rows with at least one partner: `Σ_g P_out(g) · [P_in(g) > 0] + Σ_N P_out(F(N)) · min(1, rows_in · P_in(F(N)) / |T(N)|)`.

### 5.4 Parameterized scans

The per-probe row estimate of the inner side of a nested loop is computed by the operator's restriction estimator with `varRelid` set and the outer column as a `Var` of another relation (`get_parameterized_baserel_size()`). It uses the rules of 5.2 and 5.3 with `P_outer` taken from the base relation of the outer `Var`. A parameterized path is shared by every nested loop whose outer side contains that relation, so nothing beyond the outer `Var`'s base relation can be used; this is the core's own assumption.

### 5.5 Implied clauses: selectivity 1

| Clause | Condition |
| --- | --- |
| `A.kind = B.kind`, `A.type = B.type` | the reference columns of the same field are equated between the same two relations (5.3), and the reference clause is estimated by this extension with that column taken into account |
| `A.kind = const`, `A.type = const` | `A.ref = <filled constant>` among `A`'s restrictions |
| `A.kind = const` next to `A.ref = T._idrref` | the kind equals `table_code(T)` |

Lesson from earlier versions: returning 1 for a kind clause is correct **only** when the reference clause carries the group structure of empty values. A version that returned 1 for the kind clause while the reference clause did not yet separate empty values by kind and type reordered a nested-loop chain: a probe into a composite field that was mostly undefined (2.5 M index rows per probe) ended up innermost, and the query became about 10⁴ times slower. pg_refsel's `lookup_pair()` / `PairEst.use_kind` already ties the two; keep that.

### 5.6 Restrictions with constants

| Clause on `A` | Estimate |
| --- | --- |
| `ref = Z` | `P_A(all empty groups)` conditioned on `A`'s kind / type restrictions |
| `ref <> Z` | `1 − that − P_A(NULL)` |
| `ref = <filled constant>` | original estimator (column MCV / `1/n_distinct`): skew is out of scope, and the core may know this value |
| `kind = c`, `type = c` next to `ref = <filled constant>` | 1 (5.5) |
| `kind = c` alone | original estimator |

### 5.7 Fallback

The original estimator is called when:

- a side is not a recognised reference field, or the other side is neither a target nor a reference field;
- the side has no statistics (no group object and no column statistics: a temporary table not yet analyzed);
- `N` cannot be resolved to a relation for a filled group (the filled part only; the empty part is still estimated);
- the join is semi / anti with the target outside;
- `pg_refsel.enabled = off`.

## 6. Plug points and consistency

### 6.1 Operator estimators

As in pg_refsel: `refsel_attach('=(bytea,bytea)', with_restrict => true)` replaces `oprrest` and `oprjoin` of the operator and remembers the originals. `with_restrict` becomes mandatory: parameterized scans (5.4) and constants (5.6) go through the restriction estimator.

Known consequence: the core recognises equality clauses for extended statistics by `oprrest = eqsel`, so after attaching, extended statistics no longer apply to `bytea` equalities. The group objects (4.1) are read by the extension directly, and pair `mcv` / `dependencies` are no longer needed (4.2).

### 6.2 Classification

`get_relation_info_hook` classifies every base relation once per query (reference fields, kind and type columns, target id, group object OID) and stores it in the per-query state (pg_refsel's `QState`, `RelRefs`), not in `root->fkey_list`: the core would consume FK entries with its own formula, which ignores empty values.

### 6.3 Consistency of per-clause estimates

The core caches clause selectivities in `RestrictInfo` (`norm_selec`, `outer_selec`) and calls `clause_selectivity()` per clause from places that bypass clause lists (`approx_tuple_count()` for hash/merge join costing, `consider_new_or_clause()` in `orclauses.c`). Therefore:

- each clause's estimate must be a function of the clause and the base relations of its `Var`s only, never of the join pair being built or of the clause list it came in;
- the per-query cache of side distributions and pair estimates (pg_refsel's `PairEst`, keyed by `(rti, att)` pairs) is the only state.

## 7. Temporary tables

- Same recognition, same group object, same rules.
- The group object is created by pg_refstats at `CREATE TEMP TABLE`, before the `ANALYZE` that 1C issues after filling the table. Requires Tantor's `enable_temp_memory_catalog = off`; with it on, pg_refstats skips temporary tables and the estimator falls back.
- `NULL` is a real group here (rows produced by outer joins).
- n_distinct of temporary tables is exact while the table fits into the `ANALYZE` sample (300 × target rows); this matters only for the fallback of single-kind fields of unknown kind (3.3).
- Cost: one catalog row per field per temporary table, about 1 ms per object (measured on an assert build). Watch catalog bloat in the run statistics.

## 8. Out of scope and known limitations

- **Skew** of filled references (heavy documents) — uniform referencing is assumed, as in the core's FK estimation.
- **Distribution after joins.** Group shares come from the base relation's statistics and its own restrictions. After another join, the outer rows may hold a different share of empty values; the core makes the same assumption.
- **Uniformity in `A.ref = B.ref`.** Unlike `A → T`, which is exact under FK semantics regardless of distribution, the filled term carries the core's uniformity and containment assumptions; its error is that of `d(N)` (see the table in 5.3).
- **Dangling references** (to deleted objects) are counted as having a partner.
- **Inheritance and partitioning** are ignored.

## 9. Reuse map

| Component | Source | Change |
| --- | --- | --- |
| column recognition, target id, separators, `x1` | pg_refsel: `refsel_get_relation_info()`, `unique_on()`, `constant_column()`, `table_code()` | none |
| per-query state, invalidation, attach / detach | pg_refsel: `QState`, `refsel_attach()`, `refsel_invalidate()` | add group object OID to the relation state |
| reference → target | pg_refsel: `match_clause()`, `compute_pnz()`, `refsel_join()` / `refsel_restrict()` | `P_nz` from the group object instead of `pair_empty_freq()` |
| conditioning on restrictions | pg_refsel: `condition_side()`, `empty_restriction()`, `disc_restriction()` | input: group shares |
| reference = reference | pg_refsel: `pair_est()`, `group_match()`, `pair_equated()`, `lookup_pair()`, `fill_nekinds()`, `nz_share()` | empty groups from the group object; denominator `d(N)` per 5.3 with the clamp to `|T(N)|`; MCV matching of filled values kept only in the `ndistinct` variant, as in the core |
| implied kind / type clauses | pg_refsel: `implied_kind_sel()` | none; keep the `use_kind` / `use_type` tie |
| constants (5.6) | new | small |
| group objects | pg_refstats: DDL hooks, naming, restore handling, `pg_refstats_build_all()` | new object kind: single expression, per field |
| pair objects | pg_refstats | default kinds → `ndistinct` |

## 10. Test plan

1. **Regression tests** of both extensions, extended with:
   - the four field forms on permanent and temporary tables;
   - each group alone and in mixtures;
   - each row of 5.2, 5.3, 5.5, 5.6 and each fallback in 5.7.
2. **Acceptance on a synthetic set** with known answers (a 1C-named port of the polymorphic-reference test set). Expected values follow from the rules:

| Case | Core | This specification | Actual |
| --- | ---: | ---: | ---: |
| filled kind 3 → its target, with and without a kind restriction | 36 903 / 2 669 | 202 533 | 200 000 |
| filled kind 2 → its target | 78 418 | 595 000 | 600 000 |
| single-kind field, 93 % empty → target | 2 800 000 | ≈ 200 000 | 200 000 |
| rows per probe, half of the outer keys empty | ≈ 522 | ≈ 1 099 000 | 1 099 565 |
| multi-kind reference = reference, kind and id compared | 577 448 | ≈ 1 152 000 (`auto`, `target`); ≈ 1 480 000 (`ndistinct`, clamped) | 1 153 360 |

3. **Load runs** on 1C databases, compared with a baseline run without the extension: per-node error `|ln(actual / estimated)|`, rows removed by filters and join filters, shared and local blocks, executor time of the same queries, planning time.
