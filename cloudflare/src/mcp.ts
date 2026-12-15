import { ACTIVITY_CATALOG, decodeDaySummary, getActivityMeta, type ActivityRow, type RawEventRow, type UserProfile } from './decoder';
import { timingSafeStringEqual } from './auth';

const SUPPORTED_PROTOCOL_VERSIONS = ['2025-03-26', '2024-11-05'] as const;
const SERVER_INFO = {
  name: 'cracked-oura-mcp',
  version: '1.0.0',
};

const SERVER_INSTRUCTIONS =
  'Personal biometric and fitness telemetry from Sawyer Billings\' Oura Ring 4 stored in Cloudflare D1. ' +
  'Use get_fitness_context_brief for a single-call coaching snapshot, get_daily_summary for a specific day, ' +
  'get_activities to view confirmed workouts, pending auto-detected activity candidates, and workout-vs-ambient strain split, ' +
  'tag_activity to retroactively tag or confirm workouts, get_heart_rate_timeline and get_activity_and_effort for workout/recovery detail, and get_multi_day_trends for longitudinal trends.';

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
  return validTokens.some((t) => timingSafeStringEqual(provided, t));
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

  const ringBootMs =
    statusRow?.ring_boot_ms != null && Number(statusRow.ring_boot_ms) > 0
      ? Number(statusRow.ring_boot_ms)
      : null;

  return {
    profile,
    ring,
    ringBootMs,
    dateCounts: dates,
    availableDates: dates.map((d) => d.day_key),
    maxRingTs: metaRes?.max_ts || 0,
    allTimeEvents: metaRes?.total || 0,
  };
}

function prevDateKey(dateStr: string): string {
  const [y, m, d] = dateStr.split('-').map(Number);
  const dt = new Date(Date.UTC(y, m - 1, d - 1));
  return `${dt.getUTCFullYear()}-${String(dt.getUTCMonth() + 1).padStart(2, '0')}-${String(dt.getUTCDate()).padStart(2, '0')}`;
}

async function loadDaySummary(env: Env, date: string, ringId = '0x59', tzOffsetMin = 480) {
  const prevDay = prevDateKey(date);
  const [base, dayEventsRes, prevEveningRes, activitiesRes, priorSleepRes] = await Promise.all([
    loadRingAndProfile(env, ringId),
    env.DB.prepare(
      'SELECT tag, ring_ts, event_time_ms, day_key, hex FROM ring_events WHERE ring_id = ? AND day_key = ? ORDER BY ring_ts ASC'
    )
      .bind(ringId, date)
      .all<RawEventRow>(),
    env.DB.prepare(
      "SELECT tag, ring_ts, event_time_ms, day_key, hex FROM ring_events WHERE ring_id = ? AND day_key = ? AND tag IN ('0x6a','0x5d') ORDER BY ring_ts ASC"
    )
      .bind(ringId, prevDay)
      .all<RawEventRow>(),
    env.DB.prepare(
      'SELECT id, ring_id, day_key, start_ms, end_ms, activity_type, title, intensity, status, notes, source, created_at, updated_at FROM activities WHERE ring_id = ? AND day_key = ? ORDER BY start_ms ASC'
    )
      .bind(ringId, date)
      .all<ActivityRow>()
      .catch(() => ({ results: [] as ActivityRow[] })),
    env.DB.prepare(
      "SELECT COUNT(DISTINCT day_key) as nights FROM ring_events WHERE ring_id = ? AND day_key < ? AND tag = '0x6a'"
    )
      .bind(ringId, date)
      .first<{ nights: number }>(),
  ]);

  const summary = decodeDaySummary(
    dayEventsRes.results || [],
    base.profile,
    date,
    base.availableDates,
    base.maxRingTs,
    base.allTimeEvents,
    {
      fullSeries: true,
      ringBootMs: base.ringBootMs,
      prevEveningRows: prevEveningRes.results || [],
      tzOffsetMin,
      activities: activitiesRes.results || [],
      priorSleepNights: Number(priorSleepRes?.nights ?? 0),
    }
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
    motionCoveragePct: s.motionCoveragePct,
    isPartialDay: s.isPartialDay,
    dayStrain: s.dayStrain,
    readiness: s.readiness,
    heartRate: s.heartRate
      ? {
          latestBpm: s.heartRate.latest,
          restingBpm: s.heartRate.resting,
          avgBpm: s.heartRate.avg,
          awakeAvgBpm: 'awakeAvg' in s.heartRate ? s.heartRate.awakeAvg : null,
          sleepAvgBpm: 'sleepAvg' in s.heartRate ? s.heartRate.sleepAvg : null,
          minBpm: s.heartRate.min,
          maxBpm: s.heartRate.max,
          beatCount: s.heartRate.beatCount,
        }
      : null,
    hrvRmssdMs: s.hrvRmssd,
    steps: s.totalSteps,
    estimatedDistanceMiles: s.estDistanceMiles,
    restingKcal: s.restingKcal,
    bmrFullDayKcal: s.bmrFullDayKcal,
    trackedHours: s.trackedHours,
    activeKcal: s.activeKcal,
    totalKcal: s.totalKcal,
    activeMinutes: Number((s.activeSeconds / 60).toFixed(1)),
    vigorousMinutes: Number((s.highIntensitySeconds / 60).toFixed(1)),
    peakMet: s.peakMet,
    skinTemperature: s.latestTemp || s.nightlyMedianTempF !== null
      ? {
          nightlyMedianF: s.nightlyMedianTempF,
          latestF: s.latestTemp ? Number(s.latestTemp.maxF.toFixed(1)) : null,
          latestC: s.latestTemp ? Number(s.latestTemp.maxC.toFixed(2)) : null,
          measuredAt: s.latestTemp ? formatLocalTime(s.latestTemp.ts, tzOffsetMin) : null,
        }
      : null,
    spo2AvgPct: s.spo2Avg,
    respiratoryRateBpm: s.breathAvg,
    sleep: s.sleep
      ? {
          score: s.sleep.score,
          scoreStatus: s.sleep.scoreStatus,
          durationMin: s.sleep.durationMin,
          timeInBedMin: s.sleep.timeInBedMin,
          efficiencyPct: s.sleep.efficiencyPct,
          latencyMin: s.sleep.latencyMin,
          restfulnessPct: s.sleep.restfulnessPct,
          bedtime: s.sleep.bedtimeMs ? formatLocalTime(s.sleep.bedtimeMs, tzOffsetMin) : null,
          wakeTime: s.sleep.wakeTimeMs ? formatLocalTime(s.sleep.wakeTimeMs, tzOffsetMin) : null,
          lowestHrBpm: s.sleep.lowestHrBpm,
          lowestHrTime: s.sleep.lowestHrTimeMs ? formatLocalTime(s.sleep.lowestHrTimeMs, tzOffsetMin) : null,
          avgHrvMs: s.sleep.avgHrvMs,
          peakHrvMs: s.sleep.peakHrvMs,
          phasesMin: s.sleep.phases,
        }
      : null,
    activities: (s.activities || []).map((a) => ({
      id: a.id,
      activityType: a.activityType,
      title: a.title,
      category: a.category,
      intensity: a.intensity,
      startTime: formatLocalTime(a.startMs, tzOffsetMin),
      endTime: formatLocalTime(a.endMs, tzOffsetMin),
      durationMin: a.durationMin,
      strainScore: a.strainScore,
      activeKcal: a.activeKcal,
      avgMet: a.avgMet,
      peakMet: a.peakMet,
      avgHrBpm: a.avgHrBpm,
      maxHrBpm: a.maxHrBpm,
      hrZoneMinutes: a.hrZoneMinutes,
      notes: a.notes,
      source: a.source,
    })),
    detectedActivitiesCount: (s.detectedActivities || []).length,
    detectedActivities: (s.detectedActivities || []).map((d) => ({
      candidateKey: d.candidateKey,
      suggestedType: d.suggestedType,
      suggestedTitle: d.suggestedTitle,
      confidence: d.confidence,
      startTime: formatLocalTime(d.startMs, tzOffsetMin),
      endTime: formatLocalTime(d.endMs, tzOffsetMin),
      durationMin: d.durationMin,
      strainScore: d.strainScore,
      estKcal: d.estKcal,
      avgMet: d.avgMet,
      peakMet: d.peakMet,
      avgHrBpm: d.avgHrBpm,
      maxHrBpm: d.maxHrBpm,
    })),
  };
}

async function loadMultiDayTrends(env: Env, days: number, tzOffsetMin: number, ringId = '0x59') {
  const clampedDays = Math.max(1, Math.min(30, Math.round(days || 7)));
  const base = await loadRingAndProfile(env, ringId);
  const today = offsetDateString(tzOffsetMin, 0);
  const candidateDates = Array.from(new Set([...base.availableDates, today])).sort().slice(-clampedDays);

  const daySummaries = await Promise.all(
    candidateDates.map(async (dayKey) => {
      const prevDay = prevDateKey(dayKey);
      const [res, prevEveningRes, activitiesRes] = await Promise.all([
        env.DB.prepare(
          'SELECT tag, ring_ts, event_time_ms, day_key, hex FROM ring_events WHERE ring_id = ? AND day_key = ? ORDER BY ring_ts ASC'
        )
          .bind(ringId, dayKey)
          .all<RawEventRow>(),
        env.DB.prepare(
          "SELECT tag, ring_ts, event_time_ms, day_key, hex FROM ring_events WHERE ring_id = ? AND day_key = ? AND tag IN ('0x6a','0x5d') ORDER BY ring_ts ASC"
        )
          .bind(ringId, prevDay)
          .all<RawEventRow>(),
        env.DB.prepare(
          'SELECT id, ring_id, day_key, start_ms, end_ms, activity_type, title, intensity, status, notes, source, created_at, updated_at FROM activities WHERE ring_id = ? AND day_key = ? ORDER BY start_ms ASC'
        )
          .bind(ringId, dayKey)
          .all<ActivityRow>()
          .catch(() => ({ results: [] as ActivityRow[] })),
      ]);
      const decoded = decodeDaySummary(
        res.results || [],
        base.profile,
        dayKey,
        base.availableDates,
        base.maxRingTs,
        base.allTimeEvents,
        {
          ringBootMs: base.ringBootMs,
          prevEveningRows: prevEveningRes.results || [],
          tzOffsetMin,
          activities: activitiesRes.results || [],
        }
      );
      return summarizeDayCompact(dayKey, decoded, tzOffsetMin);
    })
  );

  const activeDays = daySummaries.filter((d) => d.totalEvents > 0);
  const completeDays = activeDays.filter((d) => !d.isPartialDay);
  const avg = (vals: number[]) =>
    vals.length > 0 ? Number((vals.reduce((a, b) => a + b, 0) / vals.length).toFixed(1)) : null;

  return {
    ring: base.ring,
    profile: base.profile,
    requestedDays: clampedDays,
    daysWithData: activeDays.length,
    completeDaysCount: completeDays.length,
    averagesNote: completeDays.length === 0
      ? 'No complete days (>=70% coverage, non-today) yet; multi-day averages are withheld to avoid skewing with partial days.'
      : null,
    averages: completeDays.length > 0
      ? {
          steps: avg(completeDays.map((d) => d.steps)),
          restingKcal: avg(completeDays.map((d) => d.restingKcal)),
          activeKcal: avg(completeDays.map((d) => d.activeKcal)),
          totalKcal: avg(completeDays.map((d) => d.totalKcal)),
          restingHrBpm: avg(completeDays.map((d) => d.heartRate?.restingBpm).filter((v): v is number => v != null)),
          hrvRmssdMs: avg(completeDays.map((d) => d.hrvRmssdMs).filter((v): v is number => v != null)),
          activeMinutes: avg(completeDays.map((d) => d.activeMinutes)),
          vigorousMinutes: avg(completeDays.map((d) => d.vigorousMinutes)),
        }
      : null,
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
  {
    name: 'get_sleep_analysis',
    description:
      'Get full overnight sleep analysis for a date (YYYY-MM-DD, defaults to today): Sleep Score (0-100), bedtime, wake time, total sleep duration, time in bed, efficiency %, sleep latency, restfulness %, Deep/REM/Light/Awake stage durations & percentages, respiratory rate, lowest HR nadir & timing, overnight HRV RMSSD stats, 5-minute hypnogram, and 5-minute overnight HR/HRV recovery curve.',
    inputSchema: {
      type: 'object',
      properties: {
        date: {
          type: 'string',
          description: 'Wake-up date in YYYY-MM-DD format. Defaults to today.',
        },
        include_hypnogram: {
          type: 'boolean',
          description: 'Include 5-minute stage hypnogram and overnight HR/HRV curve (default true).',
          default: true,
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
    name: 'get_readiness_and_recovery',
    description:
      'Compute a transparent 0-100 readiness & recovery breakdown comparing today (or a given date) against rolling baselines (resting HR, HRV RMSSD, skin temperature deviation) plus prior-day strain (active kcal, vigorous minutes, peak MET). Ideal for deciding push vs. recovery days.',
    inputSchema: {
      type: 'object',
      properties: {
        date: {
          type: 'string',
          description: 'Target date in YYYY-MM-DD format. Defaults to today.',
        },
        baseline_days: {
          type: 'integer',
          description: 'Number of trailing days for baseline comparison (3-30, default 14).',
          default: 14,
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
    name: 'get_daytime_stress_and_zones',
    description:
      'Analyze cardiovascular HR Zones (Z1-Z5) and Daytime Autonomic State (Restorative / Relaxed / Engaged / Stressed) across time blocks using optical PPG heart rate and resting HR baseline.',
    inputSchema: {
      type: 'object',
      properties: {
        date: {
          type: 'string',
          description: 'Date in YYYY-MM-DD format. Defaults to today.',
        },
        max_hr: {
          type: 'integer',
          description: 'Optional athlete max heart rate for zone boundaries (defaults to max(188, observed day peak)).',
        },
        bucket_minutes: {
          type: 'integer',
          description: 'Time block size in minutes for the autonomic stress timeline (5-60, default 15).',
          default: 15,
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
    name: 'log_tag',
    description:
      'Write a timestamped annotation or habit tag to Cloudflare D1 (e.g., "Rowing 5x500m", "Sauna", "Cold Plunge", "Late Dinner", "Caffeine", "Alcohol") so agents can correlate lifestyle events with HRV, resting HR, and sleep.',
    inputSchema: {
      type: 'object',
      required: ['label'],
      properties: {
        label: {
          type: 'string',
          description: 'Short label for the event (e.g. "Rowing intervals", "Sauna 20m", "Late meal").',
        },
        category: {
          type: 'string',
          description: 'Category such as workout, recovery, nutrition, sleep, stress, supplement, or general.',
          default: 'general',
        },
        date: {
          type: 'string',
          description: 'Date in YYYY-MM-DD format. Defaults to today.',
        },
        time: {
          type: 'string',
          description: 'Optional local time ("HH:MM", "HH:MM:SS", or ISO-8601). Defaults to now.',
        },
        notes: {
          type: 'string',
          description: 'Optional free-form notes or context.',
        },
        source: {
          type: 'string',
          description: 'Tag source identifier (e.g. "grok-bot", "user", "mcp").',
          default: 'mcp',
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
    name: 'list_tags',
    description:
      'List stored user/agent annotations from Cloudflare D1 for a specific date, trailing N days, or category.',
    inputSchema: {
      type: 'object',
      properties: {
        date: {
          type: 'string',
          description: 'Optional specific date (YYYY-MM-DD).',
        },
        days: {
          type: 'integer',
          description: 'If date is omitted, return tags from the last N days (1-90, default 14).',
          default: 14,
        },
        category: {
          type: 'string',
          description: 'Optional category filter.',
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
    name: 'delete_tag',
    description: 'Delete a previously logged tag by its numeric id.',
    inputSchema: {
      type: 'object',
      required: ['id'],
      properties: {
        id: {
          type: 'integer',
          description: 'Numeric tag ID returned by log_tag or list_tags.',
        },
      },
    },
  },
  {
    name: 'get_activities',
    description:
      'Get confirmed tagged workouts, pending auto-detected physical activity candidates, and the Workout vs Ambient (everyday/office) Strain & Calorie breakdown for a specific date or trailing N days.',
    inputSchema: {
      type: 'object',
      properties: {
        date: {
          type: 'string',
          description: 'Optional specific date (YYYY-MM-DD). If omitted, returns activities across the last N days.',
        },
        days: {
          type: 'integer',
          description: 'Number of trailing days to inspect when date is omitted (1-30, default 7).',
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
    name: 'tag_activity',
    description:
      'Retroactively tag a physical workout (or confirm/dismiss an auto-detected activity window) so it is recognized separately within Day Strain and overlaid on the timeline. Supported activity_type values: ' +
      Object.keys(ACTIVITY_CATALOG).join(', ') + '.',
    inputSchema: {
      type: 'object',
      required: ['activity_type', 'start_time', 'end_time'],
      properties: {
        id: {
          type: 'integer',
          description: 'Optional existing activity ID to update instead of creating a new one.',
        },
        date: {
          type: 'string',
          description: 'Local date (YYYY-MM-DD). Defaults to today.',
        },
        start_time: {
          type: 'string',
          description: 'Local start time on date (e.g. "16:00" or "2026-12-14 16:00").',
        },
        end_time: {
          type: 'string',
          description: 'Local end time on date (e.g. "17:05" or "2026-12-14 17:05").',
        },
        activity_type: {
          type: 'string',
          enum: Object.keys(ACTIVITY_CATALOG),
          description: 'Normalized physical activity type.',
        },
        title: {
          type: 'string',
          description: 'Optional display title (e.g. "5K Erg Row", "Upper Body Lift", "Dawn Patrol Surf"). Defaults to the activity_type label.',
        },
        intensity: {
          type: 'string',
          enum: ['easy', 'moderate', 'hard', 'all_out'],
          default: 'moderate',
          description: 'Perceived effort / session intensity.',
        },
        dismiss: {
          type: 'boolean',
          default: false,
          description: 'Set true to dismiss an auto-detected candidate window so it no longer prompts as a workout.',
        },
        notes: {
          type: 'string',
          description: 'Optional workout notes (sets/reps, split pace, wave height, etc.).',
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
    name: 'delete_activity',
    description: 'Delete a previously tagged or dismissed activity by its numeric id.',
    inputSchema: {
      type: 'object',
      required: ['id'],
      properties: {
        id: {
          type: 'integer',
          description: 'Numeric activity ID returned by get_activities or tag_activity.',
        },
      },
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

    case 'get_sleep_analysis': {
      const includeHypnogram = args.include_hypnogram !== false;
      const { summary } = await loadDaySummary(env, date);
      const sl = summary.sleep;
      if (!sl) {
        return {
          date,
          hasSleepData: false,
          message: 'No overnight sleep data recorded for this date yet.',
        };
      }
      const dur = Math.max(1, sl.durationMin);
      return {
        date,
        hasSleepData: true,
        score: sl.score,
        scoreStatus: sl.scoreStatus,
        bedtime: sl.bedtimeMs ? formatLocalTime(sl.bedtimeMs, tzOffsetMin) : null,
        wakeTime: sl.wakeTimeMs ? formatLocalTime(sl.wakeTimeMs, tzOffsetMin) : null,
        totalSleepMin: sl.durationMin,
        totalSleepFormatted: `${Math.floor(sl.durationMin / 60)}h ${sl.durationMin % 60}m`,
        timeInBedMin: sl.timeInBedMin,
        efficiencyPct: sl.efficiencyPct,
        latencyMin: sl.latencyMin,
        restfulnessPct: sl.restfulnessPct,
        respiratoryRateBpm: summary.breathAvg,
        spo2AvgPct: summary.spo2Avg,
        recoveryVitals: {
          lowestHrBpm: sl.lowestHrBpm,
          lowestHrTime: sl.lowestHrTimeMs ? formatLocalTime(sl.lowestHrTimeMs, tzOffsetMin) : null,
          avgHrBpm: sl.avgHrBpm,
          avgHrvMs: sl.avgHrvMs,
          peakHrvMs: sl.peakHrvMs,
        },
        stages: {
          deep: { minutes: sl.phases.deep, pct: Math.round((sl.phases.deep / dur) * 100) },
          rem: { minutes: sl.phases.rem, pct: Math.round((sl.phases.rem / dur) * 100) },
          light: { minutes: sl.phases.light, pct: Math.round((sl.phases.light / dur) * 100) },
          awake: { minutes: sl.phases.awake },
        },
        hypnogram: includeHypnogram
          ? sl.hypnogram.map((pt) => ({ time: formatLocalTime(pt.ts, tzOffsetMin), stage: pt.stage }))
          : undefined,
        overnightVitals: includeHypnogram
          ? sl.overnightVitals.map((pt) => ({ time: formatLocalTime(pt.ts, tzOffsetMin), bpm: pt.bpm, hrvMs: pt.hrv }))
          : undefined,
      };
    }

    case 'get_readiness_and_recovery': {
      const baselineDays = Math.max(3, Math.min(30, Number(args.baseline_days ?? 14)));
      const [{ ring, summary }, trends] = await Promise.all([
        loadDaySummary(env, date, '0x59', tzOffsetMin),
        loadMultiDayTrends(env, baselineDays + 1, tzOffsetMin),
      ]);

      // STRICT prior-days-only sleep-verified baseline (never includes the scored date, future dates, or awake-only days!)
      const priorDays = trends.daily.filter((d) => d.date < date && d.totalEvents > 0);
      const priorSleepDays = priorDays.filter((d) => d.sleep?.avgHrvMs != null);
      const isCalibrating = priorSleepDays.length < 7;
      const mean = (vals: number[]) =>
        vals.length > 0 ? Number((vals.reduce((a, b) => a + b, 0) / vals.length).toFixed(1)) : null;

      // Sleep-only HRV, sleep lowest HR, and sleep nightly median temp
      const baseRhr = mean(priorSleepDays.map((d) => d.sleep?.lowestHrBpm).filter((v): v is number => v != null));
      const baseHrv = mean(priorSleepDays.map((d) => d.sleep?.avgHrvMs).filter((v): v is number => v != null));
      const baseTempF = mean(priorSleepDays.map((d) => d.skinTemperature?.nightlyMedianF).filter((v): v is number => v != null));

      const todayRhr = summary.sleep?.lowestHrBpm ?? null;
      const todayHrv = summary.sleep?.avgHrvMs ?? null;
      const todayTempF = summary.nightlyMedianTempF;
      const priorDay = priorDays.length > 0 ? priorDays[priorDays.length - 1] : null;

      // Withhold official readinessScore (return null) while calibrating (<7 prior sleep-verified nights)
      let score: number | null = null;
      const factors: Record<string, unknown> = {
        provisionalDecoderScore: summary.readiness.provisionalScore,
        provisionalFactors: summary.readiness.factors,
      };

      if (!isCalibrating) {
        let computed = 80;
        if (todayHrv !== null && baseHrv !== null) {
          const deltaPct = Number((((todayHrv - baseHrv) / Math.max(1, baseHrv)) * 100).toFixed(1));
          const pts = Math.max(-15, Math.min(12, Math.round(deltaPct * 0.5)));
          computed += pts;
          factors.hrv = { currentSleepMs: todayHrv, baselineSleepMs: baseHrv, deltaPct, scoreImpact: pts };
        }
        if (todayRhr !== null && baseRhr !== null) {
          const deltaBpm = Number((todayRhr - baseRhr).toFixed(1));
          const pts = Math.max(-12, Math.min(10, Math.round(-deltaBpm * 2)));
          computed += pts;
          factors.restingHeartRate = { currentSleepLowestBpm: todayRhr, baselineSleepLowestBpm: baseRhr, deltaBpm, scoreImpact: pts };
        }
        if (todayTempF !== null && baseTempF !== null) {
          const deltaF = Number((todayTempF - baseTempF).toFixed(2));
          // Cap temperature impact at ±5 points
          const pts = Math.max(-5, Math.min(5, Math.abs(deltaF) >= 1.2 ? -5 : (Math.abs(deltaF) >= 0.7 ? -3 : 2)));
          computed += pts;
          factors.skinTemperature = { currentNightlyMedianF: todayTempF, baselineNightlyMedianF: baseTempF, deltaF, scoreImpact: pts };
        }
        if (priorDay) {
          const strainPenalty = priorDay.activeKcal > 800 ? -6 : (priorDay.activeKcal > 500 ? -3 : 0);
          computed += strainPenalty;
          factors.priorDayStrain = {
            date: priorDay.date,
            activeKcal: priorDay.activeKcal,
            vigorousMinutes: priorDay.vigorousMinutes,
            peakMet: priorDay.peakMet,
            scoreImpact: strainPenalty,
          };
        }
        score = Math.max(20, Math.min(100, computed));
      } else {
        factors.hrv = {
          currentSleepMs: todayHrv,
          priorSleepBaselineMs: baseHrv,
          note: `Calibrating (${priorSleepDays.length}/7 prior sleep-verified nights)`,
        };
        factors.restingHeartRate = { currentSleepLowestBpm: todayRhr, priorSleepBaselineBpm: baseRhr };
        factors.skinTemperature = { currentNightlyMedianF: todayTempF, priorBaselineNightlyMedianF: baseTempF };
      }

      const status = isCalibrating || score === null
        ? 'Calibrating'
        : (score >= 82 ? 'Optimal' : (score >= 68 ? 'Good' : 'Pay Attention'));

      return {
        date,
        readinessScore: score,
        provisionalScore: summary.readiness.score,
        status,
        isCalibrating,
        baselineDaysAvailable: priorSleepDays.length,
        daysUntilCalibrated: Math.max(0, 7 - priorSleepDays.length),
        ringBatteryLevel: ring.batteryLevel,
        factors,
        sleep: summary.sleep
          ? {
              score: summary.sleep.score,
              durationMin: summary.sleep.durationMin,
              efficiencyPct: summary.sleep.efficiencyPct,
              lowestHrBpm: summary.sleep.lowestHrBpm,
              avgHrvMs: summary.sleep.avgHrvMs,
            }
          : null,
      };
    }

    case 'get_daytime_stress_and_zones': {
      const bucketMinutes = Math.max(5, Math.min(60, Number(args.bucket_minutes ?? 15)));
      const { summary } = await loadDaySummary(env, date, '0x59', tzOffsetMin);
      const allSeries = summary.heartRate?.series || [];
      const sleepStart = summary.sleep?.bedtimeMs ?? null;
      const sleepEnd = summary.sleep?.wakeTimeMs ?? null;
      const eveningSleepStart = summary.eveningSleepStartMs ?? null;

      // Exclude BOTH overnight morning sleep AND same-evening bedtime sleep from daytime stress & HR zones!
      const daytimeSeries = allSeries.filter((pt) => {
        if (sleepStart !== null && sleepEnd !== null && pt.ts >= sleepStart && pt.ts <= sleepEnd) return false;
        if (eveningSleepStart !== null && pt.ts >= eveningSleepStart) return false;
        return true;
      });

      const restingBpm = summary.sleep?.lowestHrBpm ?? summary.heartRate?.resting ?? 52;
      const maxHr = typeof args.max_hr === 'number' && args.max_hr >= 140 ? args.max_hr : 186;
      const hrr = Math.max(60, maxHr - restingBpm);

      // Heart-Rate Reserve (Karvonen) zones using time-weighted 1-minute median BPM
      const zoneBounds = [
        { zone: 'Z1 Recovery', minBpm: 0, maxBpm: Math.round(restingBpm + hrr * 0.50), minutes: 0 },
        { zone: 'Z2 Aerobic', minBpm: Math.round(restingBpm + hrr * 0.50), maxBpm: Math.round(restingBpm + hrr * 0.60), minutes: 0 },
        { zone: 'Z3 Tempo', minBpm: Math.round(restingBpm + hrr * 0.60), maxBpm: Math.round(restingBpm + hrr * 0.70), minutes: 0 },
        { zone: 'Z4 Threshold', minBpm: Math.round(restingBpm + hrr * 0.70), maxBpm: Math.round(restingBpm + hrr * 0.85), minutes: 0 },
        { zone: 'Z5 VO2 Max', minBpm: Math.round(restingBpm + hrr * 0.85), maxBpm: 250, minutes: 0 },
      ];

      const awakeMinMap = new Map<number, number[]>();
      for (const pt of daytimeSeries) {
        const mk = Math.floor(pt.ts / 60000);
        const arr = awakeMinMap.get(mk) || [];
        arr.push(pt.bpm);
        awakeMinMap.set(mk, arr);
      }
      for (const bpms of awakeMinMap.values()) {
        const s = bpms.sort((a, b) => a - b);
        const med = s[Math.floor(s.length / 2)];
        const z = zoneBounds.find((zb) => med >= zb.minBpm && med < zb.maxBpm) || zoneBounds[zoneBounds.length - 1];
        z.minutes += 1;
      }

      // Build daytime-only autonomic state timeline in bucket_minutes windows
      const bucketMs = bucketMinutes * 60000;
      const hrMap = new Map<number, typeof daytimeSeries>();
      for (const pt of daytimeSeries) {
        const key = Math.floor(pt.ts / bucketMs) * bucketMs;
        const arr = hrMap.get(key) || [];
        arr.push(pt);
        hrMap.set(key, arr);
      }

      const motionMap = new Map<number, number>();
      for (const m of summary.motionEvents) {
        const key = Math.floor(m.ts / bucketMs) * bucketMs;
        motionMap.set(key, Math.max(motionMap.get(key) ?? 1.0, m.estMet));
      }

      const stateCounts = { Restorative: 0, Relaxed: 0, Engaged: 0, Stressed: 0 };
      const timeline = Array.from(hrMap.entries())
        .sort((a, b) => a[0] - b[0])
        .map(([start, pts]) => {
          const avgBpm = Math.round(pts.reduce((s, p) => s + p.bpm, 0) / pts.length);
          const peakBpm = Math.max(...pts.map((p) => p.max));
          const peakMet = Number((motionMap.get(start) ?? 1.0).toFixed(1));
          const aboveRest = avgBpm - restingBpm;

          let state: keyof typeof stateCounts;
          if (aboveRest <= 8 && peakMet < 2.0) {
            state = 'Restorative';
          } else if (aboveRest <= 18 && peakMet < 2.8) {
            state = 'Relaxed';
          } else if (peakMet >= 3.0 || aboveRest <= 30) {
            state = 'Engaged';
          } else {
            state = 'Stressed';
          }
          stateCounts[state] += 1;

          return {
            windowStart: formatLocalTime(start, tzOffsetMin),
            windowEnd: formatLocalTime(start + bucketMs, tzOffsetMin),
            avgBpm,
            peakBpm,
            peakMet,
            state,
          };
        });

      const totalAwakeMinutes = Math.max(1, awakeMinMap.size);
      return {
        date,
        sleepExcluded: sleepStart !== null && sleepEnd !== null
          ? { start: formatLocalTime(sleepStart, tzOffsetMin), end: formatLocalTime(sleepEnd, tzOffsetMin) }
          : null,
        eveningSleepExcludedFrom: eveningSleepStart !== null ? formatLocalTime(eveningSleepStart, tzOffsetMin) : null,
        restingBpm,
        maxHrFixed: maxHr,
        zoneMethod: 'Heart-Rate Reserve (Karvonen, 1-min median awake HR)',
        hrvRmssdMs: summary.hrvRmssd,
        cardioZones: zoneBounds.map((z) => ({
          zone: z.zone,
          bpmRange: `${z.minBpm}-${z.maxBpm}`,
          minutes: z.minutes,
          sharePct: Number(((z.minutes / totalAwakeMinutes) * 100).toFixed(1)),
        })),
        autonomicSummaryMinutes: {
          restorative: stateCounts.Restorative * bucketMinutes,
          relaxed: stateCounts.Relaxed * bucketMinutes,
          engaged: stateCounts.Engaged * bucketMinutes,
          stressed: stateCounts.Stressed * bucketMinutes,
        },
        bucketMinutes,
        timeline,
      };
    }

    case 'log_tag': {
      const label = typeof args.label === 'string' ? args.label.trim() : '';
      if (!label) throw new Error('label is required');
      const category = typeof args.category === 'string' && args.category.trim() ? args.category.trim().toLowerCase() : 'general';
      const notes = typeof args.notes === 'string' ? args.notes.trim() : null;
      const source = typeof args.source === 'string' && args.source.trim() ? args.source.trim() : 'mcp';
      const parsedTime = parseLocalTimeFilter(args.time, date, tzOffsetMin);
      const eventTimeMs = parsedTime ?? Date.now();
      const dayKey = typeof args.date === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(args.date)
        ? args.date
        : offsetDateString(tzOffsetMin, 0);
      const createdAt = Date.now();

      const res = await env.DB.prepare(
        'INSERT INTO user_tags (day_key, event_time_ms, label, category, notes, source, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)'
      )
        .bind(dayKey, eventTimeMs, label, category, notes, source, createdAt)
        .run();

      return {
        ok: true,
        id: res.meta?.last_row_id ?? null,
        dayKey,
        time: formatLocalTime(eventTimeMs, tzOffsetMin),
        label,
        category,
        notes,
        source,
      };
    }

    case 'list_tags': {
      const days = Math.max(1, Math.min(90, Number(args.days ?? 14)));
      const category = typeof args.category === 'string' && args.category.trim() ? args.category.trim().toLowerCase() : null;
      const specificDate = typeof args.date === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(args.date) ? args.date : null;

      let sql = 'SELECT id, day_key, event_time_ms, label, category, notes, source, created_at FROM user_tags WHERE ';
      const binds: Array<string | number> = [];

      if (specificDate) {
        sql += 'day_key = ?';
        binds.push(specificDate);
      } else {
        const minDate = offsetDateString(tzOffsetMin, days - 1);
        sql += 'day_key >= ?';
        binds.push(minDate);
      }
      if (category) {
        sql += ' AND category = ?';
        binds.push(category);
      }
      sql += ' ORDER BY event_time_ms DESC LIMIT 200';

      const rows = await env.DB.prepare(sql)
        .bind(...binds)
        .all<{
          id: number;
          day_key: string;
          event_time_ms: number;
          label: string;
          category: string;
          notes: string | null;
          source: string;
          created_at: number;
        }>();

      return {
        count: (rows.results || []).length,
        tags: (rows.results || []).map((t) => ({
          id: t.id,
          date: t.day_key,
          time: formatLocalTime(t.event_time_ms, tzOffsetMin),
          label: t.label,
          category: t.category,
          notes: t.notes,
          source: t.source,
        })),
      };
    }

    case 'delete_tag': {
      const id = Number(args.id);
      if (!Number.isInteger(id) || id <= 0) throw new Error('Valid numeric id is required');
      const res = await env.DB.prepare('DELETE FROM user_tags WHERE id = ?').bind(id).run();
      return { ok: true, deleted: (res.meta?.changes || 0) > 0, id };
    }

    case 'get_activities': {
      const specificDate = typeof args.date === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(args.date) ? args.date : null;
      if (specificDate) {
        const { summary } = await loadDaySummary(env, specificDate, '0x59', tzOffsetMin);
        const b = summary.dayStrain.breakdown;
        return {
          date: specificDate,
          strainSplit: {
            totalStrain: summary.dayStrain.score,
            level: summary.dayStrain.level,
            workoutStrain: b.workoutStrainScore,
            ambientStrain: b.ambientStrainScore,
            workoutLoad: b.workoutLoad,
            ambientLoad: b.ambientLoad,
            workoutKcal: b.workoutKcal,
            ambientKcal: b.ambientKcal,
            workoutMinutes: b.workoutMinutes,
          },
          confirmedCount: summary.activities.length,
          activities: summary.activities.map((a) => ({
            ...a,
            startTime: formatLocalTime(a.startMs, tzOffsetMin),
            endTime: formatLocalTime(a.endMs, tzOffsetMin),
          })),
          pendingDetectedCount: summary.detectedActivities.length,
          detectedActivities: summary.detectedActivities.map((d) => ({
            ...d,
            startTime: formatLocalTime(d.startMs, tzOffsetMin),
            endTime: formatLocalTime(d.endMs, tzOffsetMin),
          })),
          supportedTypes: Object.keys(ACTIVITY_CATALOG),
        };
      }

      const days = Math.max(1, Math.min(30, Number(args.days ?? 7)));
      const trends = await loadMultiDayTrends(env, days, tzOffsetMin);
      const confirmed: Array<Record<string, unknown>> = [];
      const pendingDetected: Array<Record<string, unknown>> = [];
      const dailySplits = trends.daily.map((d) => {
        for (const a of d.activities || []) confirmed.push({ date: d.date, ...a });
        for (const det of d.detectedActivities || []) pendingDetected.push({ date: d.date, ...det });
        const b = d.dayStrain?.breakdown;
        return {
          date: d.date,
          totalStrain: d.dayStrain?.score ?? 0,
          workoutStrain: b?.workoutStrainScore ?? 0,
          ambientStrain: b?.ambientStrainScore ?? 0,
          workoutKcal: b?.workoutKcal ?? 0,
          ambientKcal: b?.ambientKcal ?? 0,
          workoutMinutes: b?.workoutMinutes ?? 0,
          confirmedCount: (d.activities || []).length,
          pendingDetectedCount: (d.detectedActivities || []).length,
        };
      });

      return {
        requestedDays: days,
        confirmedCount: confirmed.length,
        pendingDetectedCount: pendingDetected.length,
        activities: confirmed,
        detectedActivities: pendingDetected,
        dailySplits,
        supportedTypes: Object.keys(ACTIVITY_CATALOG),
      };
    }

    case 'tag_activity': {
      const startMs = parseLocalTimeFilter(args.start_time, date, tzOffsetMin);
      const endMs = parseLocalTimeFilter(args.end_time, date, tzOffsetMin);
      if (startMs === null || endMs === null || endMs <= startMs) {
        throw new Error('Valid start_time and end_time (with end_time after start_time) are required');
      }
      const meta = getActivityMeta(String(args.activity_type || 'other'));
      const title = typeof args.title === 'string' && args.title.trim() ? args.title.trim().slice(0, 80) : meta.label;
      const intensity = ['easy', 'moderate', 'hard', 'all_out'].includes(String(args.intensity || ''))
        ? String(args.intensity)
        : 'moderate';
      const status = args.dismiss === true ? 'dismissed' : 'confirmed';
      const notes = typeof args.notes === 'string' && args.notes.trim() ? args.notes.trim().slice(0, 500) : null;
      const now = Date.now();
      const existingId = args.id != null ? Number(args.id) : null;

      let id = 0;
      if (existingId && Number.isInteger(existingId) && existingId > 0) {
        await env.DB.prepare(
          `UPDATE activities
           SET day_key = ?, start_ms = ?, end_ms = ?, activity_type = ?, title = ?, intensity = ?, status = ?, notes = ?, updated_at = ?
           WHERE id = ?`
        )
          .bind(date, startMs, endMs, meta.type, title, intensity, status, notes, now, existingId)
          .run();
        id = existingId;
      } else {
        const res = await env.DB.prepare(
          `INSERT INTO activities (ring_id, day_key, start_ms, end_ms, activity_type, title, intensity, status, notes, source, created_at, updated_at)
           VALUES ('0x59', ?, ?, ?, ?, ?, ?, ?, ?, 'mcp', ?, ?)`
        )
          .bind(date, startMs, endMs, meta.type, title, intensity, status, notes, now, now)
          .run();
        id = Number(res.meta?.last_row_id || 0);
      }

      // Reload decoded day so the agent immediately gets the updated workout & ambient strain
      const { summary } = await loadDaySummary(env, date, '0x59', tzOffsetMin);
      const saved = summary.activities.find((a) => a.id === id) || null;
      return {
        ok: true,
        id,
        status,
        date,
        startTime: formatLocalTime(startMs, tzOffsetMin),
        endTime: formatLocalTime(endMs, tzOffsetMin),
        activity: saved,
        updatedDayStrain: {
          totalStrain: summary.dayStrain.score,
          level: summary.dayStrain.level,
          workoutStrain: summary.dayStrain.breakdown.workoutStrainScore,
          ambientStrain: summary.dayStrain.breakdown.ambientStrainScore,
          workoutKcal: summary.dayStrain.breakdown.workoutKcal,
          ambientKcal: summary.dayStrain.breakdown.ambientKcal,
        },
      };
    }

    case 'delete_activity': {
      const id = Number(args.id);
      if (!Number.isInteger(id) || id <= 0) throw new Error('Valid numeric id is required');
      const res = await env.DB.prepare('DELETE FROM activities WHERE id = ?').bind(id).run();
      return { ok: true, deleted: (res.meta?.changes || 0) > 0, id };
    }

    case 'get_fitness_context_brief': {
      const days = Number(args.days ?? 7);
      const today = offsetDateString(tzOffsetMin, 0);
      const [{ profile, ring, summary }, trends, tagsRes] = await Promise.all([
        loadDaySummary(env, today),
        loadMultiDayTrends(env, days, tzOffsetMin),
        env.DB.prepare(
          'SELECT id, day_key, event_time_ms, label, category, notes, source FROM user_tags WHERE day_key >= ? ORDER BY event_time_ms DESC LIMIT 20'
        )
          .bind(offsetDateString(tzOffsetMin, days - 1))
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
        recentTags: (tagsRes.results || []).map((t) => ({
          id: t.id,
          date: t.day_key,
          time: formatLocalTime(t.event_time_ms, tzOffsetMin),
          label: t.label,
          category: t.category,
          notes: t.notes,
        })),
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
