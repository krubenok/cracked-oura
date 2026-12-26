import { head, totalsFromHead } from './event-packs';

// ring_events is the pre-upgrade append-only log. These derived tables are
// private to D1. They can all be dropped together and rebuilt from the log.
// Keep a per-ring high water mark so late arrivals and duplicate BLE pages
// never depend on the ring clock or the client's chosen calendar day.
const schema = [
  `CREATE TABLE IF NOT EXISTS event_totals (
    ring_id TEXT PRIMARY KEY, through_id INTEGER NOT NULL, total INTEGER NOT NULL, max_ts INTEGER NOT NULL
  ) WITHOUT ROWID`,
  `CREATE TABLE IF NOT EXISTS event_days (
    ring_id TEXT NOT NULL, day_key TEXT NOT NULL, event_count INTEGER NOT NULL, sleep TEXT NOT NULL,
    PRIMARY KEY (ring_id, day_key)
  ) WITHOUT ROWID`,
  `CREATE TABLE IF NOT EXISTS event_pages (
    ring_id TEXT NOT NULL, day_key TEXT NOT NULL, page INTEGER NOT NULL, last_ms INTEGER NOT NULL,
    events TEXT NOT NULL, PRIMARY KEY (ring_id, day_key, page)
  ) WITHOUT ROWID`,
];

// Force an INTEGER PRIMARY KEY range scan. Otherwise SQLite can pick
// the calendar index for GROUP BY and visit every old row on each insert.
const tail = 'FROM ring_events NOT INDEXED WHERE id > (SELECT COALESCE(MAX(through_id), 0) FROM event_totals)';
const update = [
  // One JSON array per group of up to 512 source IDs. Both arrays at an
  // upsert contain at least one value, so splice at the two outer brackets.
  `INSERT INTO event_pages (ring_id, day_key, page, last_ms, events)
   SELECT ring_id, day_key, id / 512, MAX(event_time_ms),
          json_group_array(json_array(tag,ring_ts,event_time_ms,hex))
   ${tail} GROUP BY ring_id, day_key, id / 512
   ON CONFLICT(ring_id,day_key,page) DO UPDATE SET
     last_ms = MAX(last_ms, excluded.last_ms),
     events = substr(events,1,length(events)-1) || ',' || substr(excluded.events,2)`,
  `INSERT INTO event_days (ring_id, day_key, event_count, sleep)
   SELECT ring_id, day_key, COUNT(*),
          json_group_array(json_array(tag,event_time_ms,hex)) FILTER (WHERE tag IN ('0x5d','0x6a'))
   ${tail} GROUP BY ring_id, day_key
   ON CONFLICT(ring_id,day_key) DO UPDATE SET
     event_count = event_count + excluded.event_count,
     sleep = CASE WHEN excluded.sleep = '[]' THEN sleep WHEN sleep = '[]' THEN excluded.sleep
             ELSE substr(sleep,1,length(sleep)-1) || ',' || substr(excluded.sleep,2) END`,
  `INSERT INTO event_totals (ring_id, through_id, total, max_ts)
   SELECT ring_id, MAX(id), COUNT(*), MAX(ring_ts) ${tail} GROUP BY ring_id
   ON CONFLICT(ring_id) DO UPDATE SET through_id = excluded.through_id,
     total = total + excluded.total, max_ts = MAX(max_ts, excluded.max_ts)`,
];

// Bootstrap on the first authenticated use. The three writes are one D1
// transaction. Each statement rechecks the cursor inside that transaction,
// so two requests observing the same old position cannot double-count.
export async function ensureEventIndex(db: D1Database) {
  const check = () => db.prepare(
    'SELECT EXISTS(SELECT 1 FROM ring_events NOT INDEXED WHERE id > (SELECT COALESCE(MAX(through_id),0) FROM event_totals)) AS dirty'
  ).first<number>('dirty');
  let dirty;
  try {
    dirty = await check();
  } catch (err) {
    if (!(err instanceof Error && err.message.includes('no such table: event_totals'))) throw err;
    await db.batch(schema.map(sql => db.prepare(sql)));
    dirty = await check();
  }
  if (dirty) await db.batch(update.map(sql => db.prepare(sql)));
}

export async function totals(db: D1Database, ringId: string) {
  return totalsFromHead(await head(db,ringId));
}

export function dateCounts(db: D1Database, ringId: string, range?: readonly [string,string]) {
  // A widget, trend or report only needs the days used in the cache key.
  const where = ' WHERE ring_id=?' + (range ? ' AND day_key BETWEEN ? AND ?' : '');
  const args = [ringId,...(range ?? [])];
  return db.prepare(
    'SELECT day_key,SUM(event_count) AS event_count FROM (' +
    'SELECT day_key,event_count FROM event_days' + where + ' UNION ALL ' +
    'SELECT day_key,event_count FROM ring_pack_days' + where + ') GROUP BY day_key ORDER BY day_key'
  ).bind(...args,...args).all<{day_key: string; event_count: number}>();
}
