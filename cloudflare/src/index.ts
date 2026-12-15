import { decodeDaySummary, type RawEventRow, type UserProfile } from './decoder';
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
      'Cache-Control': 'no-cache',
      'Access-Control-Allow-Origin': '*',
      'Access-Control-Allow-Headers': 'Content-Type, Authorization',
      'Access-Control-Allow-Methods': 'GET, POST, OPTIONS',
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
          'Access-Control-Allow-Methods': 'GET, POST, OPTIONS',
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
        if (!(await checkApiReadAuth(req, env))) {
          return jsonResponse({ ok: false, error: 'Unauthorized' }, 401);
        }
        const tzOffset = Number(url.searchParams.get('tz') ?? 480); // default PST
        const today = utcOrOffsetDate(tzOffset);
        const selectedDate = url.searchParams.get('date') || today;
        const prevDay = prevDateKey(selectedDate);
        const ringId = url.searchParams.get('ringId') || '0x59';

        const [profileRow, statusRow, datesRes, dayEventsRes, prevEveningRes, metaRes, tagsRes] = await Promise.all([
          env.DB.prepare('SELECT weight_lbs, height_feet, height_inches FROM user_profile WHERE id = 1')
            .first<{ weight_lbs: number; height_feet: number; height_inches: number }>(),
          env.DB.prepare('SELECT * FROM ring_status WHERE ring_id = ?')
            .bind(ringId)
            .first<Record<string, unknown>>(),
          env.DB.prepare('SELECT DISTINCT day_key FROM ring_events WHERE ring_id = ? ORDER BY day_key ASC')
            .bind(ringId)
            .all<{ day_key: string }>(),
          env.DB.prepare('SELECT tag, ring_ts, event_time_ms, day_key, hex FROM ring_events WHERE ring_id = ? AND day_key = ? ORDER BY ring_ts ASC')
            .bind(ringId, selectedDate)
            .all<RawEventRow>(),
          env.DB.prepare("SELECT tag, ring_ts, event_time_ms, day_key, hex FROM ring_events WHERE ring_id = ? AND day_key = ? AND tag IN ('0x6a','0x5d') ORDER BY ring_ts ASC")
            .bind(ringId, prevDay)
            .all<RawEventRow>(),
          env.DB.prepare('SELECT COUNT(*) as total, COALESCE(MAX(ring_ts), 0) as max_ts FROM ring_events WHERE ring_id = ?')
            .bind(ringId)
            .first<{ total: number; max_ts: number }>(),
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
            ringBootMs: (statusRow?.ring_boot_ms as number | null) ?? null,
            prevEveningRows: prevEveningRes.results || [],
            tzOffsetMin: tzOffset,
          }
        );

        const ring = {
          id: ringId,
          name: (statusRow?.name as string) || 'Oura Ring 4',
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
            api: (statusRow?.api_version as string) || '2.0.0',
            firmware: (statusRow?.firmware as string) || '2.7.0',
            bootloader: (statusRow?.bootloader as string) || '1.0.1',
            btStack: (statusRow?.bt_stack as string) || '5.0.15',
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
        const ringId = body.ringId || '0x59';
        const tzOffsetMin = typeof body.tzOffsetMin === 'number' ? body.tzOffsetMin : 480;
        const now = Date.now();
        let inserted = 0;

        // Maintain exact hardware ring boot epoch (ms) so cross-midnight events get their true day_key
        const existingStatus = await env.DB.prepare('SELECT ring_boot_ms FROM ring_status WHERE ring_id = ?')
          .bind(ringId)
          .first<{ ring_boot_ms: number | null }>();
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

          // Batch in chunks of 80 statements for D1
          const stmt = env.DB.prepare(
            'INSERT OR IGNORE INTO ring_events (ring_id, tag, ring_ts, event_time_ms, day_key, hex) VALUES (?, ?, ?, ?, ?, ?)'
          );
          for (let i = 0; i < body.events.length; i += 80) {
            const slice = body.events.slice(i, i + 80);
            const batch = slice.map((e) => {
              const trueMs = ringBootMs !== null && e.ringTs > 0 ? ringBootMs + e.ringTs * 100 : e.eventTimeMs;
              const trueDayKey = ringBootMs !== null && e.ringTs > 0
                ? utcOrOffsetDate(tzOffsetMin, trueMs)
                : e.dayKey;
              return stmt.bind(ringId, e.tag, e.ringTs, e.eventTimeMs, trueDayKey, e.hex.toLowerCase());
            });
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
              s.name ?? 'Oura Ring 4',
              s.firmware ?? '2.7.0',
              s.api ?? '2.0.0',
              s.bootloader ?? '1.0.1',
              s.btStack ?? '5.0.15',
              s.mac ?? '00:00:00:00:00:00',
              s.batteryLevel ?? null,
              s.chargeState ?? null,
              s.onCharger ? 1 : 0,
              s.fullyCharged ? 1 : 0,
              s.rssi ?? null,
              now,
              now,
              ringBootMs
            )
            .run();
        }

        const meta = await env.DB.prepare(
          'SELECT COUNT(*) as total, COALESCE(MAX(ring_ts), 0) as max_ts FROM ring_events WHERE ring_id = ?'
        )
          .bind(ringId)
          .first<{ total: number; max_ts: number }>();

        return jsonResponse({
          ok: true,
          inserted,
          totalEvents: meta?.total || 0,
          maxRingTs: meta?.max_ts || 0,
        });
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

      // Serve static dashboard assets (gated by DASHBOARD_PASSWORD if configured)
      if (env.DASHBOARD_PASSWORD && !(await hasValidSession(req, env))) {
        return renderLoginPage();
      }
      return env.ASSETS.fetch(req);
    } catch (err) {
      const msg = err instanceof Error ? err.message : 'Internal error';
      return jsonResponse({ ok: false, error: msg }, 500);
    }
  },
} satisfies ExportedHandler<Env>;
