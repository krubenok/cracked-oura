import type { decodeDaySummary } from './decoder';

// Store additive statistics instead of averages of averages. The phone can
// switch 5/10/15-minute resolution without re-fetching the day or losing
// the contribution of a long packet among shorter readings.
interface Bucket {
  ts: number;
  sum: number;
  count: number;
  low: number;
  high: number;
  steps?: number;
  vigorous?: number;
  gait?: boolean;
}

function add(bins: Map<number, Bucket>, ts: number, value: number, count = 1, low = value, high = value) {
  const start = Math.floor(ts / 300000) * 300000;
  let bin = bins.get(start);
  if (!bin) {
    bin = {ts: start, sum: 0, count: 0, low, high};
    bins.set(start, bin);
  }
  bin.sum += value * count;
  bin.count += count;
  bin.low = Math.min(bin.low, low);
  bin.high = Math.max(bin.high, high);
  return bin;
}

function ordered(bins: Map<number, Bucket>) {
  return Array.from(bins.values()).sort((a, b) => a.ts - b.ts);
}

export function chartTimeline(
  pulse: {ts: number; bpm: number; beats: number; min: number; max: number}[],
  motion: {ts: number; estMet: number; estSteps: number; highIntensity: number; rhythmicGait: boolean}[],
  temperature: {ts: number; maxF: number}[],
  start: number, end: number,
) {
  const heart = new Map<number, Bucket>();
  const effort = new Map<number, Bucket>();
  const skin = new Map<number, Bucket>();
  for (const p of pulse) {
    // A packed packet may extend into the prior calendar day.
    if (p.ts >= start && p.ts < end) add(heart, p.ts, p.bpm, Math.max(1, p.beats), p.min, p.max);
  }
  for (const p of motion) {
    if (p.ts < start || p.ts >= end) continue;
    const bin = add(effort, p.ts, p.estMet);
    bin.steps = (bin.steps ?? 0) + p.estSteps;
    bin.vigorous = (bin.vigorous ?? 0) + p.highIntensity;
    bin.gait ||= p.rhythmicGait;
  }
  for (const p of temperature) if (p.ts >= start && p.ts < end) add(skin, p.ts, p.maxF);
  return {pulse: ordered(heart), motion: ordered(effort), temperature: ordered(skin)};
}

type Summary = ReturnType<typeof decodeDaySummary>;
type Reading = NonNullable<Summary['health']>['pulse'][number];

// Keep the same first eligible real sample the native HealthEntry planner
// chooses. Do not average or re-key pulses, even if the client retries.
export function sparsePulse(readings: Reading[], start: number, end: number) {
  let next = start;
  const seen = new Set<number>();
  return readings.filter(p => {
    if (p.tick <= 0 || !Number.isFinite(p.ts) || p.ts < start || p.ts >= end || p.value < 26 || p.value > 229 || seen.has(p.tick)) return false;
    seen.add(p.tick);
    if (p.ts < next) return false;
    next = p.ts + 300000;
    return true;
  });
}

export function mobileSummary(summary: Summary, history: boolean, start: number, end: number) {
  const data = summary.health;
  // Story/detail views consume sleep stages. The trend list only needs
  // aggregates. Preserve empty legacy arrays for the Codable day model.
  return {
    ...summary,
    health: data ? {pulse: sparsePulse(data.pulse, start, end), steps: data.steps} : undefined,
    heartRate: summary.heartRate ? {...summary.heartRate, series: []} : null,
    tempSeries: [], motionEvents: [], activityMets: [],
    packedTemperature: undefined, packedMotion: undefined, stateTransitions: undefined,
    tagCounts: undefined,
    ...(history ? {
      activities: undefined, detectedActivities: undefined, dayStrain: undefined,
      sleep: summary.sleep ? {...summary.sleep, overnightVitals: undefined, hypnogram: data ? summary.sleep.hypnogram : undefined} : null,
    } : {}),
  };
}

export function widgetMetrics(summary: Summary, lastSyncAt: number | null, batteryLevel: number | null) {
  return {
    day: summary.selectedDate,
    lastSyncAt, batteryLevel,
    restingHeartRate: summary.heartRate?.resting ?? summary.heartRate?.min ?? null,
    latestHeartRate: summary.heartRate?.latest ?? null,
    activeCalories: summary.activeKcal,
    totalCalories: summary.totalKcal,
    steps: summary.totalSteps,
    distanceMiles: summary.estDistanceMiles,
    hrvRmssd: summary.hrvRmssd,
    skinTempF: summary.latestTemp?.maxF ?? null,
    sleepScore: summary.sleep?.score ?? null,
    readinessScore: summary.readiness.score,
    hasData: summary.totalEvents > 0 || summary.sleep != null,
  };
}
