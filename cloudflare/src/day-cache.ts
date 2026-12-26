import { pages, unpack, type Page } from './event-packs';
import { decodeDaySummary, type ActivityRow, type RawEventRow, type UserProfile } from './decoder';
import { sparsePulse } from './mobile';

export type ParsedDay = ReturnType<typeof decodeDaySummary>;
export type DayInput = {
  ringId: string;
  selectedDate: string;
  start: number;
  end: number;
  offset: number;
  profile: UserProfile;
  ring5: boolean;
  ringBootMs: number | null;
  activities: ActivityRow[];
  priorSleepNights: number;
};

const schema =
  'CREATE TABLE IF NOT EXISTS decoded_days (' +
  'ring_id TEXT NOT NULL, day_key TEXT NOT NULL, revision TEXT NOT NULL, ' +
  'summary TEXT NOT NULL, pulses TEXT NOT NULL, PRIMARY KEY(ring_id,day_key)) WITHOUT ROWID';

export function bounds(start: number, end: number) {
  // Uploads may have occurred in a different time zone. Cover every
  // plausible original day key, including the preceding sleep window.
  const date = (ts: number) => new Date(ts).toISOString().slice(0, 10);
  return [date(start - 20 * 3600000), date(end - 1 + 14 * 3600000)] as const;
}

function cacheRevision(input: DayInput, counts: { day_key: string; event_count: number }[], now: number) {
  const [lo, hi] = bounds(input.start, input.end);
  const live = now >= input.start && now < input.end;
  // Event rows are append-only. A late insertion in either adjacent day
  // also invalidates sleep, calendar boundaries and exported readings.
  return JSON.stringify([
    1,
    input.start,
    input.end,
    input.ring5,
    input.ringBootMs,
    input.profile,
    Math.min(7, input.priorSleepNights),
    live ? Math.floor(now / 900000) : 0,
    counts.filter(d => d.day_key >= lo && d.day_key <= hi).map(d => [d.day_key, d.event_count]),
    input.activities.map(a => [a.id, a.updated_at]),
  ]);
}

async function readDay(db: D1Database, input: DayInput, revision: string, fullHealth: boolean) {
  try {
    const row = await db
      .prepare(
        'SELECT summary' +
          (fullHealth ? ', pulses' : '') +
          ' FROM decoded_days WHERE ring_id = ? AND day_key = ? AND revision = ?'
      )
      .bind(input.ringId, input.selectedDate, revision)
      .first<{ summary: string; pulses?: string }>();
    if (row) {
      const result = JSON.parse(row.summary) as ParsedDay;
      if (result.health && row.pulses) result.health.pulse = JSON.parse(row.pulses);
      return result;
    }
  } catch (error) {
    if (error instanceof Error && error.message.includes('no such table: decoded_days')) {
      await db.prepare(schema).run();
    } else if (!(error instanceof SyntaxError)) throw error;
  }
  return null;
}

// Keep this cache in private D1. No journal, credentials, Apple Health
// records or shared HTTP cache. Each ring and date has at most one row.
async function writeDay(db: D1Database, input: DayInput, revision: string, day: ParsedDay) {
  if (!day.health || day.totalEvents < 250) return;
  const compact = {
    ...day,
    health: { steps: day.health.steps, pulse: sparsePulse(day.health.pulse, input.start, input.end) },
  };
  const summary = JSON.stringify(compact);
  const pulses = JSON.stringify(day.health.pulse);
  if (summary.length + pulses.length > 1750000) return;
  // Bound only regenerable summaries. Reading an older date can always
  // rebuild it from the original log and blocks. Leave other rings alone.
  const save = db
    .prepare(
      'INSERT INTO decoded_days (ring_id,day_key,revision,summary,pulses) VALUES (?,?,?,?,?) ' +
        'ON CONFLICT (ring_id,day_key) DO UPDATE SET revision=excluded.revision,summary=excluded.summary,pulses=excluded.pulses ' +
        'WHERE decoded_days.revision<>excluded.revision'
    )
    .bind(input.ringId, input.selectedDate, revision, summary, pulses);
  const trim = db
    .prepare(
      'DELETE FROM decoded_days WHERE ring_id=? AND day_key < ' +
        '(SELECT day_key FROM decoded_days WHERE ring_id=? ORDER BY day_key DESC LIMIT 1 OFFSET 34)'
    )
    .bind(input.ringId, input.ringId);
  await db.batch([save, trim]);
}

async function eventWindow(db: D1Database, input: DayInput) {
  const [lo, hi] = bounds(input.start, input.end);
  return (await pages(db, input.ringId, lo, hi, input.start - 6 * 3600000, input.end, input.ringBootMs)).results;
}

function parseDay(input: DayInput, pages: Page[], fullSeries = false) {
  const rows: RawEventRow[] = [];
  const previous: RawEventRow[] = [];
  const from = input.start - 6 * 3600000;
  for (const page of pages) {
    const records = unpack(page);
    for (const [tag, ring_ts, event_time_ms, hex] of records) {
      const time = input.ringBootMs && ring_ts > 0 ? input.ringBootMs + ring_ts * 100 : event_time_ms;
      if (time < from || time >= input.end) continue;
      if (time < input.start && tag !== '0x6a' && tag !== '0x5d' && tag !== '0x60') continue;
      (time < input.start ? previous : rows).push({ tag, ring_ts, event_time_ms, hex, day_key: input.selectedDate });
    }
  }
  rows.sort((a, b) => a.ring_ts - b.ring_ts);
  previous.sort((a, b) => a.ring_ts - b.ring_ts);
  return decodeDaySummary(rows, input.profile, input.selectedDate, [], 0, 0, {
    fullSeries,
    health: !fullSeries,
    timeline: fullSeries ? undefined : { start: input.start, end: input.end },
    dayEnd: input.end,
    ring5: input.ring5,
    ringBootMs: input.ringBootMs,
    prevEveningRows: previous,
    tzOffsetMin: input.offset,
    activities: input.activities,
    priorSleepNights: input.priorSleepNights,
  });
}

// Compact requests from the phone, dashboard, widgets and MCP all use
// the same revision. Detailed MCP timelines need every reading and must
// bypass the bounded arrays in the dashboard cache.
export async function loadDecodedDay(
  db: D1Database,
  input: DayInput,
  counts: { day_key: string; event_count: number }[],
  mode: 'dashboard' | 'health' | 'series' = 'dashboard'
) {
  if (mode === 'series') return parseDay(input, await eventWindow(db, input), true);
  const revision = cacheRevision(input, counts, Date.now());
  const cached = await readDay(db, input, revision, mode === 'health');
  if (cached) {
    // The cache groups all calibrated days in a single revision tier.
    cached.readiness.baselineDaysAvailable = input.priorSleepNights;
    return cached;
  }
  const summary = parseDay(input, await eventWindow(db, input));
  // A failed cache write cannot discard the result or affect the sensor log.
  await writeDay(db, input, revision, summary).catch(() => undefined);
  return summary;
}

export async function dayActivities(db: D1Database, ringId: string, date: string) {
  const { results } = await db.prepare(
    'SELECT id, ring_id, day_key, start_ms, end_ms, activity_type, title, intensity, status, notes, source, created_at, updated_at ' +
    'FROM activities WHERE ring_id = ? AND day_key = ? ORDER BY start_ms ASC'
  ).bind(ringId, date).all<ActivityRow>();
  return results;
}
