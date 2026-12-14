import { decodeDaySummary, type RawEventRow, type UserProfile } from './decoder';

const SUPPORTED_PROTOCOL_VERSIONS = ['2025-03-26', '2024-11-05'] as const;
const SERVER_INFO = {
  name: 'cracked-oura-mcp',
  version: '1.0.0',
};

const SERVER_INSTRUCTIONS =
  'Personal biometric and fitness telemetry from Sawyer Billings\' Oura Ring 4 stored in Cloudflare D1. ' +
  'Use get_fitness_context_brief for a single-call coaching snapshot, get_daily_summary for a specific day, ' +
  'get_heart_rate_timeline and get_activity_and_effort for workout/recovery detail, and get_multi_day_trends for longitudinal trends.';

interface JsonRpcRequest {
  jsonrpc: '2.0';
  id?: string | number | null;
  method: string;
  params?: Record<string, unknown>;
}

interface JsonRpcResponse {
  jsonrpc: '2.0';
  id: string | number | null;
  result?: unknown;
  error?: {
    code: number;
    message: string;
    data?: unknown;
  };
}

const MCP_CORS_HEADERS: Record<string, string> = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'Content-Type, Authorization, Accept, Mcp-Session-Id, MCP-Protocol-Version',
  'Access-Control-Allow-Methods': 'GET, POST, DELETE, OPTIONS',
};

function mcpJson(data: unknown, status = 200): Response {
  return new Response(JSON.stringify(data), {
    status,
    headers: {
      'Content-Type': 'application/json; charset=utf-8',
      'Cache-Control': 'no-store',
      ...MCP_CORS_HEADERS,
    },
  });
}

function checkMcpAuth(req: Request, env: Env): boolean {
  const url = new URL(req.url);
  const queryToken = url.searchParams.get('token') || '';
  const authHeader = req.headers.get('Authorization') || '';
  const bearerToken = authHeader.startsWith('Bearer ') ? authHeader.slice(7).trim() : '';
  const provided = bearerToken || queryToken;

  const validTokens = [env.MCP_TOKEN, env.SYNC_TOKEN].filter((t): t is string => Boolean(t && t.length > 0));
  if (validTokens.length === 0) return true;
  return validTokens.includes(provided);
}

function offsetDateString(tzOffsetMin: number, daysAgo = 0): string {
  const d = new Date(Date.now() - tzOffsetMin * 60000 - daysAgo * 86400000);
  const y = d.getUTCFullYear();
  const m = String(d.getUTCMonth() + 1).padStart(2, '0');
  const day = String(d.getUTCDate()).padStart(2, '0');
  return `${y}-${m}-${day}`;
}

function formatLocalTime(ms: number, tzOffsetMin: number): string {
  const d = new Date(ms - tzOffsetMin * 60000);
  const y = d.getUTCFullYear();
  const mo = String(d.getUTCMonth() + 1).padStart(2, '0');
  const da = String(d.getUTCDate()).padStart(2, '0');
  const h = String(d.getUTCHours()).padStart(2, '0');
  const mi = String(d.getUTCMinutes()).padStart(2, '0');
  const s = String(d.getUTCSeconds()).padStart(2, '0');
  return `${y}-${mo}-${da} ${h}:${mi}:${s}`;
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

async function loadRingAndProfile(env: Env, ringId = '0x59') {
  const [profileRow, statusRow, datesRes, metaRes] = await Promise.all([
    env.DB.prepare('SELECT weight_lbs, height_feet, height_inches FROM user_profile WHERE id = 1')
      .first<{ weight_lbs: number; height_feet: number; height_inches: number }>(),
    env.DB.prepare('SELECT * FROM ring_status WHERE ring_id = ?')
      .bind(ringId)
      .first<Record<string, unknown>>(),
    env.DB.prepare('SELECT day_key, COUNT(*) as event_count FROM ring_events WHERE ring_id = ? GROUP BY day_key ORDER BY day_key ASC')
      .bind(ringId)
      .all<{ day_key: string; event_count: number }>(),
    env.DB.prepare('SELECT COUNT(*) as total, COALESCE(MAX(ring_ts), 0) as max_ts FROM ring_events WHERE ring_id = ?')
      .bind(ringId)
      .first<{ total: number; max_ts: number }>(),
  ]);

  const profile = normalizeProfile(profileRow);
  const dates = datesRes.results || [];
  const lastSyncAt = (statusRow?.last_sync_at as number | null) ?? null;

  const ring = {
    id: ringId,
    name: (statusRow?.name as string) || 'Oura Ring 4',
    firmware: (statusRow?.firmware as string) || '2.7.0',
    batteryLevel: statusRow?.battery_level != null ? Number(statusRow.battery_level) : null,
    onCharger: Boolean(statusRow?.on_charger),
    fullyCharged: Boolean(statusRow?.fully_charged),
    lastSyncAt,
    lastSyncAgoMinutes: lastSyncAt ? Math.round((Date.now() - lastSyncAt) / 60000) : null,
  };

  return {
    profile,
    ring,
    dateCounts: dates,
    availableDates: dates.map((d) => d.day_key),
    maxRingTs: metaRes?.max_ts || 0,
    allTimeEvents: metaRes?.total || 0,
  };
}

async function loadDaySummary(env: Env, date: string, ringId = '0x59') {
  const [base, dayEventsRes] = await Promise.all([
    loadRingAndProfile(env, ringId),
    env.DB.prepare(
      'SELECT tag, ring_ts, event_time_ms, day_key, hex FROM ring_events WHERE ring_id = ? AND day_key = ? ORDER BY ring_ts ASC'
    )
      .bind(ringId, date)
      .all<RawEventRow>(),
  ]);

  const summary = decodeDaySummary(
    dayEventsRes.results || [],
    base.profile,
    date,
    base.availableDates,
    base.maxRingTs,
    base.allTimeEvents,
    { fullSeries: true }
  );

  return { ...base, summary };
}

function parseLocalTimeFilter(input: unknown, date: string, tzOffsetMin: number): number | null {
  if (typeof input !== 'string') return null;
  const trimmed = input.trim();
  if (!trimmed) return null;

  // Match HH:MM or HH:MM:SS (interpreted on `date` in tzOffsetMin)
  const hm = /^(\d{1,2}):(\d{2})(?::(\d{2}))?$/.exec(trimmed);
  if (hm) {
    const [y, mo, da] = date.split('-').map(Number);
    const h = Number(hm[1]);
    const mi = Number(hm[2]);
    const s = hm[3] ? Number(hm[3]) : 0;
    return Date.UTC(y, mo - 1, da, h, mi, s) + tzOffsetMin * 60000;
  }

  // Match YYYY-MM-DD HH:MM(:SS) or YYYY-MM-DDTHH:MM(:SS) without explicit timezone
  const dt = /^(\d{4})-(\d{2})-(\d{2})[ T](\d{1,2}):(\d{2})(?::(\d{2}))?$/.exec(trimmed);
  if (dt) {
    return Date.UTC(
      Number(dt[1]),
      Number(dt[2]) - 1,
      Number(dt[3]),
      Number(dt[4]),
      Number(dt[5]),
      dt[6] ? Number(dt[6]) : 0
    ) + tzOffsetMin * 60000;
  }

  // Fallback: full ISO-8601 with timezone (e.g. Z or -08:00)
  const parsed = Date.parse(trimmed);
  return Number.isFinite(parsed) ? parsed : null;
}

function filterByTimeRange<T extends { ts: number }>(
  items: T[],
  startMs: number | null,
  endMs: number | null
): T[] {
  return items.filter((item) => {
    if (startMs !== null && item.ts < startMs) return false;
    if (endMs !== null && item.ts > endMs) return false;
    return true;
  });
}

function paginate<T>(items: T[], offset: number, limit: number) {
  const safeOffset = Math.max(0, Math.floor(offset || 0));
  const safeLimit = Math.max(1, Math.min(1000, Math.floor(limit || 200)));
  const slice = items.slice(safeOffset, safeOffset + safeLimit);
  const nextOffset = safeOffset + slice.length;
  return {
    items: slice,
    pagination: {
      totalMatching: items.length,
      offset: safeOffset,
      limit: safeLimit,
      returned: slice.length,
      hasMore: nextOffset < items.length,
      nextOffset: nextOffset < items.length ? nextOffset : null,
    },
  };
}

function summarizeDayCompact(
  date: string,
  s: ReturnType<typeof decodeDaySummary>,
  tzOffsetMin: number
) {
  return {
    date,
    totalEvents: s.totalEvents,
    heartRate: s.heartRate
      ? {
          latestBpm: s.heartRate.latest,
          restingBpm: s.heartRate.resting,
          avgBpm: s.heartRate.avg,
          minBpm: s.heartRate.min,
          maxBpm: s.heartRate.max,
          beatCount: s.heartRate.beatCount,
        }
      : null,
    hrvRmssdMs: s.hrvRmssd,
    steps: s.totalSteps,
    estimatedDistanceMiles: s.estDistanceMiles,
    activeKcal: s.activeKcal,
    totalKcal: s.totalKcal,
    activeMinutes: Number((s.activeSeconds / 60).toFixed(1)),
    vigorousMinutes: Number((s.highIntensitySeconds / 60).toFixed(1)),
    peakMet: s.peakMet,
    skinTemperature: s.latestTemp
      ? {
          latestF: Number(s.latestTemp.maxF.toFixed(1)),
          latestC: Number(s.latestTemp.maxC.toFixed(2)),
          measuredAt: formatLocalTime(s.latestTemp.ts, tzOffsetMin),
        }
      : null,
    spo2AvgPct: s.spo2Avg,
    respiratoryRateBpm: s.breathAvg,
    sleep: s.sleep,
  };
}

async function loadMultiDayTrends(env: Env, days: number, tzOffsetMin: number, ringId = '0x59') {
  const clampedDays = Math.max(1, Math.min(30, Math.round(days || 7)));
  const base = await loadRingAndProfile(env, ringId);
  const today = offsetDateString(tzOffsetMin, 0);
  const candidateDates = Array.from(new Set([...base.availableDates, today])).sort().slice(-clampedDays);

  const daySummaries = await Promise.all(
    candidateDates.map(async (dayKey) => {
      const res = await env.DB.prepare(
        'SELECT tag, ring_ts, event_time_ms, day_key, hex FROM ring_events WHERE ring_id = ? AND day_key = ? ORDER BY ring_ts ASC'
      )
        .bind(ringId, dayKey)
        .all<RawEventRow>();
      const decoded = decodeDaySummary(
        res.results || [],
        base.profile,
        dayKey,
        base.availableDates,
        base.maxRingTs,
        base.allTimeEvents
      );
      return summarizeDayCompact(dayKey, decoded, tzOffsetMin);
    })
  );

  const activeDays = daySummaries.filter((d) => d.totalEvents > 0);
  const avg = (vals: number[]) =>
    vals.length > 0 ? Number((vals.reduce((a, b) => a + b, 0) / vals.length).toFixed(1)) : null;

  return {
    ring: base.ring,
    profile: base.profile,
    requestedDays: clampedDays,
    daysWithData: activeDays.length,
    averages: {
      steps: avg(activeDays.map((d) => d.steps)),
      activeKcal: avg(activeDays.map((d) => d.activeKcal)),
      totalKcal: avg(activeDays.map((d) => d.totalKcal)),
      restingHrBpm: avg(activeDays.map((d) => d.heartRate?.restingBpm).filter((v): v is number => v != null)),
      hrvRmssdMs: avg(activeDays.map((d) => d.hrvRmssdMs).filter((v): v is number => v != null)),
      activeMinutes: avg(activeDays.map((d) => d.activeMinutes)),
      vigorousMinutes: avg(activeDays.map((d) => d.vigorousMinutes)),
    },
    daily: daySummaries,
  };
}

const MCP_TOOLS = [
  {
    name: 'get_fitness_context_brief',
    description:
      'Get a complete, single-call coaching snapshot of Sawyer\'s current biometric state: athlete profile, ring sync/battery freshness, today\'s heart rate, HRV, steps, active/total calories burned, peak MET effort, skin temperature, sleep (if available), detected high-effort workout bouts today, and multi-day averages. Ideal starting point for fitness, recovery, or nutrition agents.',
    inputSchema: {
      type: 'object',
      properties: {
        days: {
          type: 'integer',
          description: 'Number of recent days to include in trend averages (1-30, default 7).',
          default: 7,
        },
        tz_offset_min: {
          type: 'integer',
          description: 'Timezone offset in minutes west of UTC (default 480 for PST / America/Los_Angeles).',
          default: 480,
        },
      },
    },
  },
  {
    name: 'get_daily_summary',
    description:
      'Get decoded Oura Ring 4 daily biometric summary for today or a specific date (YYYY-MM-DD): heart rate (latest/resting/avg/min/max), HRV (RMSSD), steps, distance, active and total calories burned, active/vigorous minutes, peak MET, skin temperature, SpO2, respiratory rate, and sleep.',
    inputSchema: {
      type: 'object',
      properties: {
        date: {
          type: 'string',
          description: 'Date in YYYY-MM-DD format. Defaults to today in the requested timezone.',
        },
        tz_offset_min: {
          type: 'integer',
          description: 'Timezone offset in minutes west of UTC (default 480 for PST).',
          default: 480,
        },
      },
    },
  },
  {
    name: 'get_heart_rate_timeline',
    description:
      'Get full-day optical PPG heart rate readings (no tail cap) with optional time-range filtering (start_time/end_time), pagination (offset/limit), and optional time-window bucketing (bucket_minutes). Use to inspect specific workouts, sprint peaks, rowing intervals, or recovery.',
    inputSchema: {
      type: 'object',
      properties: {
        date: {
          type: 'string',
          description: 'Date in YYYY-MM-DD format. Defaults to today.',
        },
        start_time: {
          type: 'string',
          description: 'Optional start time filter in local time: "HH:MM", "HH:MM:SS", "YYYY-MM-DD HH:MM", or ISO-8601.',
        },
        end_time: {
          type: 'string',
          description: 'Optional end time filter in local time: "HH:MM", "HH:MM:SS", "YYYY-MM-DD HH:MM", or ISO-8601.',
        },
        bucket_minutes: {
          type: 'integer',
          description: 'Optional aggregation window in minutes (e.g., 1, 5, 10). Omit or 0 for raw readings.',
        },
        offset: {
          type: 'integer',
          description: 'Pagination offset into matching readings (default 0, chronological order).',
          default: 0,
        },
        limit: {
          type: 'integer',
          description: 'Maximum number of readings/buckets to return (1-1000, default 200).',
          default: 200,
        },
        tz_offset_min: {
          type: 'integer',
          description: 'Timezone offset in minutes west of UTC (default 480 for PST).',
          default: 480,
        },
      },
    },
  },
  {
    name: 'get_activity_and_effort',
    description:
      'Get full-day 30-second movement & effort intensity windows (no tail cap), recorded MET levels, and detected high-effort workout intervals. Supports start_time/end_time filtering, min_met filtering, offset/limit pagination, and optional bucket_minutes aggregation.',
    inputSchema: {
      type: 'object',
      properties: {
        date: {
          type: 'string',
          description: 'Date in YYYY-MM-DD format. Defaults to today.',
        },
        start_time: {
          type: 'string',
          description: 'Optional start time filter in local time: "HH:MM", "HH:MM:SS", "YYYY-MM-DD HH:MM", or ISO-8601.',
        },
        end_time: {
          type: 'string',
          description: 'Optional end time filter in local time: "HH:MM", "HH:MM:SS", "YYYY-MM-DD HH:MM", or ISO-8601.',
        },
        min_met: {
          type: 'number',
          description: 'Optional minimum MET filter for motion windows (e.g., 3.0 for moderate+ or 5.0 for vigorous).',
          default: 0,
        },
        bucket_minutes: {
          type: 'integer',
          description: 'Optional aggregation window in minutes (e.g., 1, 5, 10) for motion windows. Omit or 0 for raw 30-second windows.',
        },
        offset: {
          type: 'integer',
          description: 'Pagination offset into matching windows (default 0, chronological order).',
          default: 0,
        },
        limit: {
          type: 'integer',
          description: 'Maximum number of motion windows/buckets to return (1-1000, default 200).',
          default: 200,
        },
        tz_offset_min: {
          type: 'integer',
          description: 'Timezone offset in minutes west of UTC (default 480 for PST).',
          default: 480,
        },
      },
    },
  },
  {
    name: 'get_temperature_trend',
    description:
      'Get full-day skin temperature timeline (°F and °C) with min, max, latest, optional start_time/end_time filtering, and pagination.',
    inputSchema: {
      type: 'object',
      properties: {
        date: {
          type: 'string',
          description: 'Date in YYYY-MM-DD format. Defaults to today.',
        },
        start_time: {
          type: 'string',
          description: 'Optional start time filter in local time: "HH:MM", "HH:MM:SS", "YYYY-MM-DD HH:MM", or ISO-8601.',
        },
        end_time: {
          type: 'string',
          description: 'Optional end time filter in local time: "HH:MM", "HH:MM:SS", "YYYY-MM-DD HH:MM", or ISO-8601.',
        },
        offset: {
          type: 'integer',
          description: 'Pagination offset into matching readings (default 0).',
          default: 0,
        },
        limit: {
          type: 'integer',
          description: 'Maximum number of readings to return (1-1000, default 200).',
          default: 200,
        },
        tz_offset_min: {
          type: 'integer',
          description: 'Timezone offset in minutes west of UTC (default 480 for PST).',
          default: 480,
        },
      },
    },
  },
  {
    name: 'get_multi_day_trends',
    description:
      'Get day-by-day biometric rollups and averages over the last N days (steps, active/total kcal, resting HR, HRV, active/vigorous minutes, peak MET, skin temp).',
    inputSchema: {
      type: 'object',
      properties: {
        days: {
          type: 'integer',
          description: 'Number of days to summarize (1-30, default 7).',
          default: 7,
        },
        tz_offset_min: {
          type: 'integer',
          description: 'Timezone offset in minutes west of UTC (default 480 for PST).',
          default: 480,
        },
      },
    },
  },
  {
    name: 'list_available_dates',
    description: 'List all dates with synced Oura Ring 4 data in Cloudflare D1 and their raw event counts.',
    inputSchema: {
      type: 'object',
      properties: {},
    },
  },
];

const MCP_RESOURCES = [
  {
    uri: 'oura://today',
    name: 'Today\'s Biometrics',
    description: 'Live decoded Oura Ring 4 daily summary for today (HR, HRV, steps, calories, temp, sleep).',
    mimeType: 'application/json',
  },
  {
    uri: 'oura://profile',
    name: 'Athlete Profile & Ring Status',
    description: 'Body profile (weight/height), firmware version, battery level, and last Bluetooth sync timestamp.',
    mimeType: 'application/json',
  },
  {
    uri: 'oura://trends/7d',
    name: '7-Day Fitness & Recovery Trends',
    description: '7-day daily biometric rollups and averages.',
    mimeType: 'application/json',
  },
];

async function executeTool(env: Env, name: string, args: Record<string, unknown>) {
  const tzOffsetMin = typeof args.tz_offset_min === 'number' ? args.tz_offset_min : 480;
  const date = typeof args.date === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(args.date)
    ? args.date
    : offsetDateString(tzOffsetMin, 0);

  switch (name) {
    case 'list_available_dates': {
      const base = await loadRingAndProfile(env);
      return {
        ring: base.ring,
        allTimeEvents: base.allTimeEvents,
        dates: base.dateCounts.map((d) => ({ date: d.day_key, eventCount: d.event_count })),
      };
    }

    case 'get_daily_summary': {
      const { profile, ring, summary } = await loadDaySummary(env, date);
      return {
        profile,
        ring,
        summary: summarizeDayCompact(date, summary, tzOffsetMin),
      };
    }

    case 'get_heart_rate_timeline': {
      const limit = Number(args.limit ?? 200);
      const offset = Number(args.offset ?? 0);
      const bucketMinutes = Number(args.bucket_minutes ?? 0);
      const startMs = parseLocalTimeFilter(args.start_time, date, tzOffsetMin);
      const endMs = parseLocalTimeFilter(args.end_time, date, tzOffsetMin);

      const { ring, summary } = await loadDaySummary(env, date);
      const allSeries = summary.heartRate?.series || [];
      const availableTimeRange = allSeries.length > 0
        ? {
            first: formatLocalTime(allSeries[0].ts, tzOffsetMin),
            last: formatLocalTime(allSeries[allSeries.length - 1].ts, tzOffsetMin),
            totalReadings: allSeries.length,
          }
        : null;

      const filtered = filterByTimeRange(allSeries, startMs, endMs);

      let timelineItems: Array<Record<string, unknown>>;
      if (bucketMinutes > 0) {
        const bucketMs = Math.max(1, Math.min(60, Math.round(bucketMinutes))) * 60000;
        const map = new Map<number, typeof filtered>();
        for (const pt of filtered) {
          const key = Math.floor(pt.ts / bucketMs) * bucketMs;
          const arr = map.get(key) || [];
          arr.push(pt);
          map.set(key, arr);
        }
        timelineItems = Array.from(map.entries())
          .sort((a, b) => a[0] - b[0])
          .map(([start, pts]) => {
            const beats = pts.reduce((s, p) => s + (p.beats || 1), 0);
            const avgBpm = Math.round(pts.reduce((s, p) => s + p.bpm * (p.beats || 1), 0) / Math.max(1, beats));
            return {
              windowStart: formatLocalTime(start, tzOffsetMin),
              windowEnd: formatLocalTime(start + bucketMs, tzOffsetMin),
              avgBpm,
              minBpm: Math.min(...pts.map((p) => p.min)),
              maxBpm: Math.max(...pts.map((p) => p.max)),
              beats,
              readings: pts.length,
            };
          });
      } else {
        timelineItems = filtered.map((pt) => ({
          time: formatLocalTime(pt.ts, tzOffsetMin),
          bpm: pt.bpm,
          minBpm: pt.min,
          maxBpm: pt.max,
          beats: pt.beats,
        }));
      }

      const paged = paginate(timelineItems, offset, limit);
      return {
        date,
        ringLastSyncAgoMinutes: ring.lastSyncAgoMinutes,
        hrvRmssdMs: summary.hrvRmssd,
        availableTimeRange,
        filter: {
          startTime: startMs !== null ? formatLocalTime(startMs, tzOffsetMin) : null,
          endTime: endMs !== null ? formatLocalTime(endMs, tzOffsetMin) : null,
          bucketMinutes: bucketMinutes > 0 ? Math.max(1, Math.min(60, Math.round(bucketMinutes))) : null,
        },
        stats: summary.heartRate
          ? {
              latestBpm: summary.heartRate.latest,
              restingBpm: summary.heartRate.resting,
              avgBpm: summary.heartRate.avg,
              minBpm: summary.heartRate.min,
              maxBpm: summary.heartRate.max,
              beatCount: summary.heartRate.beatCount,
            }
          : null,
        pagination: paged.pagination,
        timeline: paged.items,
      };
    }

    case 'get_activity_and_effort': {
      const minMet = Number(args.min_met ?? 0);
      const limit = Number(args.limit ?? 200);
      const offset = Number(args.offset ?? 0);
      const bucketMinutes = Number(args.bucket_minutes ?? 0);
      const startMs = parseLocalTimeFilter(args.start_time, date, tzOffsetMin);
      const endMs = parseLocalTimeFilter(args.end_time, date, tzOffsetMin);

      const { profile, summary } = await loadDaySummary(env, date);
      const allMotion = summary.motionEvents;
      const availableTimeRange = allMotion.length > 0
        ? {
            first: formatLocalTime(allMotion[0].ts, tzOffsetMin),
            last: formatLocalTime(allMotion[allMotion.length - 1].ts, tzOffsetMin),
            totalMotionWindows: allMotion.length,
          }
        : null;

      const timeFilteredMotion = filterByTimeRange(allMotion, startMs, endMs);
      const filteredMotion = timeFilteredMotion.filter((m) => m.estMet >= minMet);

      let motionItems: Array<Record<string, unknown>>;
      if (bucketMinutes > 0) {
        const bucketMs = Math.max(1, Math.min(60, Math.round(bucketMinutes))) * 60000;
        const map = new Map<number, typeof filteredMotion>();
        for (const m of filteredMotion) {
          const key = Math.floor(m.ts / bucketMs) * bucketMs;
          const arr = map.get(key) || [];
          arr.push(m);
          map.set(key, arr);
        }
        motionItems = Array.from(map.entries())
          .sort((a, b) => a[0] - b[0])
          .map(([start, ms]) => ({
            windowStart: formatLocalTime(start, tzOffsetMin),
            windowEnd: formatLocalTime(start + bucketMs, tzOffsetMin),
            avgMet: Number((ms.reduce((s, m) => s + m.estMet, 0) / ms.length).toFixed(2)),
            peakMet: Number(Math.max(...ms.map((m) => m.estMet)).toFixed(2)),
            estSteps: ms.reduce((s, m) => s + m.estSteps, 0),
            motionSeconds: ms.reduce((s, m) => s + m.motionSeconds, 0),
            lowIntensitySec: ms.reduce((s, m) => s + m.lowIntensity, 0),
            highIntensitySec: ms.reduce((s, m) => s + m.highIntensity, 0),
            windowsCount: ms.length,
          }));
      } else {
        motionItems = filteredMotion.map((m) => ({
          time: formatLocalTime(m.ts, tzOffsetMin),
          estMet: m.estMet,
          estSteps: m.estSteps,
          motionSeconds: m.motionSeconds,
          lowIntensitySec: m.lowIntensity,
          highIntensitySec: m.highIntensity,
          rhythmicGait: m.rhythmicGait,
        }));
      }

      const pagedMotion = paginate(motionItems, offset, limit);

      const highEffortWindows = timeFilteredMotion
        .filter((m) => m.highIntensity >= 5 || m.estMet >= 5.0)
        .map((m) => ({
          time: formatLocalTime(m.ts, tzOffsetMin),
          estMet: m.estMet,
          highIntensitySec: m.highIntensity,
          estSteps: m.estSteps,
        }));

      const filteredMets = filterByTimeRange(summary.activityMets, startMs, endMs).map((m) => ({
        time: formatLocalTime(m.ts, tzOffsetMin),
        met: m.met,
      }));

      return {
        date,
        profile,
        availableTimeRange,
        filter: {
          startTime: startMs !== null ? formatLocalTime(startMs, tzOffsetMin) : null,
          endTime: endMs !== null ? formatLocalTime(endMs, tzOffsetMin) : null,
          minMet,
          bucketMinutes: bucketMinutes > 0 ? Math.max(1, Math.min(60, Math.round(bucketMinutes))) : null,
        },
        totals: {
          steps: summary.totalSteps,
          estimatedDistanceMiles: summary.estDistanceMiles,
          activeKcal: summary.activeKcal,
          totalKcal: summary.totalKcal,
          activeMinutes: Number((summary.activeSeconds / 60).toFixed(1)),
          vigorousMinutes: Number((summary.highIntensitySeconds / 60).toFixed(1)),
          peakMet: summary.peakMet,
        },
        highEffortBurstsCount: highEffortWindows.length,
        highEffortBursts: highEffortWindows.slice(0, 120),
        recordedMets: filteredMets.slice(0, 120),
        pagination: pagedMotion.pagination,
        motionWindows: pagedMotion.items,
      };
    }

    case 'get_temperature_trend': {
      const limit = Number(args.limit ?? 200);
      const offset = Number(args.offset ?? 0);
      const startMs = parseLocalTimeFilter(args.start_time, date, tzOffsetMin);
      const endMs = parseLocalTimeFilter(args.end_time, date, tzOffsetMin);

      const { summary } = await loadDaySummary(env, date);
      const allTemps = summary.tempSeries;
      const availableTimeRange = allTemps.length > 0
        ? {
            first: formatLocalTime(allTemps[0].ts, tzOffsetMin),
            last: formatLocalTime(allTemps[allTemps.length - 1].ts, tzOffsetMin),
            totalReadings: allTemps.length,
          }
        : null;

      const filtered = filterByTimeRange(allTemps, startMs, endMs);
      const tempsF = filtered.map((t) => t.maxF);
      const paged = paginate(
        filtered.map((t) => ({
          time: formatLocalTime(t.ts, tzOffsetMin),
          tempF: Number(t.maxF.toFixed(1)),
          tempC: Number(t.maxC.toFixed(2)),
        })),
        offset,
        limit
      );

      return {
        date,
        availableTimeRange,
        filter: {
          startTime: startMs !== null ? formatLocalTime(startMs, tzOffsetMin) : null,
          endTime: endMs !== null ? formatLocalTime(endMs, tzOffsetMin) : null,
        },
        readingsCount: filtered.length,
        latestF: filtered.length > 0 ? Number(filtered[filtered.length - 1].maxF.toFixed(1)) : null,
        latestC: filtered.length > 0 ? Number(filtered[filtered.length - 1].maxC.toFixed(2)) : null,
        minF: tempsF.length > 0 ? Number(Math.min(...tempsF).toFixed(1)) : null,
        maxF: tempsF.length > 0 ? Number(Math.max(...tempsF).toFixed(1)) : null,
        pagination: paged.pagination,
        timeline: paged.items,
      };
    }

    case 'get_multi_day_trends': {
      const days = Number(args.days ?? 7);
      return loadMultiDayTrends(env, days, tzOffsetMin);
    }

    case 'get_fitness_context_brief': {
      const days = Number(args.days ?? 7);
      const today = offsetDateString(tzOffsetMin, 0);
      const [{ profile, ring, summary }, trends] = await Promise.all([
        loadDaySummary(env, today),
        loadMultiDayTrends(env, days, tzOffsetMin),
      ]);

      const peakHrPoints = (summary.heartRate?.series || [])
        .filter((p) => p.max >= 115)
        .slice(-15)
        .map((p) => ({ time: formatLocalTime(p.ts, tzOffsetMin), bpm: p.bpm, peakBpm: p.max }));

      return {
        generatedAt: formatLocalTime(Date.now(), tzOffsetMin),
        athlete: profile,
        ring,
        today: summarizeDayCompact(today, summary, tzOffsetMin),
        recentHighHrIntervals: peakHrPoints,
        multiDayAverages: trends.averages,
        daysTracked: trends.daysWithData,
      };
    }

    default:
      throw new Error(`Unknown tool: ${name}`);
  }
}

async function handleRpcMessage(env: Env, msg: JsonRpcRequest): Promise<JsonRpcResponse | null> {
  // Notifications have no id and expect no JSON-RPC response body
  if (msg.id === undefined || msg.method.startsWith('notifications/')) {
    return null;
  }

  const id = msg.id ?? null;

  try {
    switch (msg.method) {
      case 'initialize': {
        const requestedVersion = typeof msg.params?.protocolVersion === 'string' ? msg.params.protocolVersion : '';
        const protocolVersion = (SUPPORTED_PROTOCOL_VERSIONS as readonly string[]).includes(requestedVersion)
          ? requestedVersion
          : SUPPORTED_PROTOCOL_VERSIONS[0];

        return {
          jsonrpc: '2.0',
          id,
          result: {
            protocolVersion,
            capabilities: {
              tools: { listChanged: false },
              resources: { listChanged: false },
            },
            serverInfo: SERVER_INFO,
            instructions: SERVER_INSTRUCTIONS,
          },
        };
      }

      case 'ping':
        return { jsonrpc: '2.0', id, result: {} };

      case 'tools/list':
        return { jsonrpc: '2.0', id, result: { tools: MCP_TOOLS } };

      case 'tools/call': {
        const toolName = typeof msg.params?.name === 'string' ? msg.params.name : '';
        const toolArgs = (msg.params?.arguments && typeof msg.params.arguments === 'object'
          ? msg.params.arguments
          : {}) as Record<string, unknown>;

        if (!toolName) {
          return {
            jsonrpc: '2.0',
            id,
            error: { code: -32602, message: 'Missing required parameter: name' },
          };
        }

        const data = await executeTool(env, toolName, toolArgs);
        return {
          jsonrpc: '2.0',
          id,
          result: {
            content: [{ type: 'text', text: JSON.stringify(data, null, 2) }],
            structuredContent: data,
            isError: false,
          },
        };
      }

      case 'resources/list':
        return { jsonrpc: '2.0', id, result: { resources: MCP_RESOURCES } };

      case 'resources/read': {
        const uri = typeof msg.params?.uri === 'string' ? msg.params.uri : '';
        let payload: unknown;

        if (uri === 'oura://today') {
          const today = offsetDateString(480, 0);
          const { profile, ring, summary } = await loadDaySummary(env, today);
          payload = { profile, ring, summary: summarizeDayCompact(today, summary, 480) };
        } else if (uri === 'oura://profile') {
          const base = await loadRingAndProfile(env);
          payload = { profile: base.profile, ring: base.ring, allTimeEvents: base.allTimeEvents };
        } else if (uri === 'oura://trends/7d') {
          payload = await loadMultiDayTrends(env, 7, 480);
        } else {
          return {
            jsonrpc: '2.0',
            id,
            error: { code: -32002, message: `Resource not found: ${uri}` },
          };
        }

        return {
          jsonrpc: '2.0',
          id,
          result: {
            contents: [
              {
                uri,
                mimeType: 'application/json',
                text: JSON.stringify(payload, null, 2),
              },
            ],
          },
        };
      }

      default:
        return {
          jsonrpc: '2.0',
          id,
          error: { code: -32601, message: `Method not found: ${msg.method}` },
        };
    }
  } catch (err) {
    const message = err instanceof Error ? err.message : 'Tool execution error';
    if (msg.method === 'tools/call') {
      return {
        jsonrpc: '2.0',
        id,
        result: {
          content: [{ type: 'text', text: `Error: ${message}` }],
          isError: true,
        },
      };
    }
    return {
      jsonrpc: '2.0',
      id,
      error: { code: -32603, message },
    };
  }
}

export async function handleMcpRequest(req: Request, env: Env): Promise<Response> {
  if (req.method === 'OPTIONS') {
    return new Response(null, { status: 204, headers: MCP_CORS_HEADERS });
  }

  if (!checkMcpAuth(req, env)) {
    return mcpJson(
      {
        jsonrpc: '2.0',
        id: null,
        error: {
          code: -32001,
          message: 'Unauthorized. Provide Authorization: Bearer <MCP_TOKEN> or ?token=<MCP_TOKEN>.',
        },
      },
      401
    );
  }

  if (req.method === 'DELETE') {
    return new Response(null, { status: 204, headers: MCP_CORS_HEADERS });
  }

  if (req.method === 'GET') {
    const accept = req.headers.get('Accept') || '';
    if (accept.includes('text/event-stream')) {
      return new Response('Method Not Allowed: stateless Streamable HTTP MCP server', {
        status: 405,
        headers: { Allow: 'POST, DELETE, OPTIONS', ...MCP_CORS_HEADERS },
      });
    }
    return mcpJson({
      ok: true,
      protocol: 'mcp-streamable-http',
      serverInfo: SERVER_INFO,
      tools: MCP_TOOLS.map((t) => t.name),
      resources: MCP_RESOURCES.map((r) => r.uri),
    });
  }

  if (req.method !== 'POST') {
    return new Response('Method Not Allowed', {
      status: 405,
      headers: { Allow: 'POST, DELETE, OPTIONS', ...MCP_CORS_HEADERS },
    });
  }

  let body: unknown;
  try {
    body = await req.json();
  } catch {
    return mcpJson(
      {
        jsonrpc: '2.0',
        id: null,
        error: { code: -32700, message: 'Parse error: invalid JSON' },
      },
      400
    );
  }

  if (Array.isArray(body)) {
    const responses = (
      await Promise.all(body.map((item) => handleRpcMessage(env, item as JsonRpcRequest)))
    ).filter((r): r is JsonRpcResponse => r !== null);
    if (responses.length === 0) {
      return new Response(null, { status: 202, headers: MCP_CORS_HEADERS });
    }
    return mcpJson(responses);
  }

  const response = await handleRpcMessage(env, body as JsonRpcRequest);
  if (response === null) {
    return new Response(null, { status: 202, headers: MCP_CORS_HEADERS });
  }
  return mcpJson(response);
}
