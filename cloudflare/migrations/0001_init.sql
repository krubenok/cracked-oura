-- Initial Cloudflare D1 schema for Cracked Oura Ring 4

CREATE TABLE IF NOT EXISTS ring_events (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  ring_id TEXT NOT NULL DEFAULT '0x59',
  tag TEXT NOT NULL,
  ring_ts INTEGER NOT NULL,
  event_time_ms INTEGER NOT NULL,
  day_key TEXT NOT NULL,
  hex TEXT NOT NULL,
  created_at INTEGER NOT NULL DEFAULT (unixepoch() * 1000),
  UNIQUE(ring_id, tag, ring_ts, hex)
);

CREATE INDEX IF NOT EXISTS idx_ring_events_day ON ring_events(ring_id, day_key, ring_ts);
CREATE INDEX IF NOT EXISTS idx_ring_events_ring_ts ON ring_events(ring_id, ring_ts);

CREATE TABLE IF NOT EXISTS ring_status (
  ring_id TEXT PRIMARY KEY,
  name TEXT NOT NULL DEFAULT 'Oura Ring 4',
  firmware TEXT NOT NULL DEFAULT '2.7.0',
  api_version TEXT NOT NULL DEFAULT '2.0.0',
  bootloader TEXT NOT NULL DEFAULT '1.0.1',
  bt_stack TEXT NOT NULL DEFAULT '5.0.15',
  mac TEXT NOT NULL DEFAULT '00:00:00:00:00:00',
  battery_level INTEGER,
  charge_state INTEGER,
  on_charger INTEGER NOT NULL DEFAULT 0,
  fully_charged INTEGER NOT NULL DEFAULT 0,
  rssi INTEGER,
  last_sync_at INTEGER,
  updated_at INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS user_profile (
  id INTEGER PRIMARY KEY CHECK (id = 1),
  weight_lbs REAL NOT NULL DEFAULT 195,
  height_feet INTEGER NOT NULL DEFAULT 6,
  height_inches INTEGER NOT NULL DEFAULT 1,
  updated_at INTEGER NOT NULL DEFAULT (unixepoch() * 1000)
);

INSERT OR IGNORE INTO user_profile (id, weight_lbs, height_feet, height_inches)
VALUES (1, 195, 6, 1);
