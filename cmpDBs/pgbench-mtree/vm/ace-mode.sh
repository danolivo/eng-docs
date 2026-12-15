# shellcheck shell=bash
# The ACE command group under test, for the scripts of the control VM.
# Sourced by common.sh, and by ace-run.sh and final-check.sh when they run
# outside the stand (PGBM_LOCAL=1).

# ACE_MODE (run.env): mtree or blockmap, the ACE command group under test
ACE_MODE=${ACE_MODE:-mtree}
# ace_tree_table SERVICE TABLE: the tree table (mtree) or the block table
# (blockmap) of a user table on one node, schema-qualified; empty if none
ace_tree_table() {
    if [ "$ACE_MODE" = blockmap ]; then
        psql -X -tA "service=$1" -c "SELECT 'pgedge_ace_blockmap.' || quote_ident(block_table)
            FROM pgedge_ace_blockmap.ace_blockmap_metadata
            WHERE schema_name = 'public' AND table_name = '$2'" 2> /dev/null
    else
        echo "pgedge_ace.ace_mtree_public_$2"
    fi
}
# ace_tree_tables SERVICE: all tree tables or block tables on one node
ace_tree_tables() {
    if [ "$ACE_MODE" = blockmap ]; then
        psql -X -tA "service=$1" -c "SELECT 'pgedge_ace_blockmap.' || quote_ident(relname) FROM pg_stat_user_tables
            WHERE schemaname = 'pgedge_ace_blockmap' AND relname LIKE 'bm\_%'"
    else
        psql -X -tA "service=$1" -c "SELECT 'pgedge_ace.' || quote_ident(relname) FROM pg_stat_user_tables
            WHERE schemaname = 'pgedge_ace' AND relname LIKE 'ace\_mtree\_%' AND relname <> 'ace_mtree_metadata'"
    fi
}
# write_full_config FROM TO: an ace.yaml whose blockmap schema does not
# exist, so table-diff finds no block list and compares the whole table
write_full_config() {
    awk '/^[A-Za-z_]+:/ { top = $1 }
        top == "blockmap:" && /^  schema:/ { print "  schema: \"pgbm_no_blockmap\""; next }
        { print }' "$1" > "$2"
}
