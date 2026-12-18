# Кто держит ссылки вне СУБД и зачем (2026-12-16)

Продолжение `refsel-prior-art-20261216.md`: не как СУБД оценивают такие ссылки, а кто их создаёт.

## Системы

| Группа | Система | Где объявлены связи | Что в БД |
|---|---|---|---|
| ERP | 1С | метаданные конфигурации | FK нет; ссылки `bytea(16)`, составной тип `_TYPE/_RTRef/_RRRef`, пустая ссылка = 16 нулевых байт; удаление по пометке с контролем ссылок — сервис платформы |
| ERP | SAP (ABAP) | ABAP Dictionary, check tables; generic/constant FK | FK в БД «не разрешены по соображениям производительности»; поля NOT NULL с начальным значением вместо NULL |
| ERP | SAP Business One | бизнес-логика, DI API | FK нет |
| ERP | Dynamics NAV / BC | TableRelation | FK могут создаваться, но отключены — только для диаграмм; CONST/FILTER-связи в SQL невыразимы |
| ERP | Dynamics AX / F&O | relations в AOT (Validate, navigational, conditional) | пустая дата 1900-01-01 |
| ERP | Oracle EBS, JDE, Siebel, PeopleSoft; Dynamics GP; Infor LN | словари приложений (PeopleTools, prompt tables; JDE table event rules) | FK нет (сводка Dataedo 2017) |
| ERP | Oracle Utilities Framework | — | правило SDK: «FK в БД не определять, индексировать колонки» |
| SaaS | Salesforce | Universal Data Dictionary, pivot-таблица Relationships | одна таблица MT_Data с flex-колонками; «полиморфные внешние ключи», без DDL во время работы |
| SaaS | ServiceNow | Dictionary: Reference (sys_id), Document ID (любая таблица + поле с именем таблицы) | строка sys_id |
| CMS/LMS | Drupal | `hook_schema` 'foreign keys' | «только для документации», не создаются и не проверяются |
| CMS/LMS | Moodle | XMLDB install.xml (FOREIGN) | создаются только индексы; 5 СУБД |
| Трекер | Jira | OfBiz entitymodel.xml | `use-foreign-keys="false"` |
| CMS | WordPress | — | наследие MyISAM, поддержку FK в dbDelta отклонили |
| ORM | Rails polymorphic, Django GenericForeignKey, Hibernate `@Any`, Laravel `morphs` | модель ORM | (type, id), FK невозможен; Django `db_constraint=False`, Hibernate `NO_CONSTRAINT` — FK можно выключить и для обычной связи |
| ORM | Prisma `relationMode = "prisma"` | Prisma schema | связи эмулируются в клиенте (PlanetScale/MongoDB); индексы вручную |
| Веб | GitHub | приложение | «не используем FK никогда»: шардинг, стоимость записи, online DDL (gh-ost) |
| Веб | Vitess / PlanetScale | приложение | online DDL с FK принципиально проблемен; PlanetScale позже добавил FK |
| Облако | Spanner, BigQuery, Snowflake, Redshift, Databricks | `NOT ENFORCED` / RELY | обратный случай: FK объявлен, но не проверяется (для оптимизатора) |

Контрпримеры: Odoo (только PostgreSQL) создаёт FK для many2one; Dynamics CRM, Primavera — с FK. Отказ от FK сильнее всего связан с поддержкой нескольких СУБД и собственным словарём.

## Причины

1. **Свой словарь + несколько СУБД.** 1С (MSSQL, PostgreSQL, Db2, Oracle), SAP, PeopleSoft (Oracle, Db2, MSSQL), Moodle, Jira, Drupal. Целостность — в слое платформы, СУБД — хранилище.
2. **Семантика шире SQL FK.** Полиморфные ссылки (1С составной тип и регистратор, Salesforce, ServiceNow Document ID, все ORM), условные связи (NAV CONST/FILTER, AX conditional, SAP constant FK). Объявить нельзя даже при желании.
3. **Значения-заглушки вместо NULL.** 1С (16 нулевых байт), SAP (initial value, NOT NULL), F&O (1900-01-01). При MATCH SIMPLE FK такую строку бы отверг: заглушка — не NULL.
4. **Жизненный цикл.** Удаление по пометке, «битые ссылки» как штатная ситуация (1С «Объект не найден»), перезагрузки, грязные данные.
5. **Запись и блокировки.** SAP, GitHub, Spanner (informational FK ради скорости записи).
6. **Эволюция схемы.** Online DDL, ветки, шардинг (GitHub, Vitess/PlanetScale); реструктуризация копированием таблиц (1С `_document12x1`).
7. **Наследие движка.** MyISAM (WordPress, ранний Jira).
8. **Мультиарендность.** Salesforce: виртуальная схема, без DDL.

## Что это значит для pg_refsel и ядра

- Причины 2 и 3 — структурные: такие ссылки не выражаются даже через `NOT ENFORCED` FK. Режим «NOT ENFORCED для оценок» в ядре покроет Drupal/Moodle/Jira/Prisma/GitHub (одна цель, NULL как «нет ссылки»), но не ERP. Для ERP нужны вид (дискриминатор) и доля заглушек — то, что делает pg_refsel.
- Знание о связях почти везде лежит в машиночитаемом словаре: DDIC, AOT, entitymodel.xml, install.xml, hook_schema, Prisma schema, конфигурация 1С. Обобщение pg_refsel: загрузчик деклараций из словаря вместо схемы имён (для 1С — DBNames).
- Каждая такая система — отдельный «диалект» ссылок, поэтому разумное ядро — общий механизм деклараций (цель, вид, заглушка), а распознавание — плагины.

## Источники

- 1С: ITS «Размещение данных … Таблицы и поля» (8.3.27), ITS metod8dev i8101828 (типы полей по СУБД), ITS i8102710 (удаление по пометке и контроль ссылочной целостности); Infostart 184361 (составные типы, цитата Нуралиева), 80438 («Объект не найден»), форум topic265953 (_TYPE/_RTRef/_RRRef)
- SAP: help.sap.com «Foreign Key Constraints» (CRM 6.0, SCM 7.0); ABAP keyword docs «Foreign Key», «Flag for Initial Values»; help.sap.com «Initial Values»; blogs.sap.com ?p=136695 (Business One)
- Microsoft: learn.microsoft.com NAV 2015 dd338696, NAV 2018 «Maintaining Table Relationships on SQL Server»; AX 2012 «Best Practices for Table Relations», «Defining Table Relations»; F&O «Entity modeling» (пустая дата)
- Oracle: Dataedo «Major Applications Do Not Use Foreign Key Constraints» (2017-08-09); Utilities Framework SDK «Foreign Key Constraints»; orafaq comp.databases.oracle.misc 1997-08 (PeopleSoft); PeopleSoft Database (PeopleTools 8.59); JDE «Table Event Rules»
- Dataedo «9 reasons why there are no foreign keys»
- Salesforce: developer.salesforce.com Multi_Tenant_Architecture; O'Reilly «Force.com Multitenant Architecture» гл. 8; слайды «How we do the magic we do»
- ServiceNow: docs Reference field, Document ID field
- Drupal: api.drupal.org Schema API, issue 911352; Moodle: docs Development:Database, XMLDB; Jira: developer.atlassian.com database-schema, KB «Incorrect database type specified», community Q208740; WordPress: codex Talk:Database_Description, trac 19207
- ORM: thoughtbot (Rails polymorphic), GitLab polymorphic_associations; Django contenttypes, ticket 35129; Hibernate `@Any` javadoc 6.1; Laravel morphs; Prisma relation mode, PlanetScale docs
- GitHub: gh-ost issue 331 (Shlomi Noach); Vitess blog 2021-06-15; PlanetScale blog «The challenges of supporting foreign key constraints»
- Spanner: docs foreign-keys overview / how-to
- Odoo: Odoo 11 Development Cookbook (many2one создаёт FK)
