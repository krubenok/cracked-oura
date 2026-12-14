-- Persist exact hardware ring boot epoch (ms) so cross-midnight events land on the right day_key
ALTER TABLE ring_status ADD COLUMN ring_boot_ms INTEGER;

-- Agent & user write-back annotations (workouts, sauna, cold plunge, late meal, caffeine, etc.)
CREATE TABLE IF NOT EXISTS user_tags (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  day_key TEXT NOT NULL,
  event_time_ms INTEGER NOT NULL,
  label TEXT NOT NULL,
  category TEXT NOT NULL DEFAULT 'general',
  notes TEXT,
  source TEXT NOT NULL DEFAULT 'mcp',
  created_at INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_user_tags_day ON user_tags(day_key, event_time_ms);
CREATE INDEX IF NOT EXISTS idx_user_tags_category ON user_tags(category, day_key);
