-- event-index.ts reads the append-only log by integer primary key.
-- Keep the UNIQUE constraint for replay detection.
DROP INDEX IF EXISTS idx_ring_events_day;
DROP INDEX IF EXISTS idx_ring_events_ring_ts;
