import type { RawEventRow } from './decoder';
import { ensureEventIndex, totals } from './event-index';
import { appendStatements, head, unseen } from './event-packs';
import { validDay } from './journal';

interface IngestEvent {
  tag: string;
  ringTs: number;
  eventTimeMs: number;
  dayKey: string;
  hex: string;
}

export interface IngestBody {
  ringId?: string;
  tzOffsetMin?: number;
  events?: IngestEvent[];
  status?: {
    name?: string;
    firmware?: string;
    api?: string;
    bootloader?: string;
    btStack?: string;
    mac?: string;
    batteryLevel?: number;
    chargeState?: number;
    onCharger?: boolean;
    fullyCharged?: boolean;
    rssi?: number;
  };
}

type Status = Record<string, string | number | null>;

function statusWrite(
  db: D1Database,
  ringId: string,
  old: Status | null,
  patch: IngestBody['status'],
  boot: number | null,
  added: boolean,
  heartbeat: boolean
) {
  const now = Date.now();
  const field = (key: string, value: string | number | undefined, fallback: string | number | null = null) =>
    value ?? old?.[key] ?? fallback;
  const values = {
    name: field('name', patch?.name, 'Oura Ring'),
    firmware: field('firmware', patch?.firmware, 'unknown'),
    api_version: field('api_version', patch?.api, 'unknown'),
    bootloader: field('bootloader', patch?.bootloader, 'unknown'),
    bt_stack: field('bt_stack', patch?.btStack, 'unknown'),
    mac: field('mac', patch?.mac, '00:00:00:00:00:00'),
    battery_level: field('battery_level', patch?.batteryLevel),
    charge_state: field('charge_state', patch?.chargeState),
    on_charger: field('on_charger', patch?.onCharger == null ? undefined : Number(patch.onCharger), 0),
    fully_charged: field('fully_charged', patch?.fullyCharged == null ? undefined : Number(patch.fullyCharged), 0),
    rssi: field('rssi', patch?.rssi),
    ring_boot_ms: boot,
  };
  // Repeated delivery of an acknowledged page is not a new ring sync.
  // Standalone heartbeats still update freshness, at most once a minute
  // when nothing else has changed.
  const changed = Object.entries(values).some(([key, value]) => value !== old?.[key]);
  if (!added && !changed && !(heartbeat && now - Number(old?.last_sync_at ?? 0) >= 60000)) return null;
  if (!added && !patch) return null;
  const fields = Object.keys(values);
  const updates = fields.filter(k => k !== 'ring_boot_ms').map(k => k + '=excluded.' + k);
  const stamp = Math.max(now, Number(old?.last_sync_at ?? 0) + 1);
  return db
    .prepare(
      'INSERT INTO ring_status(ring_id,' +
        fields.join(',') +
        ',last_sync_at,updated_at) VALUES (?,' +
        fields.map(() => '?').join(',') +
        ',?,?) ON CONFLICT(ring_id) DO UPDATE SET ' +
        updates.join(',') +
        ', ' +
        'last_sync_at=MAX(COALESCE(ring_status.last_sync_at,0),excluded.last_sync_at), updated_at=excluded.updated_at, ' +
        'ring_boot_ms=CASE WHEN ring_status.ring_boot_ms IS NULL THEN excluded.ring_boot_ms ' +
        'WHEN excluded.ring_boot_ms IS NULL THEN ring_status.ring_boot_ms ELSE MIN(ring_status.ring_boot_ms,excluded.ring_boot_ms) END'
    )
    .bind(ringId, ...Object.values(values), stamp, now);
}

export async function ingest(db: D1Database, body: IngestBody, defaultRing: string) {
  const ringId = body.ringId ?? defaultRing;
  const offset = body.tzOffsetMin ?? 480;
  const events = body.events ?? [];
  if (
    !Number.isInteger(offset) ||
    Math.abs(offset) > 840 ||
    events.some(
      e =>
        !e ||
        typeof e.tag !== 'string' ||
        !e.tag.length ||
        !Number.isSafeInteger(e.ringTs) ||
        e.ringTs < 0 ||
        e.ringTs > 0xffffffff ||
        !Number.isSafeInteger(e.eventTimeMs) ||
        e.eventTimeMs <= 0 ||
        e.eventTimeMs >= Date.UTC(10000, 0, 1) - 86400000 ||
        typeof e.hex !== 'string' ||
        !e.hex.length ||
        e.hex.length % 2 !== 0 ||
        !/^[a-f0-9]+$/i.test(e.hex) ||
        (e.ringTs === 0 && !validDay(e.dayKey))
    )
  ) {
    return { ok: false, error: 'Invalid packet or time zone' };
  }
  await ensureEventIndex(db);
  let inserted = 0;
  // Bound query and row sizes, including older bridge versions. Each
  // transaction is independently replayable after an interrupted upload.
  for (let start = 0; start < Math.max(1, events.length); start += 320) {
    const batch: RawEventRow[] = events.slice(start, start + 320).map(e => ({
      tag: e.tag,
      ring_ts: e.ringTs,
      event_time_ms: e.eventTimeMs,
      day_key: e.dayKey,
      hex: e.hex.toLowerCase(),
    }));
    for (let attempt = 0; ; attempt++) {
      const [cursor, old] = await Promise.all([
        head(db, ringId),
        db.prepare('SELECT * FROM ring_status WHERE ring_id=?').bind(ringId).first<Status>(),
      ]);
      const fresh = await unseen(db, ringId, cursor, batch);
      let boot = old?.ring_boot_ms == null ? null : Number(old.ring_boot_ms);
      for (const row of fresh) {
        if (row.ring_ts <= 0) continue;
        const candidate = row.event_time_ms - row.ring_ts * 100;
        if (boot === null || candidate < boot) boot = candidate;
      }
      const timed = fresh.map(row => {
        if (row.ring_ts === 0 || boot === null) return row;
        const ms = boot + row.ring_ts * 100;
        return { ...row, event_time_ms: ms, day_key: new Date(ms - offset * 60000).toISOString().slice(0, 10) };
      });
      const statements = timed.length ? appendStatements(db, ringId, cursor, timed, boot ?? 0) : [];
      const status = statusWrite(db, ringId, old, body.status, boot, timed.length > 0, !events.length);
      if (status) statements.push(status);
      if (!statements.length) break;
      try {
        await db.batch(statements);
        inserted += timed.length;
        break;
      } catch (err) {
        // A different writer advanced this ring between our lookup and
        // append. D1 rolled back the batch. Re-read before merging.
        if (
          attempt >= 4 ||
          !(
            err instanceof Error &&
            err.message.includes('UNIQUE constraint failed: ring_packs.ring_id, ring_packs.position')
          )
        )
          throw err;
      }
    }
  }
  const meta = await totals(db, ringId);
  return { ok: true, inserted, totalEvents: meta.total, maxRingTs: meta.max_ts };
}
