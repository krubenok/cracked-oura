-- Existing rows stay in ring_events. New uploads append immutable blocks,
-- normally one per upload, local day and hour of the ring's hardware clock.
-- position is the cumulative count *before* this block, so the primary
-- key also detects two writers attempting to append to the same prefix.
CREATE TABLE IF NOT EXISTS ring_packs (
  ring_id TEXT NOT NULL,
  position INTEGER NOT NULL CHECK(position >= 0),
  day_key TEXT NOT NULL,
  tick_hour INTEGER NOT NULL,
  clock_ms INTEGER,
  first_ms INTEGER NOT NULL,
  last_ms INTEGER NOT NULL,
  packet_count INTEGER NOT NULL CHECK(packet_count BETWEEN 1 AND 320),
  max_tick INTEGER NOT NULL,
  -- Normal frames are stored byte for byte. A NULL clock means the
  -- original tuple metadata is needed, so preserve the entire JSON list.
  events BLOB NOT NULL CHECK(
    (clock_ms IS NOT NULL AND typeof(events)='blob') OR
    (clock_ms IS NULL AND typeof(events)='text' AND json_valid(events))
  ),
  created_at INTEGER NOT NULL DEFAULT (unixepoch() * 1000),
  PRIMARY KEY (ring_id, position)
) WITHOUT ROWID;

-- Cover the two independent lookup paths, calendar queries and exact
-- packet replay detection across dates, offsets or changed batch sizes.
CREATE INDEX IF NOT EXISTS idx_ring_packs_day ON ring_packs(ring_id,day_key);
CREATE INDEX IF NOT EXISTS idx_ring_packs_hour ON ring_packs(ring_id,tick_hour);

-- A small rollup for the calendar and calibration, committed together with
-- the append. It is independent of the pre-upgrade event_days index.
CREATE TABLE IF NOT EXISTS ring_pack_days (
  ring_id TEXT NOT NULL,
  day_key TEXT NOT NULL,
  event_count INTEGER NOT NULL,
  sleep TEXT NOT NULL,
  PRIMARY KEY (ring_id,day_key)
) WITHOUT ROWID;
