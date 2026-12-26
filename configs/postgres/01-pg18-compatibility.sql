-- pg_stat_bgwriter as it was before PostgreSQL 17, for Vector's
-- postgresql_metrics source. PostgreSQL 17 moved the checkpoint columns to
-- pg_stat_checkpointer and dropped buffers_backend and buffers_backend_fsync;
-- Vector still reads all of them, and reports postgresql_up 0 and no other
-- PostgreSQL metric when one is missing.
--
-- Only a session whose search_path names compat before pg_catalog sees this
-- view. configs/vector/vector.yaml sets that for Vector's own connection.
--
-- Runs once, on the first start against an empty data volume. It can be run
-- again, and has to be run by hand for a volume created before it existed:
--   docker exec dev-postgres psql -U dev_admin -d dev_database \
--     -f /docker-entrypoint-initdb.d/01-pg18-compatibility.sql
CREATE SCHEMA IF NOT EXISTS compat;

CREATE OR REPLACE VIEW compat.pg_stat_bgwriter AS
SELECT
    c.num_timed AS checkpoints_timed,
    c.num_requested AS checkpoints_req,
    c.write_time AS checkpoint_write_time,
    c.sync_time AS checkpoint_sync_time,
    c.buffers_written AS buffers_checkpoint,
    b.buffers_clean,
    b.maxwritten_clean,
    io.buffers_backend,
    io.buffers_backend_fsync,
    b.buffers_alloc,
    b.stats_reset
FROM pg_catalog.pg_stat_bgwriter AS b
CROSS JOIN pg_catalog.pg_stat_checkpointer AS c
CROSS JOIN (
    -- Blocks that backends wrote or added themselves
    SELECT
        (coalesce(sum(coalesce(write_bytes, 0) + coalesce(extend_bytes, 0)), 0)
            / current_setting('block_size')::bigint)::bigint AS buffers_backend,
        coalesce(sum(fsyncs), 0)::bigint AS buffers_backend_fsync
    FROM pg_catalog.pg_stat_io
    WHERE object = 'relation'
        AND backend_type NOT IN ('background writer', 'checkpointer')
) AS io;
