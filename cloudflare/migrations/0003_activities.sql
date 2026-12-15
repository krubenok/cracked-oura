-- Retroactive & auto-detected physical activity tagging
-- Confirmed activities are recognized separately from ambient daily strain and overlaid on timelines.
-- Dismissed auto-detected windows are stored with status='dismissed' so they stop prompting.

CREATE TABLE IF NOT EXISTS activities (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  ring_id TEXT NOT NULL DEFAULT '0x59',
  day_key TEXT NOT NULL,
  start_ms INTEGER NOT NULL,
  end_ms INTEGER NOT NULL,
  activity_type TEXT NOT NULL,
  title TEXT NOT NULL,
  intensity TEXT NOT NULL DEFAULT 'moderate',
  status TEXT NOT NULL DEFAULT 'confirmed',
  notes TEXT,
  source TEXT NOT NULL DEFAULT 'ios',
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_activities_day ON activities(ring_id, day_key, start_ms);
CREATE INDEX IF NOT EXISTS idx_activities_status ON activities(ring_id, status, day_key);
