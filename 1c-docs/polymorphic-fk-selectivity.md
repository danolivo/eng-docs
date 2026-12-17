# Polymorphic references with an "empty" sentinel: why PostgreSQL needs application-aware selectivity estimation

_December 2026. All numbers below come from PostgreSQL 18.7 (vanilla build, `default_statistics_target = 100`, `max_parallel_workers_per_gather = 0`) on the synthetic data set in Appendix A. The scripts are self-contained and reproduce the results within sampling noise._

## Summary

Several application platforms — ERP systems in particular — store references between records in a way that cannot be declared as a foreign key:

- one reference may point to rows of **several tables** (a *polymorphic* reference, stored as a pair "kind + id");
- "no reference" is stored as a **sentinel value** (an all-zero id), not as `NULL`.

The application guarantees strict invariants for such references, but PostgreSQL never sees them. Its estimators then make three systematic errors, each shown below on a minimal data set:

| Case | Estimated rows | Actual rows | Error |
| --- | ---: | ---: | ---: |
| Join to one target table, kind given (T1b) | 2 669 | 200 000 | ×75 under |
| Same, without the kind condition (T1a) | 36 903 | 200 000 | ×5.4 under |
| Parameterized index probe with the empty value (T2b) | ≈ 522 per probe | 1 099 565 per probe | ×2 100 under; plan 13× slower than the alternative |
| Reference = reference over both columns (T3a) | 577 448 | 1 153 360 | ×2 under |

Neither declared FKs, `NOT ENFORCED` FKs, extended statistics nor a higher statistics target fix any of them. The information needed is application metadata, and the only extension point that can use it today is a custom selectivity function.

## 1. The pattern

### 1.1 Schema

```sql
CREATE TABLE invoice  (id uuid PRIMARY KEY, ...);
CREATE TABLE payment  (id uuid PRIMARY KEY, ...);
CREATE TABLE shipment (id uuid PRIMARY KEY, ...);
CREATE TABLE contract (id uuid PRIMARY KEY, ...);

CREATE TABLE ledger (
  source_kind smallint NOT NULL,  -- which table source_id points to: 1 invoice, 2 payment, 3 shipment
  source_id   uuid     NOT NULL,  -- id of the referenced row
  contract_id uuid     NOT NULL,  -- reference to contract; all-zero UUID = "empty"
  amount      numeric  NOT NULL
);
```

`(source_kind, source_id)` is a **polymorphic reference**: one logical attribute ("the document this entry came from") that can point to an invoice, a payment or a shipment. `contract_id` is an ordinary single-target reference, except that "no contract" is the all-zero UUID.

### 1.2 Invariants guaranteed by the application

Let `Z` be the all-zero UUID `00000000-0000-0000-0000-000000000000`, and `T(k)` the table for kind `k` (`T(1) = invoice`, `T(2) = payment`, `T(3) = shipment`).

1. **Referential integrity.** If `source_id <> Z`, then a row with `id = source_id` exists in `T(source_kind)`. The same holds for `contract_id` and `contract`.
2. **Empty is a value, not NULL.** The columns are `NOT NULL`; "no reference" is stored as `Z`. `Z` never occurs as an id in any referenced table.
3. **Ids are globally unique.** Ids are UUIDs, so an id found in one referenced table is found in no other. Consequently, a non-empty `source_id` alone determines `source_kind`: for non-empty values, `source_kind` is a function of `source_id`.
4. **Equality means equality of the pair.** Two polymorphic references are equal when both kind and id are equal. Because of (3), for non-empty values this is the same as equality of ids alone.
5. **Empty values compare equal to each other.** `Z = Z` is true, so every row with an empty reference matches every other row with an empty reference.

Invariant 5 is the decisive difference from the textbook design. With `NULL`, "no reference" never matches anything. With a sentinel, it matches everything else that is empty — usually the largest group in the column.

### 1.3 States of a reference

| State | `source_kind` | `source_id` | Matches in a join on id |
| --- | --- | --- | --- |
| Points to an invoice | 1 | id of an `invoice` row | exactly one `invoice` row; no row of any other table |
| Points to a payment / shipment | 2 / 3 | id of a `payment` / `shipment` row | exactly one row of that table |
| Empty (single-target reference) | — | `Z` | no referenced row; **every other `Z`** in a reference-to-reference join |

Some platforms also have "empty reference of kind *k*" (kind set, id = `Z`) and "undefined" (kind = 0, id = `Z`) as distinct values; they follow the same rules, with equality on the pair.

### 1.4 Why this cannot be a declared foreign key

- A SQL foreign key references exactly one table. `source_id` references one of three, chosen per row by `source_kind`.
- Under the default `MATCH SIMPLE`, a referencing row without a referenced row is only valid when a referencing column is `NULL`. The sentinel `Z` has no row in `contract`, so `FOREIGN KEY (contract_id) REFERENCES contract` fails on the first empty value (unless a fake "empty" row is inserted into every referenced table, which platforms do not do).
- The platforms in §1.5 enforce integrity in the application server and do not create FK constraints at all.

### 1.5 Where this shape occurs

| System | Polymorphic reference | "Empty" representation | FK constraints in the database |
| --- | --- | --- | --- |
| 1C:Enterprise (on PostgreSQL) | kind number + 16-byte id (`…_RTRef`, `…_RRRef`) | all-zero id; separate "undefined" kind 0 | none |
| Microsoft Dynamics AX / 365 F&O | `RefTableId` + `RefRecId` | no NULLs at all: 0, empty string, 1900-01-01 | relations kept in application metadata |
| SAP (ABAP) | rare; natural composite keys | `NOT NULL` with initial values (spaces, zeros) | none; integrity checked by ABAP code |
| Salesforce | object type encoded in the first 3 characters of every id (`WhatId`, `WhoId`) | — | not used for custom objects; own query optimizer |
| Rails / Django / Odoo | `*_type` + `*_id`, `content_type` + `object_id`, `res_model` + `res_id` | usually `NULL` | impossible for the polymorphic pair |

The ORM pattern shows the polymorphic half of the problem; ERP platforms add the sentinel half, which is what turns estimation errors into very slow plans (§3.2).

## 2. Test data

| Table | Rows | Notes |
| --- | ---: | --- |
| `invoice` | 200 000 | referenced 10 times each from `ledger` |
| `payment` | 20 000 | referenced 30 times each |
| `shipment` | 2 000 | referenced 100 times each |
| `contract` | 10 000 | |
| `ledger` | 2 800 000 | kinds 1 / 2 / 3: 71.4 % / 21.4 % / 7.1 %; `contract_id = Z` in 2 199 071 rows (78.5 %) |
| `ledger_fk` | 2 800 000 | the same data in textbook form: one nullable FK column per target, `NULL` = no reference |
| `note` | 55 661 | 2 % sample of `ledger(source_kind, source_id)` — a second table holding the same polymorphic reference |
| `request` / `request_null` | 20 | 10 rows with an empty contract (`Z` / `NULL`), 10 with real contracts |

Statistics after `ANALYZE`: `ledger.source_id` n_distinct = 153 183 (true 222 000), `ledger.contract_id` n_distinct = 5 352, top MCV frequency of `contract_id` = 0.786 (the value `Z`).

## 3. What goes wrong

### 3.1 Join from the polymorphic reference to one target table (T1)

```sql
-- T1b
SELECT count(*) FROM ledger l JOIN shipment s ON l.source_id = s.id
WHERE l.source_kind = 3;
```

| Test | Query | Estimated | Actual |
| --- | --- | ---: | ---: |
| T1a | `ledger ⋈ shipment` on `source_id = id`, no kind condition | 36 903 | 200 000 |
| T1b | the same with `source_kind = 3` | 2 669 | 200 000 |
| T1c | `ledger ⋈ payment` with `source_kind = 2` | 78 418 | 600 000 |
| T1b + extended statistics `(ndistinct, dependencies, mcv)` on `(source_kind, source_id)` | | 2 584 | 200 000 |

**How the estimate is formed.** `eqjoinsel` has no MCV list on the unique side (`shipment.id`), so it uses `1 / max(nd(ledger.source_id), nd(shipment.id))`:

- T1a: `2 800 000 × 2 000 / 153 183 ≈ 36 600` rows. The estimator assumes the 2 000 shipment ids are a random subset of all 153 183 distinct `source_id` values.
- T1b: the restriction `source_kind = 3` (selectivity 0.0723) is applied **independently** on top: `36 600 × 0.0723 ≈ 2 650`.

**What is missing.** By invariants 1 and 3, every row with `source_kind = 3` matches exactly one shipment, and no other row matches any. The correct estimate for both T1a and T1b is "rows of kind 3": `2 800 000 × 0.0723 = 202 533`. In T1b the kind condition is *implied* by the join and must not reduce the estimate further; the estimator multiplies it in a second time.

Extended statistics on `(source_kind, source_id)` do not change the estimate: PostgreSQL applies them to restriction clauses of one relation, never to a join clause.

### 3.2 The empty sentinel under a parameterized scan (T2)

```sql
-- T2b: 20 driving rows, 10 of them with the empty contract Z
SELECT count(*) FROM request r
WHERE NOT EXISTS (SELECT 1 FROM ledger l
                  WHERE l.contract_id = r.contract_id AND l.amount < 0);
```

| Test | Plan | Rows per probe: estimated / actual | Execution time |
| --- | --- | ---: | ---: |
| T2a | `contract_id = $1` with a generic plan, called with `Z` | 522 / 2 199 071 | — |
| T2b | Nested Loop Anti Join, parameterized Index Scan on `ledger(contract_id)` | ≈ 522 (1 after the filter) / 1 099 565 on average | 4 543 ms |
| T2c | the same query on `ledger_fk`, `NULL` instead of `Z` | 63 / 29 | 8 ms |
| T2d | T2b with `enable_nestloop = off` (Hash Anti Join) | — | 358 ms |

**How the estimate is formed.** The inner side of a nested loop is estimated as a restriction `contract_id = <outer value>`. The outer value is unknown at plan time, so `var_eq_non_const()` uses `(1 − nullfrac) / n_distinct = 1 / 5 352`, i.e. 522 rows per probe. The MCV list, which says that one value covers 78.6 % of the table, only caps this number from above; it never raises it. The planner therefore believes each probe is cheap and picks the nested loop.

**Why `NULL` is fine and `Z` is not.** With `NULL` (T2c) the estimator removes the null fraction, and the 10 driving rows with `NULL` find nothing, because `=` is strict. With `Z` (T2b) half of the probes hit the 2.2 M rows holding `Z`, and each of them is filtered row by row.

**What is missing.** The distribution of the outer side is known: half of `request.contract_id` is `Z`. An estimator that matches the two distributions gives the expected rows per probe as `Σ_v P_outer(v) · N_inner · P_inner(v)` = `0.5 × 2 199 071 + 0.5 × ≈112 ≈ 1 099 590`, essentially the measured 1 099 565. `eqjoinsel` already does this MCV-to-MCV matching for the join as a whole; the parameterized path does not.

T2a shows the same error for a generic plan, where nothing is known about the parameter. It is listed to show that the problem is not specific to joins; T2b is the case that matters, because the outer distribution *is* available.

### 3.3 Reference = reference (T3)

```sql
-- T3a: two tables holding the same polymorphic reference
SELECT count(*) FROM ledger l JOIN note n
  ON l.source_kind = n.source_kind AND l.source_id = n.source_id;
```

| Test | Join clauses | Estimated | Actual |
| --- | --- | ---: | ---: |
| T3a | kind and id | 577 448 | 1 153 360 |
| T3b | id only | 1 027 022 | 1 153 360 |
| T3a + extended statistics on both tables | kind and id | 572 444 | 1 153 360 |

The two join clauses are estimated independently and multiplied. The kind clause contributes `Σ_k P_l(k) · P_n(k) ≈ 0.56`, which halves the estimate. By invariant 3, equality of non-empty ids already implies equality of kinds, so the correct contribution of the kind clause is 1. The remaining gap in T3b (1.03 M vs 1.15 M) is the n_distinct underestimate of `source_id` from sampling and is a separate issue.

In general the kind clause contributes `Σ_k P_l(k) · P_n(k)`; with `k` equally frequent kinds that is `1/k`, so the underestimate grows with the number of kinds.

### 3.4 Side note: the textbook shape is misestimated too (T1d)

```sql
SELECT count(*) FROM ledger_fk l JOIN shipment s ON l.shipment_id = s.id;
```

Estimated 2 800 000, actual 200 000 (×14 over). Here the FK is declared and the planner uses it, but `get_foreign_key_join_selectivity()` deliberately ignores the null fraction of the referencing column (see the `XXX` comment in `costsize.c`): every `ledger_fk` row is assumed to match one shipment, though 92.9 % of `shipment_id` values are `NULL`. So "just normalise the schema" would not produce correct estimates either.

## 4. Why existing mechanisms do not help

| Mechanism | Why it does not cover the pattern |
| --- | --- |
| Declared `FOREIGN KEY` | Cannot express a polymorphic target (§1.4); rejects the sentinel; would not be accepted by the platform's DDL anyway. Even where declared, the null fraction is ignored (T1d). |
| `NOT ENFORCED` FK (PostgreSQL 18) | Same expressiveness limits; in addition, `get_relation_foreign_keys()` skips not-enforced FKs, so the planner does not use them for estimation. |
| Extended statistics | Applied to restriction clauses of a single relation (and to grouping). They are not used for join clauses or for the "implied" kind condition (T1b, T3a unchanged). |
| Higher statistics target | Changes the inputs, not the formulas: T1 and T3 are independence assumptions, T2 is `1/n_distinct` by construction. |
| Rewriting the queries | The SQL is generated by the platform; the user cannot change it. |
| Changing the data model | Not possible for a third-party platform; and the textbook model is misestimated as well (T1d). |

## 5. What a custom estimator needs

The missing knowledge is small and static:

1. **Which columns form one reference**: `(source_kind, source_id)`, and that kind is a function of a non-empty id (invariant 3).
2. **The sentinel**: which value means "empty" (`Z`), and that empty values equal each other (invariant 5).
3. **The kind → table mapping**, so that a join with `shipment` is known to match only kind 3 (invariant 1).

With it, the estimates above become simple:

| Case | Rule | Estimate | Actual |
| --- | --- | ---: | ---: |
| T1a, T1b | FK semantics within the kind: rows of kind 3 = `N · P(kind = 3)`; the kind condition is implied, selectivity 1 | 202 533 | 200 000 |
| T1c | `N · P(kind = 2)` | 595 000 | 600 000 |
| T2b | match the outer and inner distributions, empty value included | ≈ 1 099 590 per probe | 1 099 565 |
| T3a | kind clause implied by the id clause, selectivity 1 | 1 027 022 | 1 153 360 |

Where it can plug in today:

- **Operator selectivity functions** (`RESTRICT` and `JOIN` of `CREATE OPERATOR` / `ALTER OPERATOR`). This is the only existing extension point that changes the formula rather than the statistics. It is scoped to the operator (`uuid = uuid`, `bytea = bytea`), not to columns, so the function must recognise reference columns from metadata and fall back to `eqsel` / `eqjoinsel` for everything else. Both functions are needed: `JOIN` for join size, `RESTRICT` for parameterized inner scans (T2b), where the other side appears as a `Var` of another relation.
- **Statistics hooks** (`get_relation_stats_hook` and similar) can substitute statistics, but not the independence assumptions of §3.1 and §3.3.
- A prototype that implements these rules as operator selectivity functions for one platform is available as an extension: [pg_refsel](https://github.com/danolivo/pg_refsel).

What core PostgreSQL would need to make this unnecessary is a way to declare such references as *information for the planner*: a polymorphic, sentinel-aware, not-enforced foreign key that the estimator uses. Until then, a custom selectivity function is the only way to give the planner facts the application already guarantees.

## Appendix A. Reproduction

Two scripts: `setup.sql` builds the data (≈ 30 s), `tests.sql` runs all tests above with `EXPLAIN (ANALYZE, TIMING OFF)`.

```sh
createdb fkdemo
psql -d fkdemo -f setup.sql
psql -d fkdemo -f tests.sql
```

### setup.sql

```sql
SET max_parallel_workers_per_gather = 0;
SELECT setseed(0.42);

CREATE TABLE invoice  (id uuid PRIMARY KEY, n int);
CREATE TABLE payment  (id uuid PRIMARY KEY, n int);
CREATE TABLE shipment (id uuid PRIMARY KEY, n int);
CREATE TABLE contract (id uuid PRIMARY KEY, n int);
INSERT INTO invoice  SELECT gen_random_uuid(), g FROM generate_series(1, 200000) g;
INSERT INTO payment  SELECT gen_random_uuid(), g FROM generate_series(1,  20000) g;
INSERT INTO shipment SELECT gen_random_uuid(), g FROM generate_series(1,   2000) g;
INSERT INTO contract SELECT gen_random_uuid(), g FROM generate_series(1,  10000) g;

CREATE TABLE ledger (
  source_kind smallint NOT NULL,     -- 1 = invoice, 2 = payment, 3 = shipment
  source_id   uuid     NOT NULL,
  contract_id uuid     NOT NULL,     -- all-zero UUID = empty
  amount      numeric  NOT NULL
);
INSERT INTO ledger
SELECT 1, i.id,
       CASE WHEN random() < 0.7 THEN '00000000-0000-0000-0000-000000000000'::uuid
            ELSE c.a[1 + (g * 7919 + i.n) % 10000] END,
       random() * 1000
FROM invoice i, generate_series(1, 10) g,
     (SELECT array_agg(id ORDER BY n) a FROM contract) c;          -- 2.0 M rows, 10 per invoice
INSERT INTO ledger SELECT 2, p.id, '00000000-0000-0000-0000-000000000000', random() * 1000
FROM payment p, generate_series(1, 30) g;                          -- 0.6 M rows, 30 per payment
INSERT INTO ledger SELECT 3, s.id, '00000000-0000-0000-0000-000000000000', random() * 1000
FROM shipment s, generate_series(1, 100) g;                        -- 0.2 M rows, 100 per shipment
CREATE INDEX ON ledger (source_id);
CREATE INDEX ON ledger (contract_id);

-- textbook shape: one nullable FK per target, NULL = no reference
CREATE TABLE ledger_fk (
  invoice_id  uuid REFERENCES invoice,
  payment_id  uuid REFERENCES payment,
  shipment_id uuid REFERENCES shipment,
  contract_id uuid REFERENCES contract,
  amount      numeric NOT NULL
);
INSERT INTO ledger_fk
SELECT CASE WHEN source_kind = 1 THEN source_id END,
       CASE WHEN source_kind = 2 THEN source_id END,
       CASE WHEN source_kind = 3 THEN source_id END,
       NULLIF(contract_id, '00000000-0000-0000-0000-000000000000'),
       amount
FROM ledger;
CREATE INDEX ON ledger_fk (shipment_id);
CREATE INDEX ON ledger_fk (contract_id);

-- second table with the same polymorphic reference
CREATE TABLE note AS
SELECT source_kind, source_id FROM ledger TABLESAMPLE BERNOULLI (2) REPEATABLE (42);

-- driving table: 10 empty contracts, 10 real ones
CREATE TABLE request AS
SELECT CASE WHEN g <= 10 THEN '00000000-0000-0000-0000-000000000000'::uuid
            ELSE (SELECT id FROM contract WHERE n = g * 37) END AS contract_id
FROM generate_series(1, 20) g;
CREATE TABLE request_null AS
SELECT NULLIF(contract_id, '00000000-0000-0000-0000-000000000000') AS contract_id FROM request;

VACUUM ANALYZE;
```

### tests.sql

```sql
SET max_parallel_workers_per_gather = 0;
-- T1a / T1b / T1c / T1d
EXPLAIN (ANALYZE, TIMING OFF) SELECT count(*) FROM ledger l JOIN shipment s ON l.source_id = s.id;
EXPLAIN (ANALYZE, TIMING OFF) SELECT count(*) FROM ledger l JOIN shipment s ON l.source_id = s.id WHERE l.source_kind = 3;
EXPLAIN (ANALYZE, TIMING OFF) SELECT count(*) FROM ledger l JOIN payment p ON l.source_id = p.id WHERE l.source_kind = 2;
EXPLAIN (ANALYZE, TIMING OFF) SELECT count(*) FROM ledger_fk l JOIN shipment s ON l.shipment_id = s.id;
-- T2a
PREPARE q(uuid) AS SELECT count(*) FROM ledger WHERE contract_id = $1;
SET plan_cache_mode = force_generic_plan;
EXPLAIN (ANALYZE, TIMING OFF) EXECUTE q('00000000-0000-0000-0000-000000000000');
RESET plan_cache_mode;
-- T2b / T2c / T2d
EXPLAIN (ANALYZE, TIMING OFF) SELECT count(*) FROM request r
WHERE NOT EXISTS (SELECT 1 FROM ledger l WHERE l.contract_id = r.contract_id AND l.amount < 0);
EXPLAIN (ANALYZE, TIMING OFF) SELECT count(*) FROM request_null r
WHERE NOT EXISTS (SELECT 1 FROM ledger_fk l WHERE l.contract_id = r.contract_id AND l.amount < 0);
SET enable_nestloop = off;
EXPLAIN (ANALYZE, TIMING OFF) SELECT count(*) FROM request r
WHERE NOT EXISTS (SELECT 1 FROM ledger l WHERE l.contract_id = r.contract_id AND l.amount < 0);
RESET enable_nestloop;
-- T3a / T3b
EXPLAIN (ANALYZE, TIMING OFF) SELECT count(*) FROM ledger l JOIN note n
  ON l.source_kind = n.source_kind AND l.source_id = n.source_id;
EXPLAIN (ANALYZE, TIMING OFF) SELECT count(*) FROM ledger l JOIN note n ON l.source_id = n.source_id;
-- extended statistics do not change T1b / T3a
CREATE STATISTICS ledger_src (ndistinct, dependencies, mcv) ON source_kind, source_id FROM ledger;
CREATE STATISTICS note_src   (ndistinct, dependencies, mcv) ON source_kind, source_id FROM note;
ANALYZE ledger, note;
EXPLAIN (ANALYZE, TIMING OFF) SELECT count(*) FROM ledger l JOIN shipment s ON l.source_id = s.id WHERE l.source_kind = 3;
EXPLAIN (ANALYZE, TIMING OFF) SELECT count(*) FROM ledger l JOIN note n
  ON l.source_kind = n.source_kind AND l.source_id = n.source_id;
```

## References

- PostgreSQL source: `get_foreign_key_join_selectivity()` in `src/backend/optimizer/path/costsize.c` (the `XXX` comment on nulls); `var_eq_non_const()` and `eqjoinsel()` in `src/backend/utils/adt/selfuncs.c`.
- [pgsql-hackers: NOT ENFORCED constraint feature](https://www.postgresql.org/message-id/f3cf31c6-066f-41aa-ae8a-236e0cc7e8d1%40eisentraut.org) — not-enforced FKs are ignored by `get_relation_foreign_keys()`.
- [PostgreSQL 18: CREATE STATISTICS](https://www.postgresql.org/docs/18/sql-createstatistics.html), [CREATE OPERATOR](https://www.postgresql.org/docs/18/sql-createoperator.html), [Operator Optimization Information](https://www.postgresql.org/docs/18/xoper-optimization.html).
- [Microsoft Dynamics AX 2012: Null Values for Data Types](https://learn.microsoft.com/en-us/previous-versions/dynamicsax-2012/developer/null-values-for-data-types)
- [Dynamics AX 2012: DocuRef (RefTableId / RefRecId)](https://technet.microsoft.com/EN-US/gg960859(v=ax.60))
- [ABAP Keyword Documentation: Database Integrity](https://eduardocopat.github.io/abap-docs/7.31/abendb_integrity) (constraints and triggers are not used by AS ABAP)
- [SAP Help: initial values (NOT NULL) in the ABAP Dictionary](https://help.sap.com/saphelp_nw73/helpdata/en/cf/21ebf0446011d189700000e8322d00/content.htm)
- [Salesforce: record id key prefixes](https://help.salesforce.com/apex/HTViewSolution?id=000005995), [Large Data Volumes: Lightning Platform Query Optimizer](https://developer.salesforce.com/docs/platform/salesforce-large-data-volumes-bp/guide/ldv-deployments-infrastructure-for-performance.html)
- [Rails polymorphic associations and foreign keys](https://thoughtbot.com/blog/a-javascript-developer-s-guide-to-rails-what-is-polymorphic-rails-model), [GitLab: Polymorphic Associations](https://docs.gitlab.com/development/database/polymorphic_associations/), [Django: GenericForeignKey](https://docs.djangoproject.com/en/5.0/ref/contrib/contenttypes/)
- [1C:Enterprise: storage of composite types (in Russian)](https://its.1c.ru/db/content/metod8dev/src/developers/platform/metod/other/i8101828.htm)
