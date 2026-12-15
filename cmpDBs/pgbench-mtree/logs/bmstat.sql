SELECT m.table_name, s.n_live_tup, s.n_tup_upd, s.n_tup_hot_upd, s.n_dead_tup, pg_size_pretty(pg_total_relation_size(s.relid)) size
FROM pg_stat_user_tables s JOIN pgedge_ace_blockmap.ace_blockmap_metadata m ON m.block_table = s.relname
WHERE s.schemaname = 'pgedge_ace_blockmap' ORDER BY 1;
