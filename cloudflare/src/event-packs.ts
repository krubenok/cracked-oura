import type { RawEventRow } from './decoder';

export type Packet = [tag: string, tick: number, ms: number, hex: string];
export type Page = { events: string; clock_ms: number | null; packet_count: number | null };
export type Head = { legacy_total: number; legacy_max: number; packed_total: number; packed_max: number };

// One lookup per log for the next ring sync, independent of history size.
export async function head(db: D1Database, ringId: string): Promise<Head> {
  const result = await db
    .prepare(
      'SELECT COALESCE(l.total,0) AS legacy_total, COALESCE(l.max_ts,0) AS legacy_max, ' +
        'COALESCE(p.position+p.packet_count,0) AS packed_total, COALESCE(p.max_tick,0) AS packed_max ' +
        'FROM (SELECT 1) LEFT JOIN event_totals l ON l.ring_id=? ' +
        'LEFT JOIN (SELECT position,packet_count,max_tick FROM ring_packs WHERE ring_id=? ORDER BY position DESC LIMIT 1) p ON 1'
    )
    .bind(ringId, ringId)
    .first<Head>();
  if (!result) throw new Error('Missing ring history cursor');
  return result;
}

export function totalsFromHead(cursor: Head) {
  return { total: cursor.legacy_total + cursor.packed_total, max_ts: Math.max(cursor.legacy_max, cursor.packed_max) };
}

const hour = (tick: number) => Math.floor(tick / 36000);
const identity = (tag: string, tick: number, hex: string) => tag + ':' + tick + ':' + hex;

// A standard on-wire frame starts with the tag, byte length excluding
// the first two bytes, and a little-endian uint32 tick. The caller has
// already validated even-length hex. Read the tick as unsigned.
function tickAt(hex: string, offset = 0) {
  const n = parseInt(hex.slice(offset + 4, offset + 12), 16);
  return ((n >>> 24) | ((n >>> 8) & 0xff00) | ((n & 0xff00) << 8) | (n << 24)) >>> 0;
}

function matchesFrame(row: RawEventRow, clock: number) {
  const { hex, tag, ring_ts, event_time_ms } = row;
  return (
    hex.length >= 12 &&
    hex.length === 4 + 2 * parseInt(hex.slice(2, 4), 16) &&
    tag === '0x' + hex.slice(0, 2) &&
    ring_ts > 0 &&
    ring_ts === tickAt(hex) &&
    event_time_ms === clock + ring_ts * 100
  );
}

// Let SQLite turn the concatenated frames into a BLOB for storage and
// return hex to the Worker. Never send a JSON array of individual bytes.
// A NULL clock marks explicit [tag,tick,ms,hex] tuples, as in event_pages.
const pageColumns =
  'CASE WHEN clock_ms IS NULL THEN events ELSE lower(hex(events)) END AS events,clock_ms,packet_count';

export function unpack({ events, clock_ms, packet_count }: Page): Packet[] {
  if (clock_ms === null) return JSON.parse(events);
  const result: Packet[] = [];
  for (let i = 0; i < events.length;) {
    const size = 4 + 2 * parseInt(events.slice(i + 2, i + 4), 16);
    if (!(size >= 12 && i + size <= events.length)) throw new Error('Invalid ring block length');
    const tick = tickAt(events, i);
    const hex = events.slice(i, i + size);
    result.push(['0x' + hex.slice(0, 2), tick, clock_ms + tick * 100, hex]);
    i += size;
  }
  if (result.length !== packet_count) throw new Error('Incomplete ring block');
  return result;
}

// Search only the affected hardware hours. The hour is independent of the
// upload day and time zone. Full identity includes the original packet bytes.
export async function unseen(db: D1Database, ringId: string, cursor: Head, rows: RawEventRow[]) {
  const candidates = new Map<string, RawEventRow>();
  const legacy: [string, number, string][] = [];
  const hours = new Set<number>();
  for (const row of rows) {
    const key = identity(row.tag, row.ring_ts, row.hex);
    if (candidates.has(key)) continue;
    candidates.set(key, row);
    if (cursor.legacy_total && row.ring_ts <= cursor.legacy_max) legacy.push([row.tag, row.ring_ts, row.hex]);
    if (cursor.packed_total && row.ring_ts <= cursor.packed_max) hours.add(hour(row.ring_ts));
  }
  if (legacy.length) {
    // Equality on all four columns uses the existing UNIQUE index. New
    // ticks beyond the legacy maximum never issue this query.
    const { results } = await db
      .prepare(
        'SELECT j.key AS i FROM json_each(?) AS j WHERE EXISTS (' +
          "SELECT 1 FROM ring_events WHERE ring_id=? AND tag=json_extract(j.value,'$[0]') " +
          "AND ring_ts=json_extract(j.value,'$[1]') AND hex=json_extract(j.value,'$[2]'))"
      )
      .bind(JSON.stringify(legacy), ringId)
      .all<{ i: number }>();
    for (const { i } of results) candidates.delete(identity(...legacy[i]));
  }
  if (hours.size && candidates.size) {
    // Drive one indexed seek per distinct hour. With IN (SELECT ...),
    // SQLite sometimes scans every block for the ring on each retry.
    const keys = [...hours];
    for (let start = 0; start < keys.length && candidates.size; start += 16) {
      const { results } = await db
        .prepare(
          'SELECT ' +
            pageColumns +
            ' FROM json_each(?) AS h CROSS JOIN ring_packs p INDEXED BY idx_ring_packs_hour ' +
            'WHERE p.ring_id=? AND p.tick_hour=h.value'
        )
        .bind(JSON.stringify(keys.slice(start, start + 16)), ringId)
        .all<Page>();
      for (const page of results) {
        for (const [tag, tick, , hex] of unpack(page)) candidates.delete(identity(tag, tick, hex));
      }
    }
  }
  return [...candidates.values()];
}

// One bound JSON value per statement keeps D1's parameter count fixed even
// when a catch-up spans many hours. Commit both statements and the status
// update via D1 batch. A competing position aborts the whole transaction.
export function appendStatements(db: D1Database, ringId: string, cursor: Head, rows: RawEventRow[], clock: number) {
  const groups = new Map<string, RawEventRow[]>();
  const days = new Map<string, { n: number; sleep: [string, number, string][] }>();
  for (const row of rows) {
    const key = row.day_key + ':' + hour(row.ring_ts);
    if (!groups.has(key)) groups.set(key, []);
    groups.get(key)!.push(row);
    let day = days.get(row.day_key);
    if (!day) {
      day = { n: 0, sleep: [] };
      days.set(row.day_key, day);
    }
    day.n++;
    if (row.tag === '0x5d' || row.tag === '0x6a') day.sleep.push([row.tag, row.event_time_ms, row.hex]);
  }
  let position = cursor.packed_total;
  let maxTick = cursor.packed_max;
  const packs = [];
  for (const group of groups.values()) {
    let first = Infinity,
      last = -Infinity;
    for (const row of group) {
      first = Math.min(first, row.event_time_ms);
      last = Math.max(last, row.event_time_ms);
      maxTick = Math.max(maxTick, row.ring_ts);
    }
    // Zero ticks, independently supplied metadata or unusual lengths
    // must round-trip exactly. Fall back for just the affected block.
    const standard = group.every(row => matchesFrame(row, clock));
    const data = standard
      ? group.map(row => row.hex).join('')
      : group.map(row => [row.tag, row.ring_ts, row.event_time_ms, row.hex]);
    packs.push({
      position,
      day: group[0].day_key,
      hour: hour(group[0].ring_ts),
      first,
      last,
      count: group.length,
      maxTick,
      clock: standard ? clock : null,
      data,
    });
    position += group.length;
  }
  const daily = Array.from(days, ([key, d]) => [key, d.n, d.sleep]);
  const append = db
    .prepare(
      `
    INSERT INTO ring_packs (ring_id, position, day_key, tick_hour, clock_ms, first_ms, last_ms, packet_count, max_tick, events)
    SELECT ?, value->>'position', value->>'day', value->>'hour', value->>'clock',
           value->>'first', value->>'last', value->>'count', value->>'maxTick',
           CASE WHEN value->>'clock' IS NULL THEN value->'data' ELSE unhex(value->>'data') END
    FROM json_each(?)
  `
    )
    .bind(ringId, JSON.stringify(packs));
  const rollup = db
    .prepare(
      `
    INSERT INTO ring_pack_days (ring_id, day_key, event_count, sleep)
    SELECT ?, value->>0, value->>1, value->2 FROM json_each(?) WHERE true
    ON CONFLICT(ring_id,day_key) DO UPDATE SET
      event_count = event_count + excluded.event_count,
      sleep = CASE WHEN excluded.sleep = '[]' THEN sleep WHEN sleep = '[]' THEN excluded.sleep
              ELSE substr(sleep,1,length(sleep)-1) || ',' || substr(excluded.sleep,2) END
  `
    )
    .bind(ringId, JSON.stringify(daily));
  return [append, rollup];
}

export function pages(
  db: D1Database,
  ringId: string,
  lo: string,
  hi: string,
  from: number,
  to = Number.MAX_SAFE_INTEGER,
  boot: number | null = null
) {
  return db
    .prepare(
      'SELECT events,NULL AS clock_ms,NULL AS packet_count FROM event_pages WHERE ring_id=? AND day_key BETWEEN ? AND ? AND last_ms >= ? ' +
        'UNION ALL SELECT ' +
        pageColumns +
        ' FROM ring_packs WHERE ring_id=? AND day_key BETWEEN ? AND ? AND last_ms>=? ' +
        // A later sync can move the boot estimate back across midnight.
        'AND (clock_ms IS NULL OR first_ms+COALESCE(?-clock_ms,0)<?)'
    )
    .bind(ringId, lo, hi, from, ringId, lo, hi, from, boot, to)
    .all<Page>();
}
