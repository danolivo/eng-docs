# Расширенная статистика не участвует в оценке параметризованного скана (ppi\_rows)

Dec 15, 2026 @Andrei Lepikhov

## Краткий вывод

В PostgreSQL 18 расширенная статистика таблицы не применяется к её собственным ограничениям, когда таблица сканируется параметризованно (внутренняя сторона Nested Loop). Число строк на пробу (`ppi_rows`) и стоимость индекса считаются в предположении независимости, а размер соединения — с расширенной статистикой. В плане это видно как «NL 201 строка при 20 пробах по 1 строке».

- Причина: `find_single_rel_for_clauses` (`clausesel.c:523`) отбрасывает весь список условий, если хотя бы одно условие ссылается на два отношения, и не смотрит на `varRelid`.
- Ошибка только в сторону недооценки, на величину корреляции ограничений. Сверху её ограничивает `rel->rows`.
- Проверено на ванильной сборке REL\_18\_STABLE `fa1dca8` (18.7); в master `9fa4febedd` (2026-12-15) код тот же.
- Прототип исправления на 2 строки кода: при `varRelid != 0` брать отношение по `varRelid`. Все 235 регрессионных тестов ядра проходят, ожидаемый вывод не меняется, повтор даёт точную оценку.
- Патч Ильи Евдокимова (CF 7161) решает соседнюю задачу и этот случай закрывает только для статистики зависимостей, не для MCV.

## Воспроизведение

Таблица `t` на 100 000 строк: `c ≡ a` (10 значений, корреляция 100 %), `b` (1000 значений) от `a` не зависит. Статистика MCV на `(a, c)`. Внешняя таблица `o` — 20 значений `b`.

```sql
CREATE TABLE t AS SELECT i % 10 AS a, (i / 10) % 1000 AS b, i % 10 AS c, repeat('x', 50) AS pad
  FROM generate_series(0, 99999) i;
CREATE INDEX t_b ON t (b);
CREATE TABLE o AS SELECT x FROM generate_series(1, 20) x;
CREATE STATISTICS t_ac (mcv) ON a, c FROM t;
VACUUM ANALYZE t, o;
SET max_parallel_workers_per_gather = 0;
SET enable_hashjoin = off; SET enable_mergejoin = off; SET enable_memoize = off;
EXPLAIN ANALYZE SELECT * FROM o JOIN t ON t.b = o.x WHERE t.a = 3 AND t.c = 3;
```

```
Nested Loop  (cost=4.64..3747.77 rows=201) (actual rows=200 loops=1)
  ->  Seq Scan on o  (rows=20) (actual rows=20 loops=1)
  ->  Bitmap Heap Scan on t  (cost=4.64..187.32 rows=1) (actual rows=10 loops=20)
        Recheck Cond: (b = o.x)
        Filter: ((a = 3) AND (c = 3))
```

Оценки тех же условий в разных контекстах:

| запрос к `t` | оценка, строк | факт, строк | расширенная статистика |
| --- | --: | --: | --- |
| `a = 3 AND c = 3` (`rel->rows`) | 10 043 | 10 000 | применена |
| `b = 7 AND a = 3 AND c = 3` (константа) | 10 | 10 | применена |
| `b = o.x AND a = 3 AND c = 3` (проба NL) | 1 | 10 | не применена |
| то же после `DROP STATISTICS t_ac` | 1 | 10 | нет |

Без статистики план согласован, но ошибочен целиком (NL 20 при факте 200). Со статистикой размер соединения верный (201), а проба — нет.

Вариант с индексом `t (b, a, c)` показывает, что ошибка попадает и в стоимость доступа:

| запрос | план внутренней стороны | оценка, строк | стоимость | факт |
| --- | --- | --: | --: | --: |
| `b = 7 AND a = 3 AND c = 3` | Bitmap Heap Scan | 10 | 41.78 | 10 |
| `b = o.x AND a = 3 AND c = 3` | Index Scan | 1 | 8.12 | 10 на пробу |

На недооценке выбран другой метод доступа: обычный Index Scan, рассчитанный на одно чтение heap.

## Механизм

Число строк на пробу считается одним вызовом `clauselist_selectivity` по смешанному списку условий, и расширенная статистика выключается для всего списка из-за одного условия параметризации. Ссылки ниже — на REL\_18\_STABLE `fa1dca8`.

1. `get_baserel_parampathinfo` (`relnode.c:1617`) вызывает `get_parameterized_baserel_size` (`costsize.c:5379`). Та склеивает условия: `list_concat_copy(param_clauses, rel->baserestrictinfo)` (`costsize.c:5391`) и вызывает `clauselist_selectivity(root, allclauses, rel->relid, JOIN_INNER, NULL)`. Результат кешируется в `ppi_rows` и копируется в `path->rows` каждого параметризованного пути.
2. `clauselist_selectivity_ext` (`clausesel.c:144`) применяет расширенную статистику, только если `find_single_rel_for_clauses` вернула одно отношение.
3. `find_single_rel_for_clauses` (`clausesel.c:523`) для каждого условия требует `bms_get_singleton_member(rinfo->clause_relids, &relid)`. У `t.b = o.x` `clause_relids = {o, t}`, функция возвращает NULL. Аргумент `varRelid`, который здесь равен `t`, она не получает.
4. Ни MCV, ни зависимости не вызываются. Все три условия оцениваются поклаузно: 100 000 × 0,001 × 0,1 × 0,1 = 1 строка вместо 10.
5. Проверка `if (nrows > rel->rows) nrows = rel->rows` (`costsize.c:5400`) ограничивает оценку только сверху, недооценку она пропускает.
6. Размер соединения считает `calc_joinrel_size_estimate` из `rel->rows`, где расширенная статистика сработала: 20 × 10 043 / 1000 ≈ 201. Отсюда несогласованность внутри одного плана.

То же происходит при оценке стоимости индекса: `genericcostestimate` (`selfuncs.c:7148`) и `btcostestimate` (`selfuncs.c:7731`) вызывают `clauselist_selectivity` по условиям индекса с `varRelid = index->rel->relid`, а условие параметризации входит в индексные условия. Заниженная селективность даёт заниженные `numIndexTuples` и число чтений heap.

Трасса gdb на ванильной сборке: точки останова на `statext_clauselist_selectivity` и `get_parameterized_baserel_size`, запрос NL из воспроизведения.

```
== statext_clauselist_selectivity called from:
#0  statext_clauselist_selectivity
#1  clauselist_selectivity_ext
#2  set_baserel_size_estimates      <- rel->rows: статистика применена
#3  make_one_rel
== get_parameterized_baserel_size    <- ppi_rows: вызова statext после нет
```

## Где стреляет

Дефект срабатывает, когда у таблицы на внутренней стороне Nested Loop есть хотя бы два ограничения, связанных объектом расширенной статистики, и таблица читается параметризованно. Ошибка равна степени корреляции этих ограничений и всегда в сторону недооценки.

| где | что занижено | последствие |
| --- | --- | --- |
| `get_parameterized_baserel_size` → `ppi_rows` | строки на пробу (`path->rows` всех параметризованных путей таблицы) | NL выглядит дешевле; CPU-стоимость строк внутренней стороны занижена |
| `genericcostestimate`, `btcostestimate` | `indexSelectivity`, `numIndexTuples`, чтения heap | Index Scan вместо Bitmap (повтор: стоимость 8.12 при реальной около 41); индексный путь выигрывает у хеша |
| Memoize над параметризованным путём | строк на ключ кэша | размер элемента кэша и оценка выгоды по заниженным строкам |
| узлы выше NL | ничего: размер соединения из `rel->rows` | в EXPLAIN «NL 201 при 20 × 1», путаница при разборе планов |

Когда дефект не проявляется:

- у таблицы нет объектов расширенной статистики: тогда занижены и `rel->rows`, и проба, план согласован, но ошибочен целиком;
- связь только между колонкой параметризации и ограничением (`t.b = o.x AND t.a = 3` при статистике на `(a, b)`): MCV с параметром не работает и сейчас; это задача патча CF 7161;
- ограничение одно: применять статистику не к чему.

В 1С (не проверено): временная таблица с ограничениями `_TYPE = const AND _RTRef = const` и пробой по `_RRRef = outer.ref`. pg\_refstats строит статистику по таким тройкам составных полей, а 15-12 соединения временных таблиц по составным полям переходили с Hash на NL + Memoize. Проверка — по планам из `auto_explain` прогонов `erp_v_ab_a` и `erp_v_ab_b`: внутренний скан с двумя и более константными ограничениями на одной таблице и большой ошибкой строк на пробу.

## Прототип исправления

При `varRelid != 0` брать отношение по `varRelid`, если `find_single_rel_for_clauses` вернула NULL. Чужие условия расширенная статистика отбросит сама: `statext_is_compatible_clause` (`extended_stats.c:1644`) требует `clause_relids == {relid}`, поэтому условие параметризации уходит в обычную поклаузную оценку.

```diff
--- a/src/backend/optimizer/path/clausesel.c
+++ b/src/backend/optimizer/path/clausesel.c
@@ -142,6 +142,17 @@ clauselist_selectivity_ext(PlannerInfo *root,
 	 * it has extended statistics, try to apply those.
 	 */
 	rel = find_single_rel_for_clauses(root, clauses);
+
+	/*
+	 * When estimating a parameterized scan (varRelid != 0) the list mixes the
+	 * rel's own restriction clauses with join clauses that reference other
+	 * rels.  Extended statistics of varRelid still apply to the former;
+	 * statext_is_compatible_clause() rejects the latter, so they fall through
+	 * to per-clause estimation below.
+	 */
+	if (rel == NULL && varRelid != 0)
+		rel = find_base_rel(root, varRelid);
+
 	if (use_extended_stats && rel && rel->rtekind == RTE_RELATION && rel->statlist != NIL)
 	{
```

Результат на том же повторе:

| запрос | ваниль | с правкой | факт |
| --- | --: | --: | --: |
| проба NL, индекс `t_b` | 1 | 10 | 10 |
| проба NL, индекс `(b, a, c)` | 1, Index Scan 8.12 | 10, Index Scan 40.92 | 10 |
| размер соединения | 201 | 201 | 200 |

Проверки:

- `make installcheck` ядра: 235 из 235. Ожидаемый вывод ни одного теста не изменился, то есть этот путь в регрессии не покрыт; для патча нужен тест в `stats_ext`.
- Тот же путь используют `genericcostestimate`/`btcostestimate` и другие вызовы с `varRelid != 0`. Для них правка тоже включает статистику по собственным условиям таблицы; эффект на других планах не проверялся.
- Локальная сборка после проверки возвращена в ваниль; патч лежит в `/home/claude/ppi/ppi-extstats.patch`, повтор — `/home/claude/ppi/setup.sql`, `q.sql`, `q2.sql`, `trace.sql`, `gdbcmds`.

## Связь с CF 7161 и следующие шаги

Патч Ильи Евдокимова «Apply extended statistics to join clause during parameterized path costing» (август 2026, CF 7161, Needs review) решает соседнюю задачу: корреляцию между самими колонками параметризации (`t1.a = t2.a AND t1.b = t2.b`).

|  | CF 7161 v1 | эта правка |
| --- | --- | --- |
| где | ветка `rel == NULL && varRelid != 0` в `clausesel.c` + `dependency_is_compatible_clause` | та же ветка в `clausesel.c` |
| виды статистики | только dependencies | MCV и dependencies |
| условия параметризации | считает переменную другого отношения псевдоконстантой | оцениваются поклаузно, как сейчас |
| наш повтор (MCV на `(a, c)`) | не закрывает | закрывает |
| тот же повтор со статистикой dependencies | закрывает попутно (по коду, не проверялось) | закрывает |
| корреляция колонок параметризации | закрывает | не закрывает |

Правки дополняют друг друга. В ответе Vondra Илья объяснил, что MCV нельзя применить к условию с переменной внешнего отношения: `mcv_get_match_bitmap()` требует константу. Это верно для самого условия параметризации, но не мешает применить MCV к остальным ограничениям таблицы. Именно это и делает наша правка.

Следующие шаги:

- [ ] Проверить повтор со статистикой dependencies на v1 CF 7161.
- [ ] Добавить тест в `stats_ext` (повтор из этого документа, оба индекса).
- [ ] Предложить правку и повтор в тред CF 7161 или отдельным письмом.
- [ ] Найти на стенде 1С планы, где дефект даёт ошибку на пробе (временные таблицы с составными полями).

## Источники

- [Письмо Ильи Евдокимова, 2026-08-17](https://www.postgresql.org/message-id/7b1bd383-fa74-4c0e-a75a-52ff9c753750%40tantorlabs.com)
- [Ответ Tomas Vondra](https://www.postgresql.org/message-id/e651725f-4bf0-4fa6-8c5d-db27d96a2e31%40vondra.me)
- [Ответ Ильи про MCV и ndistinct, 2026-09-15](https://www.postgresql.org/message-id/24bf4ee2-3904-47d0-8181-96d23f3fa201%40tantorlabs.com)
- [Патч v1](https://www.postgresql.org/message-id/attachment/201819/v1-0001-Use-extended-statistics-for-join-clauses-during-p.patch)
- [CF 7161](https://commitfest.postgresql.org/61/7161/)
- Код: PostgreSQL REL\_18\_STABLE `fa1dca8`, master `9fa4febedd`.
