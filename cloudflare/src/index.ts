import { dateCounts, dayEvents, ensureEventIndex, totals } from './event-index';
import { verifyAccess } from './access';
import { priorSleepNights } from './sleep-baseline';
import { decodeDaySummary, getActivityMeta, type ActivityRow, type UserProfile } from './decoder';
import { handleMcpRequest } from './mcp';
import {
  checkApiReadAuth,
  checkBearerToken,
  clearSessionCookie,
  createSessionCookie,
  hasValidSession,
  renderLoginPage,
  timingSafeStringEqual,
} from './auth';

interface IngestEvent {
  tag: string;
  ringTs: number;
  eventTimeMs: number;
  dayKey: string;
  hex: string;
}

interface IngestBody {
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

function jsonResponse(data: unknown, status = 200): Response {
  return new Response(JSON.stringify(data), {
    status,
    headers: {
      'Content-Type': 'application/json; charset=utf-8',
      'Cache-Control': 'private, no-store',
      'Access-Control-Allow-Origin': '*',
      'Access-Control-Allow-Headers': 'Content-Type, Authorization',
      'Access-Control-Allow-Methods': 'GET, POST, PUT, DELETE, OPTIONS',
    },
  });
}

function utcOrOffsetDate(tzOffsetMin: number, epochMs = Date.now()): string {
  const d = new Date(epochMs - tzOffsetMin * 60000);
  const y = d.getUTCFullYear();
  const m = String(d.getUTCMonth() + 1).padStart(2, '0');
  const day = String(d.getUTCDate()).padStart(2, '0');
  return `${y}-${m}-${day}`;
}

function prevDateKey(dateStr: string): string {
  const [y, m, d] = dateStr.split('-').map(Number);
  const dt = new Date(Date.UTC(y, m - 1, d - 1));
  return `${dt.getUTCFullYear()}-${String(dt.getUTCMonth() + 1).padStart(2, '0')}-${String(dt.getUTCDate()).padStart(2, '0')}`;
}

function normalizeProfile(row: { weight_lbs: number; height_feet: number; height_inches: number } | null): UserProfile {
  const weightLbs = Number(row?.weight_lbs ?? 195);
  const heightFeet = Number(row?.height_feet ?? 6);
  const heightInches = Number(row?.height_inches ?? 1);
  const totalInches = heightFeet * 12 + heightInches;
  return {
    weightLbs,
    heightFeet,
    heightInches,
    weightKg: Number((weightLbs * 0.45359237).toFixed(2)),
    heightCm: Number((totalInches * 2.54).toFixed(2)),
  };
}

function checkBearerAuth(req: Request, env: Env): boolean {
  return checkBearerToken(req, env.SYNC_TOKEN);
}

export default {
  async fetch(req: Request, env: Env): Promise<Response> {
    const url = new URL(req.url);

    const access = Boolean(env.ACCESS_HOST || env.ACCESS_ISSUER || env.ACCESS_AUD || env.ACCESS_EMAIL);
    const dashboard = access && url.hostname === env.ACCESS_HOST;
    if ((access || env.REQUIRE_AUTH === 'true') && (!env.SYNC_TOKEN || !env.MCP_TOKEN ||
        (access ? !env.ACCESS_HOST || !env.ACCESS_AUD || !env.ACCESS_EMAIL || !env.ACCESS_ISSUER : !env.DASHBOARD_PASSWORD))) {
      return jsonResponse({ ok: false, error: 'Authentication configuration incomplete' }, 503);
    }

    // The app and MCP retain their own bearer authentication. Access protects
    // the entire browser hostname, including all same-origin API requests.
    if (dashboard) {
      if (!(await verifyAccess(req, env))) return new Response('Forbidden', {status: 403});
      if (req.method !== 'GET' && req.method !== 'HEAD' && req.headers.get('Origin') !== url.origin) {
        return new Response('Forbidden', {status: 403});
      }
      if (url.pathname.startsWith('/auth/') || url.pathname.startsWith('/mcp')) {
        return new Response('Not found', {status: 404});
      }
    } else if (access && !url.pathname.startsWith('/api/') && !['/mcp', '/mcp/'].includes(url.pathname)) {
      if (req.method === 'GET' && ['/', '/index.html'].includes(url.pathname)) {
        return Response.redirect('https://' + env.ACCESS_HOST + '/', 302);
      }
      return new Response('Not found', {status: 404});
    }

    const canRead = () => dashboard || (access ? checkBearerAuth(req, env) : checkApiReadAuth(req, env));

    // MCP Streamable HTTP endpoint (/mcp)
    if (url.pathname === '/mcp' || url.pathname === '/mcp/') {
      return handleMcpRequest(req, env);
    }

    if (req.method === 'OPTIONS') {
      return new Response(null, {
        status: 204,
        headers: {
          'Access-Control-Allow-Origin': '*',
          'Access-Control-Allow-Headers': 'Content-Type, Authorization',
          'Access-Control-Allow-Methods': 'GET, POST, PUT, DELETE, OPTIONS',
        },
      });
    }

    try {
      // POST /auth/login & /auth/logout (only active when DASHBOARD_PASSWORD secret is configured)
      if (req.method === 'POST' && url.pathname === '/auth/login') {
        if (!env.DASHBOARD_PASSWORD) {
          return Response.redirect(new URL('/', url).toString(), 302);
        }
        const form = await req.formData();
        const password = String(form.get('password') || '');
        if (!timingSafeStringEqual(password, env.DASHBOARD_PASSWORD)) {
          return renderLoginPage('Incorrect passphrase. Please try again.');
        }
        const cookie = await createSessionCookie(env, url.protocol === 'https:');
        return new Response(null, {
          status: 302,
          headers: {
            Location: '/',
            'Set-Cookie': cookie,
            'Cache-Control': 'no-store',
          },
        });
      }

      if (req.method === 'POST' && url.pathname === '/auth/logout') {
        return new Response(null, {
          status: 302,
          headers: {
            Location: '/',
            'Set-Cookie': clearSessionCookie(url.protocol === 'https:'),
            'Cache-Control': 'no-store',
          },
        });
      }

      // GET /api/state?date=YYYY-MM-DD&tz=480 (Bearer SYNC_TOKEN or signed dashboard session cookie)
      if (req.method === 'GET' && url.pathname === '/api/state') {
        if (!(await canRead())) {
          return jsonResponse({ ok: false, error: 'Unauthorized' }, 401);
        }
        const tzOffset = Number(url.searchParams.get('tz') ?? 480); // default PST
        const today = utcOrOffsetDate(tzOffset);
        const selectedDate = url.searchParams.get('date') || today;
        const prevDay = prevDateKey(selectedDate);
        const ringId = url.searchParams.get('ringId') || env.RING_ID || '0x59';

        // Only automatic browser polls send this timestamp. A direct
        // refresh always reads the latest profile, activities and tags.
        const since = Number(url.searchParams.get('since'));
        if (dashboard && since > 0 && selectedDate === today) {
          const lastSync = await env.DB.prepare('SELECT last_sync_at FROM ring_status WHERE ring_id = ?')
            .bind(ringId).first<number>('last_sync_at');
          if (lastSync === since) return new Response(null, {status: 204, headers: {'Cache-Control': 'no-store'}});
        }
        await ensureEventIndex(env.DB);
        const [profileRow, statusRow, datesRes, dayEventsRes, prevEveningRes, metaRes, tagsRes, activitiesRes, priorSleepRes] = await Promise.all([
          env.DB.prepare('SELECT weight_lbs, height_feet, height_inches FROM user_profile WHERE id = 1')
            .first<{ weight_lbs: number; height_feet: number; height_inches: number }>(),
          env.DB.prepare('SELECT * FROM ring_status WHERE ring_id = ?')
            .bind(ringId)
            .first<Record<string, unknown>>(),
          dateCounts(env.DB, ringId),
          dayEvents(env.DB, ringId, selectedDate),
          dayEvents(env.DB, ringId, prevDay, Date.parse(selectedDate + 'T00:00:00Z') + (tzOffset - 360) * 60000),
          totals(env.DB, ringId),
          env.DB.prepare('SELECT id, day_key, event_time_ms, label, category, notes, source FROM user_tags WHERE day_key = ? ORDER BY event_time_ms ASC')
            .bind(selectedDate)
            .all<{
              id: number;
              day_key: string;
              event_time_ms: number;
              label: string;
              category: string;
              notes: string | null;
              source: string;
            }>(),
          env.DB.prepare('SELECT id, ring_id, day_key, start_ms, end_ms, activity_type, title, intensity, status, notes, source, created_at, updated_at FROM activities WHERE ring_id = ? AND day_key = ? ORDER BY start_ms ASC')
            .bind(ringId, selectedDate)
            .all<ActivityRow>()
            .catch(() => ({ results: [] as ActivityRow[] })),
          priorSleepNights(env.DB, ringId, selectedDate, tzOffset),
        ]);

        const profile = normalizeProfile(profileRow);
        const availableSet = new Set<string>([today]);
        for (const r of datesRes.results || []) availableSet.add(r.day_key);
        const availableDates = Array.from(availableSet).sort();

        const summary = decodeDaySummary(
          dayEventsRes.results || [],
          profile,
          selectedDate,
          availableDates,
          metaRes?.max_ts || 0,
          metaRes?.total || 0,
          {
            ring5: statusRow?.name === 'Oura Ring 5',
            ringBootMs: (statusRow?.ring_boot_ms as number | null) ?? null,
            prevEveningRows: prevEveningRes.results || [],
            tzOffsetMin: tzOffset,
            activities: activitiesRes.results || [],
            priorSleepNights: priorSleepRes,
          }
        );

        // Historical reports only need a few numbers. Keep full timelines,
        // device identifiers and journal entries out of these responses.
        if (url.searchParams.get('view') === 'report') {
          return jsonResponse({
            date: selectedDate,
            hasData: summary.totalEvents > 0,
            partial: summary.isPartialDay,
            sleep: summary.sleep?.durationMin ?? null,
            hrv: summary.sleep?.avgHrvMs ?? null,
            lowHr: summary.sleep?.lowestHrBpm ?? null,
            breathing: summary.breathAvg,
            breathSource: summary.breathSource,
            steps: summary.totalSteps,
            active: summary.activeKcal,
          });
        }

        const ring = {
          id: ringId,
          name: (statusRow?.name as string) || 'Oura Ring',
          status: statusRow?.last_sync_at ? 'connected' : 'disconnected',
          authenticated: Boolean(statusRow?.last_sync_at),
          syncing: false,
          rssi: (statusRow?.rssi as number | null) ?? null,
          lastSyncAt: (statusRow?.last_sync_at as number | null) ?? null,
          advFlags: {
            onCharger: Boolean(statusRow?.on_charger),
            fullyCharged: Boolean(statusRow?.fully_charged),
          },
          battery: statusRow?.battery_level != null
            ? {
                level: Number(statusRow.battery_level),
                chargeState: Number(statusRow.charge_state ?? 0),
                updatedAt: Number(statusRow.updated_at ?? Date.now()),
              }
            : null,
          version: {
            api: (statusRow?.api_version as string) || 'unknown',
            firmware: (statusRow?.firmware as string) || 'unknown',
            bootloader: (statusRow?.bootloader as string) || 'unknown',
            btStack: (statusRow?.bt_stack as string) || 'unknown',
            mac: (statusRow?.mac as string) || '00:00:00:00:00:00',
          },
        };

        const tags = (tagsRes.results || []).map((t) => ({
          id: t.id,
          dayKey: t.day_key,
          eventTimeMs: t.event_time_ms,
          label: t.label,
          category: t.category,
          notes: t.notes,
          source: t.source,
        }));

        return jsonResponse({
          mode: 'cloudflare',
          today,
          now: Date.now(),
          profile,
          ring,
          summary,
          tags,
        });
      }

      // POST /api/ingest (Bearer protected)
      if (req.method === 'POST' && url.pathname === '/api/ingest') {
        if (!checkBearerAuth(req, env)) {
          return jsonResponse({ ok: false, error: 'Unauthorized' }, 401);
        }

        const body = (await req.json()) as IngestBody;
        const ringId = body.ringId || env.RING_ID || '0x59';
        const tzOffsetMin = typeof body.tzOffsetMin === 'number' ? body.tzOffsetMin : 480;
        const now = Date.now();
        let inserted = 0;

        // Maintain exact hardware ring boot epoch (ms) so cross-midnight events get their true day_key
        const existingStatus = await env.DB.prepare('SELECT ring_boot_ms, on_charger FROM ring_status WHERE ring_id = ?')
          .bind(ringId)
          .first<{ ring_boot_ms: number | null; on_charger: number }>();
        let ringBootMs: number | null =
          existingStatus?.ring_boot_ms != null && existingStatus.ring_boot_ms > 0
            ? Number(existingStatus.ring_boot_ms)
            : null;

        if (Array.isArray(body.events) && body.events.length > 0) {
          for (const e of body.events) {
            if (e.ringTs > 0 && Number.isFinite(e.eventTimeMs) && e.eventTimeMs > 0) {
              const candidate = e.eventTimeMs - e.ringTs * 100;
              // Guard against clock jump if ring ever rebooted (candidate > ringBootMs + 60s -> keep min)
              if (ringBootMs === null || candidate < ringBootMs) {
                ringBootMs = candidate;
              }
            }
          }

          // D1 allows 100 parameters. Share one AUTOINCREMENT sequence
          // update across up to 16 events, including on duplicate retries.
          for (let i = 0; i < body.events.length; i += 80) {
            const slice = body.events.slice(i, i + 80);
            const batch = [];
            for (let j = 0; j < slice.length; j += 16) {
              const group = slice.slice(j, j + 16);
              const values = group.map(() => '(?, ?, ?, ?, ?, ?)').join(', ');
              const args = group.flatMap(e => {
                const trueMs = ringBootMs !== null && e.ringTs > 0 ? ringBootMs + e.ringTs * 100 : e.eventTimeMs;
                const trueDayKey = ringBootMs !== null && e.ringTs > 0
                  ? utcOrOffsetDate(tzOffsetMin, trueMs)
                  : e.dayKey;
                return [ringId, e.tag, e.ringTs, trueMs, trueDayKey, e.hex.toLowerCase()];
              });
              batch.push(env.DB.prepare(
                `INSERT OR IGNORE INTO ring_events (ring_id, tag, ring_ts, event_time_ms, day_key, hex) VALUES ${values}`
              ).bind(...args));
            }
            const results = await env.DB.batch(batch);
            for (const r of results) {
              inserted += r.meta?.changes || 0;
            }
          }
        }

        if (body.status || ringBootMs !== null) {
          const s = body.status || {};
          await env.DB.prepare(
            `INSERT INTO ring_status (ring_id, name, firmware, api_version, bootloader, bt_stack, mac, battery_level, charge_state, on_charger, fully_charged, rssi, last_sync_at, updated_at, ring_boot_ms)
             VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
             ON CONFLICT(ring_id) DO UPDATE SET
               name = COALESCE(excluded.name, ring_status.name),
               firmware = COALESCE(excluded.firmware, ring_status.firmware),
               api_version = COALESCE(excluded.api_version, ring_status.api_version),
               bootloader = COALESCE(excluded.bootloader, ring_status.bootloader),
               bt_stack = COALESCE(excluded.bt_stack, ring_status.bt_stack),
               mac = COALESCE(excluded.mac, ring_status.mac),
               battery_level = COALESCE(excluded.battery_level, ring_status.battery_level),
               charge_state = COALESCE(excluded.charge_state, ring_status.charge_state),
               on_charger = COALESCE(excluded.on_charger, ring_status.on_charger),
               fully_charged = COALESCE(excluded.fully_charged, ring_status.fully_charged),
               rssi = COALESCE(excluded.rssi, ring_status.rssi),
               last_sync_at = excluded.last_sync_at,
               updated_at = excluded.updated_at,
               ring_boot_ms = COALESCE(excluded.ring_boot_ms, ring_status.ring_boot_ms)`
          )
            .bind(
              ringId,
              s.name ?? 'Oura Ring',
              s.firmware ?? 'unknown',
              s.api ?? 'unknown',
              s.bootloader ?? 'unknown',
              s.btStack ?? 'unknown',
              s.mac ?? '00:00:00:00:00:00',
              s.batteryLevel ?? null,
              s.chargeState ?? null,
              s.onCharger == null ? (existingStatus?.on_charger ?? 0) : Number(s.onCharger),
              s.fullyCharged ? 1 : 0,
              s.rssi ?? null,
              now,
              now,
              ringBootMs
            )
            .run();
        }

        await ensureEventIndex(env.DB);
        const meta = await totals(env.DB, ringId);

        return jsonResponse({
          ok: true,
          inserted,
          totalEvents: meta?.total || 0,
          maxRingTs: meta?.max_ts || 0,
        });
      }

      // GET /api/activities?date=YYYY-MM-DD (list stored activities)
      if (req.method === 'GET' && url.pathname === '/api/activities') {
        if (!(await canRead())) {
          return jsonResponse({ ok: false, error: 'Unauthorized' }, 401);
        }
        const ringId = url.searchParams.get('ringId') || env.RING_ID || '0x59';
        const date = url.searchParams.get('date');
        const rows = date
          ? await env.DB.prepare(
              'SELECT id, ring_id, day_key, start_ms, end_ms, activity_type, title, intensity, status, notes, source, created_at, updated_at FROM activities WHERE ring_id = ? AND day_key = ? ORDER BY start_ms ASC'
            ).bind(ringId, date).all<ActivityRow>()
          : await env.DB.prepare(
              'SELECT id, ring_id, day_key, start_ms, end_ms, activity_type, title, intensity, status, notes, source, created_at, updated_at FROM activities WHERE ring_id = ? ORDER BY start_ms DESC LIMIT 100'
            ).bind(ringId).all<ActivityRow>();
        return jsonResponse({ ok: true, activities: rows.results || [] });
      }

      // POST /api/activities (create confirmed or dismissed activity)
      if (req.method === 'POST' && url.pathname === '/api/activities') {
        if (!(await canRead())) {
          return jsonResponse({ ok: false, error: 'Unauthorized' }, 401);
        }
        const body = (await req.json()) as {
          ringId?: string;
          dayKey?: string;
          startMs?: number;
          endMs?: number;
          activityType?: string;
          title?: string;
          intensity?: string;
          status?: string;
          notes?: string | null;
          source?: string;
          tzOffsetMin?: number;
        };
        const ringId = body.ringId || env.RING_ID || '0x59';
        const startMs = Math.round(Number(body.startMs));
        const endMs = Math.round(Number(body.endMs));
        if (!Number.isFinite(startMs) || !Number.isFinite(endMs) || endMs <= startMs) {
          return jsonResponse({ ok: false, error: 'Valid startMs and endMs (endMs > startMs) are required' }, 400);
        }
        const tzOffset = typeof body.tzOffsetMin === 'number' ? body.tzOffsetMin : 480;
        const dayKey = body.dayKey || utcOrOffsetDate(tzOffset, startMs);
        const meta = getActivityMeta(body.activityType || 'other');
        const title = (body.title || meta.label).trim().slice(0, 80) || meta.label;
        const intensity = ['easy', 'moderate', 'hard', 'all_out'].includes(body.intensity || '')
          ? (body.intensity as string)
          : 'moderate';
        const status = body.status === 'dismissed' ? 'dismissed' : 'confirmed';
        const notes = body.notes ? String(body.notes).trim().slice(0, 500) : null;
        const source = body.source || 'web';
        const now = Date.now();

        const res = await env.DB.prepare(
          `INSERT INTO activities (ring_id, day_key, start_ms, end_ms, activity_type, title, intensity, status, notes, source, created_at, updated_at)
           VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`
        )
          .bind(ringId, dayKey, startMs, endMs, meta.type, title, intensity, status, notes, source, now, now)
          .run();

        const id = Number(res.meta?.last_row_id || 0);
        return jsonResponse({
          ok: true,
          activity: { id, ringId, dayKey, startMs, endMs, activityType: meta.type, title, intensity, status, notes, source },
        }, 201);
      }

      // PUT /api/activities/:id (update activity)
      if (req.method === 'PUT' && url.pathname.startsWith('/api/activities/')) {
        if (!(await canRead())) {
          return jsonResponse({ ok: false, error: 'Unauthorized' }, 401);
        }
        const id = Number(url.pathname.slice('/api/activities/'.length));
        if (!Number.isFinite(id) || id <= 0) {
          return jsonResponse({ ok: false, error: 'Invalid activity id' }, 400);
        }
        const existing = await env.DB.prepare('SELECT * FROM activities WHERE id = ?').bind(id).first<ActivityRow>();
        if (!existing) {
          return jsonResponse({ ok: false, error: 'Activity not found' }, 404);
        }
        const body = (await req.json()) as {
          dayKey?: string;
          startMs?: number;
          endMs?: number;
          activityType?: string;
          title?: string;
          intensity?: string;
          status?: string;
          notes?: string | null;
        };
        const startMs = body.startMs != null ? Math.round(Number(body.startMs)) : existing.start_ms;
        const endMs = body.endMs != null ? Math.round(Number(body.endMs)) : existing.end_ms;
        if (!Number.isFinite(startMs) || !Number.isFinite(endMs) || endMs <= startMs) {
          return jsonResponse({ ok: false, error: 'endMs must be greater than startMs' }, 400);
        }
        const meta = getActivityMeta(body.activityType ?? existing.activity_type);
        const title = body.title != null ? (String(body.title).trim().slice(0, 80) || meta.label) : existing.title;
        const intensity = body.intensity && ['easy', 'moderate', 'hard', 'all_out'].includes(body.intensity)
          ? body.intensity
          : existing.intensity;
        const status = body.status === 'dismissed' ? 'dismissed' : (body.status === 'confirmed' ? 'confirmed' : existing.status);
        const notes = body.notes !== undefined ? (body.notes ? String(body.notes).trim().slice(0, 500) : null) : existing.notes;
        const dayKey = body.dayKey || existing.day_key;
        const now = Date.now();

        await env.DB.prepare(
          `UPDATE activities
           SET day_key = ?, start_ms = ?, end_ms = ?, activity_type = ?, title = ?, intensity = ?, status = ?, notes = ?, updated_at = ?
           WHERE id = ?`
        )
          .bind(dayKey, startMs, endMs, meta.type, title, intensity, status, notes, now, id)
          .run();

        return jsonResponse({
          ok: true,
          activity: { id, dayKey, startMs, endMs, activityType: meta.type, title, intensity, status, notes, source: existing.source },
        });
      }

      // DELETE /api/activities/:id
      if (req.method === 'DELETE' && url.pathname.startsWith('/api/activities/')) {
        if (!(await canRead())) {
          return jsonResponse({ ok: false, error: 'Unauthorized' }, 401);
        }
        const id = Number(url.pathname.slice('/api/activities/'.length));
        if (!Number.isFinite(id) || id <= 0) {
          return jsonResponse({ ok: false, error: 'Invalid activity id' }, 400);
        }
        await env.DB.prepare('DELETE FROM activities WHERE id = ?').bind(id).run();
        return jsonResponse({ ok: true, deletedId: id });
      }

      // POST /api/profile
      if (req.method === 'POST' && url.pathname === '/api/profile') {
        if (!checkBearerAuth(req, env)) {
          return jsonResponse({ ok: false, error: 'Unauthorized' }, 401);
        }
        const body = (await req.json()) as { weightLbs?: number; heightFeet?: number; heightInches?: number };
        const weightLbs = Math.max(60, Math.min(450, Number(body.weightLbs ?? 195)));
        const heightFeet = Math.max(3, Math.min(8, Number(body.heightFeet ?? 6)));
        const heightInches = Math.max(0, Math.min(11, Number(body.heightInches ?? 1)));
        await env.DB.prepare(
          'INSERT INTO user_profile (id, weight_lbs, height_feet, height_inches, updated_at) VALUES (1, ?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET weight_lbs = excluded.weight_lbs, height_feet = excluded.height_feet, height_inches = excluded.height_inches, updated_at = excluded.updated_at'
        )
          .bind(weightLbs, heightFeet, heightInches, Date.now())
          .run();
        return jsonResponse({ ok: true, profile: normalizeProfile({ weight_lbs: weightLbs, height_feet: heightFeet, height_inches: heightInches }) });
      }

      // Health check
      if (req.method === 'GET' && url.pathname === '/api/health') {
        return jsonResponse({ ok: true, service: 'cracked-oura-cloudflare', now: Date.now() });
      }

      if (access) {
        if (!dashboard || url.pathname.startsWith('/api/')) return new Response('Not found', {status: 404});
        const asset = await env.ASSETS.fetch(req);
        const response = new Response(asset.body, asset);
        response.headers.set('Cache-Control', 'private, no-store');
        response.headers.set('Content-Security-Policy', "frame-ancestors 'none'");
        return response;
      }

      // Serve static dashboard assets (gated by DASHBOARD_PASSWORD if configured)
      if (env.DASHBOARD_PASSWORD && !(await hasValidSession(req, env))) {
        return renderLoginPage();
      }
      return env.ASSETS.fetch(req);
    } catch (err) {
      const msg = err instanceof Error ? err.message : 'Internal error';
      if (/exceeded D1.*daily row (read|write) limit/i.test(msg)) {
        const resetAt = (Math.floor(Date.now() / 86400000) + 1) * 86400000;
        const response = jsonResponse({ ok: false, error: 'D1_DAILY_LIMIT', resetAt }, 503);
        response.headers.set('Retry-After', new Date(resetAt).toUTCString());
        return response;
      }
      return jsonResponse({ ok: false, error: msg }, 500);
    }
  },
} satisfies ExportedHandler<Env>;
