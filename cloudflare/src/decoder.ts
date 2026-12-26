import { chartTimeline } from './mobile.ts';
import { daytimeWindows, uniqueReadings } from './daytime.ts';
import { unpackRing5, unpackIbis, estimateBreathing, type BeatPacket } from './ring5.ts';

export interface RawEventRow {
  tag: string;
  ring_ts: number;
  event_time_ms: number;
  day_key: string;
  hex: string;
}

export interface UserProfile {
  weightLbs: number;
  heightFeet: number;
  heightInches: number;
  weightKg: number;
  heightCm: number;
}

export type ActivityIntensity = 'easy' | 'moderate' | 'hard' | 'all_out';

export interface ActivityRow {
  id: number;
  ring_id?: string;
  day_key: string;
  start_ms: number;
  end_ms: number;
  activity_type: string;
  title: string;
  intensity: string;
  status: string;
  notes: string | null;
  source: string;
  created_at?: number;
  updated_at?: number;
}

export interface ActivityTypeMeta {
  type: string;
  label: string;
  category: 'strength' | 'cardio' | 'hiit' | 'water' | 'recovery' | 'other';
  defaultMet: number;
  strainMultiplier: number;
  /** True for sports where finger/wrist accelerometers systematically undercount effort */
  undercountedByRing: boolean;
}

export const ACTIVITY_CATALOG: Record<string, ActivityTypeMeta> = {
  strength_training: { type: 'strength_training', label: 'Strength Training', category: 'strength', defaultMet: 4.8, strainMultiplier: 1.25, undercountedByRing: true },
  crossfit:          { type: 'crossfit',          label: 'CrossFit',          category: 'hiit',     defaultMet: 7.8, strainMultiplier: 1.30, undercountedByRing: true },
  hiit:              { type: 'hiit',              label: 'HIIT / Intervals',  category: 'hiit',     defaultMet: 7.5, strainMultiplier: 1.25, undercountedByRing: true },
  running:           { type: 'running',           label: 'Running',           category: 'cardio',   defaultMet: 8.5, strainMultiplier: 1.12, undercountedByRing: false },
  cycling:           { type: 'cycling',           label: 'Cycling',           category: 'cardio',   defaultMet: 7.0, strainMultiplier: 1.25, undercountedByRing: true },
  rowing:            { type: 'rowing',            label: 'Rowing',            category: 'cardio',   defaultMet: 7.5, strainMultiplier: 1.22, undercountedByRing: true },
  surfing:           { type: 'surfing',           label: 'Surfing',           category: 'water',    defaultMet: 5.5, strainMultiplier: 1.25, undercountedByRing: true },
  swimming:          { type: 'swimming',          label: 'Swimming',          category: 'water',    defaultMet: 7.0, strainMultiplier: 1.25, undercountedByRing: true },
  walking:           { type: 'walking',           label: 'Walking',           category: 'cardio',   defaultMet: 3.5, strainMultiplier: 1.00, undercountedByRing: false },
  hiking:            { type: 'hiking',            label: 'Hiking',            category: 'cardio',   defaultMet: 5.5, strainMultiplier: 1.12, undercountedByRing: false },
  yoga:              { type: 'yoga',              label: 'Yoga / Mobility',   category: 'recovery', defaultMet: 2.8, strainMultiplier: 0.95, undercountedByRing: true },
  pilates:           { type: 'pilates',           label: 'Pilates',           category: 'strength', defaultMet: 3.6, strainMultiplier: 1.08, undercountedByRing: true },
  climbing:          { type: 'climbing',          label: 'Climbing',          category: 'strength', defaultMet: 6.2, strainMultiplier: 1.25, undercountedByRing: true },
  boxing:            { type: 'boxing',            label: 'Boxing / MMA',      category: 'hiit',     defaultMet: 7.8, strainMultiplier: 1.22, undercountedByRing: true },
  sports:            { type: 'sports',            label: 'Sports',            category: 'cardio',   defaultMet: 6.5, strainMultiplier: 1.15, undercountedByRing: false },
  skiing:            { type: 'skiing',            label: 'Skiing / Board',    category: 'cardio',   defaultMet: 6.0, strainMultiplier: 1.15, undercountedByRing: true },
  sauna:             { type: 'sauna',             label: 'Sauna',             category: 'recovery', defaultMet: 1.8, strainMultiplier: 0.85, undercountedByRing: true },
  other:             { type: 'other',             label: 'Workout',           category: 'other',    defaultMet: 5.0, strainMultiplier: 1.12, undercountedByRing: true },
};

export function getActivityMeta(type: string): ActivityTypeMeta {
  const key = (type || 'other').toLowerCase().trim();
  return ACTIVITY_CATALOG[key] || ACTIVITY_CATALOG.other;
}

const INTENSITY_MULTIPLIERS: Record<string, number> = {
  easy: 0.8,
  moderate: 1.0,
  hard: 1.2,
  all_out: 1.35,
};

export interface HRZones {
  z1: number;
  z2: number;
  z3: number;
  z4: number;
  z5: number;
}

export interface ConfirmedActivitySummary {
  id: number;
  dayKey: string;
  startMs: number;
  endMs: number;
  durationMin: number;
  activityType: string;
  title: string;
  category: string;
  intensity: string;
  strainScore: number;
  rawLoad: number;
  activeKcal: number;
  avgMet: number;
  peakMet: number;
  estSteps: number;
  highIntensitySec: number;
  avgHrBpm: number | null;
  maxHrBpm: number | null;
  hrZoneMinutes: HRZones;
  notes: string | null;
  source: string;
}

export interface DetectedActivityCandidate {
  candidateKey: string;
  startMs: number;
  endMs: number;
  durationMin: number;
  suggestedType: string;
  suggestedTitle: string;
  confidence: 'high' | 'medium';
  strainScore: number;
  estKcal: number;
  avgMet: number;
  peakMet: number;
  estSteps: number;
  highIntensitySec: number;
  avgHrBpm: number | null;
  maxHrBpm: number | null;
  hrZoneMinutes: HRZones;
}

function strainFromLoad(rawLoad: number): number {
  if (rawLoad <= 0) return 0.0;
  return Number(Math.min(21.0, Math.max(0.0, 21.0 * (Math.log1p(rawLoad / 45) / Math.log1p(45)))).toFixed(1));
}

// Decode without allocating a substring for every byte in a day of packets.
const hexDigits = new Uint8Array(128);
for (let n = 0; n < 16; n++) {
  hexDigits[n.toString(16).charCodeAt(0)] = n;
  hexDigits[n.toString(16).toUpperCase().charCodeAt(0)] = n;
}

function hexToBytes(hex: string): Uint8Array {
  const clean = hex.trim();
  const out = new Uint8Array(clean.length >> 1);
  for (let i = 0; i < out.length; i++) {
    out[i] = hexDigits[clean.charCodeAt(i*2)] << 4 | hexDigits[clean.charCodeAt(i*2+1)];
  }
  return out;
}

function readUInt16LE(b: Uint8Array, offset: number): number {
  return b[offset] | (b[offset + 1] << 8);
}

function readUInt32LE(b: Uint8Array, offset: number): number {
  return (b[offset] | (b[offset + 1] << 8) | (b[offset + 2] << 16) | (b[offset + 3] << 24)) >>> 0;
}

function readInt8(b: Uint8Array, offset: number): number {
  const v = b[offset];
  return v > 127 ? v - 256 : v;
}

export function decodeDaySummary(
  rows: RawEventRow[],
  profile: UserProfile,
  selectedDate: string,
  availableDates: string[],
  maxRingTs: number,
  allTimeEvents: number,
  options?: {
    ring5?: boolean;
    fullSeries?: boolean;
    health?: boolean;
    timeline?: {start: number; end: number};
    dayEnd?: number;
    ringBootMs?: number | null;
    prevEveningRows?: RawEventRow[];
    tzOffsetMin?: number;
    activities?: ActivityRow[];
    priorSleepNights?: number;
  }
) {
  const packedMotion: Array<{ts: number; level: number}> = [];
  const packedTemperature: Array<{ts: number; celsius: number}> = [];
  const tagCounts: Record<string, number> = {};
  const tempSeries: Array<{ ringTs: number; ts: number; t1: number; t2: number; t3: number; maxC: number; maxF: number }> = [];
  const motionEvents: Array<{
    ringTs: number;
    ts: number;
    orientation: number;
    motionSeconds: number;
    rhythmicGait: boolean;
    lowIntensity: number;
    highIntensity: number;
    estSteps: number;
    estMet: number;
  }> = [];
  const activityMets: Array<{ ringTs: number; ts: number; met: number }> = [];
  const hrSeries: Array<{ sampleTick?: number; ringTs: number; ts: number; bpm: number; min: number; max: number; beats: number }> = [];
  const allHrBpms: number[] = [];
  const allIbis: number[] = [];
  const hrvSamples: number[] = [];
  const spo2Samples: number[] = [];
  const beatPackets: BeatPacket[] = [];
  const breathSamples: number[] = [];
  const sleepPhaseCounts = { deep: 0, light: 0, rem: 0, awake: 0 };
  let sleepDurationMin = 0;
  let bedPeriod: {start: number; end: number} | undefined;
  const sleepSignals: number[] = [];
  const overnightVitals: Array<{ ts: number; bpm: number; hrv: number }> = [];
  const sleepPeriodRecords: Array<{ ts: number; motion: number; sleepState: number; hr: number; breath: number }> = [];

  let totalSteps = 0;
  let activeSeconds = 0;
  let highIntensitySeconds = 0;
  let peakMet = 1.0;
  let activeKcalPerKg = 0;
  let totalKcalPerKg = 0;

  const tzOffsetMin = typeof options?.tzOffsetMin === 'number' ? options.tzOffsetMin : 480;
  // Compute local midnight for selectedDate so sleep window spans [prevDay 18:00, selectedDate 15:00]
  const [selY, selM, selD] = selectedDate.split('-').map(Number);
  const selectedMidnightMs = Date.UTC(selY, selM - 1, selD, 0, 0, 0) + tzOffsetMin * 60000;
  const nextMidnightMs = options?.dayEnd ?? selectedMidnightMs + 86400000;
  const sleepWindowStartMs = selectedMidnightMs - 6 * 3600000; // 6:00 PM previous evening
  const sleepWindowEndMs = nextMidnightMs - 9 * 3600000;  // 3:00 PM selected day

  // Reconstruct true hardware-clock occurrence timestamps from ring_ts (100ms decisecond ticks).
  // event_time_ms is the BLE sync arrival time (>= true occurrence time), so the minimum
  // (event_time_ms - ring_ts * 100) across valid rows anchors the exact ring boot epoch.
  let ringBootMs: number | null =
    typeof options?.ringBootMs === 'number' && Number.isFinite(options.ringBootMs) && options.ringBootMs > 0
      ? options.ringBootMs
      : null;
  const allClockRows = options?.prevEveningRows ? [...options.prevEveningRows, ...rows] : rows;
  for (const r of allClockRows) {
    if (r.ring_ts > 0 && Number.isFinite(r.event_time_ms) && r.event_time_ms > 0) {
      const candidate = r.event_time_ms - r.ring_ts * 100;
      if (ringBootMs === null || candidate < ringBootMs) {
        ringBootMs = candidate;
      }
    }
  }

  // Seed overnight sleep streams with previous evening's sleep packets (>= 6:00 PM prev day)
  if (options?.prevEveningRows && options.prevEveningRows.length > 0) {
    for (const row of options.prevEveningRows) {
      const bytes = hexToBytes(row.hex);
      if (bytes.length < 6) continue;
      const tag = bytes[0];
      const payload = bytes.subarray(6);
      const eventMs = ringBootMs !== null && row.ring_ts > 0
        ? ringBootMs + row.ring_ts * 100
        : row.event_time_ms;
      if (eventMs < sleepWindowStartMs || eventMs >= selectedMidnightMs) continue;

      if (options?.ring5 && tag === 0x60 && payload.length === 14) {
        beatPackets.push({ ts: eventMs, intervals: unpackIbis(payload) });
      } else if (tag === 0x5d && payload.length >= 2 && payload.length % 2 === 0) {
        const pairCount = payload.length / 2;
        for (let i = 0; i < payload.length; i += 2) {
          const pairIdx = i / 2;
          const sampleMs = eventMs - (pairCount - 1 - pairIdx) * 5 * 60000;
          const bpm = payload[i];
          const rmssd = payload[i + 1];
          if (sampleMs >= sleepWindowStartMs && bpm > 25 && bpm < 230 && rmssd > 0 && rmssd < 250) {
            overnightVitals.push({ ts: sampleMs, bpm, hrv: rmssd });
          }
        }
      } else if (tag === 0x6a && payload.length >= 10) {
        const motionCount = payload[6];
        const sleepState = readInt8(payload, 7);
        const avgHr = payload[0] * 0.5;
        const breath = payload[4] / 8;
        if (motionCount < 120 && sleepState >= 0 && sleepState < 3 && breath > 5 && breath < 40) {
          breathSamples.push(breath);
        }
        sleepPeriodRecords.push({
          ts: eventMs,
          motion: motionCount,
          sleepState,
          hr: avgHr > 25 && avgHr < 220 ? avgHr : 0,
          breath: breath > 5 && breath < 40 ? breath : 0,
        });
      }
    }
  }

  const stateTransitions: Array<{ ringTs: number; ts: number; text: string }> = [];

  for (const row of rows) {
    tagCounts[row.tag] = (tagCounts[row.tag] || 0) + 1;
    const bytes = hexToBytes(row.hex);
    if (bytes.length < 6) continue;
    const tag = bytes[0];
    const payload = bytes.subarray(6);
    const eventMs = ringBootMs !== null && row.ring_ts > 0
      ? ringBootMs + row.ring_ts * 100
      : row.event_time_ms;

    if (options?.ring5 && (tag === 0x6b || tag === 0x75)) {
      const packed = unpackRing5(tag, payload, eventMs);
      if (packed?.kind === 'motion') packedMotion.push(...packed.samples);
      if (packed?.kind === 'temperature') packedTemperature.push(...packed.samples);
      continue;
    }
    if (tag === 0x45 && payload.length >= 2) {
      // ASCII state-transition events (e.g. "chg. stopped", "hr enable", "orientation")
      const ascii = Array.from(payload.subarray(1))
        .filter((b) => b >= 32 && b <= 126)
        .map((b) => String.fromCharCode(b))
        .join('')
        .trim();
      if (ascii.length > 0) {
        stateTransitions.push({ ringTs: row.ring_ts, ts: eventMs, text: ascii });
      }
    } else if ((tag === 0x46 || tag === 0x69 || tag === 0x75) && payload.length >= 6) {
      const t1 = readUInt16LE(payload, 0) / 100;
      const t2 = readUInt16LE(payload, 2) / 100;
      const t3 = readUInt16LE(payload, 4) / 100;
      // On Ring 5, channel one tracks the independent 0x75 temperature
      // series. Keep the historical field names for installed clients.
      const maxC = options?.ring5 ? t1 : Math.max(t1, t2, t3);
      const maxF = (maxC * 9) / 5 + 32;
      // Reject off-finger / cold ambient readings (< 85°F) and impossible spikes (> 106°F)
      if (maxF >= 85.0 && maxF <= 106.0) {
        tempSeries.push({ ringTs: row.ring_ts, ts: eventMs, t1, t2, t3, maxC, maxF });
      }
    } else if (tag === 0x47 && payload.length >= 4) {
      const orientation = payload[0] >> 5;
      const motionSeconds = payload[0] & 0x1f;
      const rhythmicGait = payload.length > 4 ? Boolean(payload[4] & 0x80) : false;
      const lowIntensity = payload.length > 4 ? payload[4] & 0x3f : 0;
      const highIntensity = payload.length > 5 ? payload[5] & 0x3f : 0;

      let estSteps = 0;
      if (rhythmicGait) {
        const walkOnlySec = Math.max(0, lowIntensity - highIntensity);
        const sprintCadence = highIntensity >= 20 ? 2.7 : 2.1;
        estSteps = Math.round(highIntensity * sprintCadence + walkOnlySec * 1.65);
      } else if (highIntensity > 0) {
        estSteps = Math.round(highIntensity * 1.4);
      }
      const estMet = Number((1.0 + (lowIntensity / 30) * 1.6 + (highIntensity / 30) * 6.2).toFixed(2));

      motionEvents.push({
        ringTs: row.ring_ts,
        ts: eventMs,
        orientation,
        motionSeconds,
        rhythmicGait,
        lowIntensity,
        highIntensity,
        estSteps,
        estMet,
      });

      totalSteps += estSteps;
      if (rhythmicGait || highIntensity > 0) activeSeconds += motionSeconds;
      if (estMet > peakMet) peakMet = estMet;
    } else if (tag === 0x50 && payload.length >= 2) {
      // The ring timestamps the end of the minute array. Forward projection
      // placed earlier samples in the future after a delayed Ring 5 sync.
      for (let i = 1; i < payload.length; i++) {
        const b = payload[i];
        const m = Number((b < 0x80 ? b * 0.1 : 12.8 + (b - 128) * 0.2).toFixed(2));
        activityMets.push({ ringTs: row.ring_ts, ts: eventMs - (payload.length - 1 - i) * 60000, met: m });
        if (m > peakMet) peakMet = m;
      }
    } else if (tag === 0x80 && payload.length >= 2) {
      const hrBpm: number[] = [];
      for (let i = 0; i + 1 < payload.length; i += 2) {
        const ibi = (payload[i + 1] & 0x07) | (payload[i] << 3);
        const q = (payload[i + 1] >> 3) & 0x03;
        // Strict physiological IBI bounds: 340-1450 ms (41-176 bpm) eliminates clamped 30/40 bpm artifacts
        if (q === 1 && ibi >= 340 && ibi <= 1450) {
          allIbis.push(ibi);
          const bpm = Math.round(60000 / ibi);
          hrBpm.push(bpm);
          allHrBpms.push(bpm);
        }
      }
      if (hrBpm.length > 0) {
        const sorted = [...hrBpm].sort((a, b) => a - b);
        const med = sorted[Math.floor(sorted.length / 2)];
        const cleaned = hrBpm.filter((v) => Math.abs(v - med) <= 22);
        if (cleaned.length > 0) {
          const avg = Math.round(cleaned.reduce((a, c) => a + c, 0) / cleaned.length);
          hrSeries.push({
            ringTs: row.ring_ts,
            ts: eventMs,
            bpm: avg,
            min: Math.min(...cleaned),
            max: Math.max(...cleaned),
            beats: cleaned.length,
          });
        }
      }
    } else if (tag === 0x60 && payload.length === 14) {
      const rawIbis = unpackIbis(payload);
      if (options?.ring5 && eventMs < sleepWindowEndMs) beatPackets.push({ts: eventMs, intervals: rawIbis});
      const validRawBpms: number[] = [];
      for (const ibi of rawIbis) {
        if (ibi >= 340 && ibi <= 1450) {
          validRawBpms.push(Math.round(60000 / ibi));
        }
      }
      // Reject single-beat optical motion/sleep artifacts (>20 bpm away from packet median)
      let hrBpm: number[] = [];
      if (validRawBpms.length > 0) {
        const sorted = [...validRawBpms].sort((a, b) => a - b);
        const median = sorted[Math.floor(sorted.length / 2)];
        hrBpm = validRawBpms.filter((v) => Math.abs(v - median) <= 20);
      }
      for (const ibi of rawIbis) {
        if (ibi >= 340 && ibi <= 1450) {
          const bpm = Math.round(60000 / ibi);
          if (hrBpm.includes(bpm)) {
            allIbis.push(ibi);
            allHrBpms.push(bpm);
          }
        }
      }
      if (hrBpm.length > 0) {
        const avg = Math.round(hrBpm.reduce((a, c) => a + c, 0) / hrBpm.length);
        hrSeries.push({
          ringTs: row.ring_ts,
          ts: eventMs,
          bpm: avg,
          min: Math.min(...hrBpm),
          max: Math.max(...hrBpm),
          beats: hrBpm.length,
        });
      }
    } else if (tag === 0x5d && payload.length >= 2 && payload.length % 2 === 0) {
      const pairCount = payload.length / 2;
      for (let i = 0; i < payload.length; i += 2) {
        const pairIdx = i / 2;
        const sampleMs = eventMs - (pairCount - 1 - pairIdx) * 5 * 60000;
        const bpm = payload[i];
        const rmssd = payload[i + 1];
        if (bpm > 25 && bpm < 230) {
          allHrBpms.push(bpm);
          hrSeries.push({ ringTs: row.ring_ts, sampleTick: options?.health ? row.ring_ts - (pairCount - 1 - pairIdx) * 3000 : undefined, ts: sampleMs, bpm, min: bpm, max: bpm, beats: 1 });
          if (rmssd > 0 && rmssd < 250) sleepSignals.push(sampleMs);
          if (rmssd > 0 && rmssd < 250 && sampleMs <= sleepWindowEndMs) {
            overnightVitals.push({ ts: sampleMs, bpm, hrv: rmssd });
          }
        }
        if (rmssd > 0 && rmssd < 250) hrvSamples.push(rmssd);
      }
    } else if (tag === 0x86 && payload.length >= 3) {
      const count = payload[2];
      const hrBpm: number[] = [];
      for (let i = 0; i < count && 3 + 2 * i < payload.length; i++) {
        const bpm = payload[3 + 2 * i];
        if (bpm > 25 && bpm < 230) {
          hrBpm.push(bpm);
          allHrBpms.push(bpm);
        }
      }
      if (hrBpm.length > 0) {
        const avg = Math.round(hrBpm.reduce((a, c) => a + c, 0) / hrBpm.length);
        hrSeries.push({
          ringTs: row.ring_ts,
          ts: eventMs,
          bpm: avg,
          min: Math.min(...hrBpm),
          max: Math.max(...hrBpm),
          beats: hrBpm.length,
        });
      }
    } else if (tag === 0x6f && payload.length >= 2) {
      const end = payload[payload.length - 1] === 0xff ? payload.length - 1 : payload.length;
      for (let i = 1; i < end; i++) {
        if (payload[i] >= 70 && payload[i] <= 100) spo2Samples.push(payload[i]);
      }
    } else if ((tag === 0x4b || tag === 0x4e || tag === 0x5a) && payload.length >= 2) {
      const PHASE = ['deep', 'light', 'rem', 'awake'] as const;
      for (let i = 1; i < payload.length; i++) {
        for (const sh of [6, 4, 2, 0]) {
          sleepPhaseCounts[PHASE[(payload[i] >> sh) & 0x03]] += 1;
        }
      }
    } else if (tag === 0x76 && payload.length >= 8) {
      const startDs = readUInt32LE(payload, 0);
      const endDs = readUInt32LE(payload, 4);
      if (options?.ring5) {
        // The finalized bedtime period may arrive hours after the last HRV pair.
        const start = eventMs + (startDs - row.ring_ts) * 100;
        const end = eventMs + (endDs - row.ring_ts) * 100;
        if (endDs <= row.ring_ts && end > start && start >= sleepWindowStartMs && end <= sleepWindowEndMs &&
            (!bedPeriod || end-start > bedPeriod.end-bedPeriod.start)) {
          bedPeriod = {start, end};
        }
      } else {
        sleepDurationMin += Math.round(Math.max(0, endDs - startDs) / 600);
      }
    } else if (tag === 0x6a && payload.length >= 10) {
      const motionCount = payload[6];
      const sleepState = readInt8(payload, 7);
      const avgHr = payload[0] * 0.5;
      const breath = payload[4] / 8;
      if (motionCount < 120 && sleepState >= 0 && sleepState < 3) {
        if (breath > 5 && breath < 40) breathSamples.push(breath);
        if (avgHr > 25 && avgHr < 220) { allHrBpms.push(Math.round(avgHr)); sleepSignals.push(eventMs); }
      }
      if (eventMs <= sleepWindowEndMs) {
        sleepPeriodRecords.push({
          ts: eventMs,
          motion: motionCount,
          sleepState,
          hr: avgHr > 25 && avgHr < 220 ? avgHr : 0,
          breath: breath > 5 && breath < 40 ? breath : 0,
        });
      }
    }
  }

  let hrvRmssd: number | null = null;
  if (hrvSamples.length > 0) {
    hrvRmssd = Math.round(hrvSamples.reduce((a, b) => a + b, 0) / hrvSamples.length);
  } else if (allIbis.length >= 4) {
    const sqDiffs: number[] = [];
    for (let i = 1; i < allIbis.length; i++) {
      const diff = allIbis[i] - allIbis[i - 1];
      if (Math.abs(diff) < 250) sqDiffs.push(diff * diff);
    }
    if (sqDiffs.length >= 3) {
      hrvRmssd = Math.round(Math.sqrt(sqDiffs.reduce((a, b) => a + b, 0) / sqDiffs.length));
    }
  }

  // Resting HR = 15th percentile of valid heartbeats (robust against sprint spikes)
  let restingHr: number | null = null;
  if (allHrBpms.length > 0) {
    const sorted = [...allHrBpms].sort((a, b) => a - b);
    restingHr = sorted[Math.floor(sorted.length * 0.15)];
  }

  const full = Boolean(options?.fullSeries);
  const heartRate = allHrBpms.length > 0
    ? {
        latest: allHrBpms[allHrBpms.length - 1],
        resting: restingHr,
        avg: Math.round(allHrBpms.reduce((a, b) => a + b, 0) / allHrBpms.length),
        min: Math.min(...allHrBpms),
        max: Math.max(...allHrBpms),
        beatCount: allHrBpms.length,
        series: full ? hrSeries : hrSeries.slice(-160),
      }
    : null;

  const spo2Avg = spo2Samples.length > 0
    ? Number((spo2Samples.reduce((a, b) => a + b, 0) / spo2Samples.length).toFixed(1))
    : null;
  const reportedBreath = breathSamples.length > 0
    ? Number((breathSamples.reduce((a, b) => a + b, 0) / breathSamples.length).toFixed(1))
    : null;

  // Build comprehensive overnight Sleep Analysis from 0x6a (30s sleep periods) + 0x5d (5-min HR/HRV)
  type SleepStage = 'deep' | 'light' | 'rem' | 'awake';
  let sleep: {
    score: number;
    scoreStatus: string;
    durationMin: number;
    timeInBedMin: number;
    efficiencyPct: number;
    latencyMin: number;
    restfulnessPct: number;
    bedtimeMs: number | null;
    wakeTimeMs: number | null;
    lowestHrBpm: number | null;
    lowestHrTimeMs: number | null;
    avgHrBpm: number | null;
    avgHrvMs: number | null;
    peakHrvMs: number | null;
    phases: { deep: number; light: number; rem: number; awake: number };
    totalEpochs: number;
    hypnogram: Array<{ ts: number; stage: SleepStage }>;
    overnightVitals: Array<{ ts: number; bpm: number; hrv: number }>;
  } | null = null;

  overnightVitals.sort((a, b) => a.ts - b.ts);
  sleepPeriodRecords.sort((a, b) => a.ts - b.ts);

  // Split 0x6a records into contiguous sleep sessions (break on gaps > 45 min)
  // so an isolated daytime/evening resting packet never stretches bedtime->wake across the whole day.
  const sleepClusters: Array<typeof sleepPeriodRecords> = [];
  if (sleepPeriodRecords.length > 0) {
    let curCluster: typeof sleepPeriodRecords = [sleepPeriodRecords[0]];
    for (let i = 1; i < sleepPeriodRecords.length; i++) {
      if (sleepPeriodRecords[i].ts - sleepPeriodRecords[i - 1].ts > 45 * 60000) {
        sleepClusters.push(curCluster);
        curCluster = [];
      }
      curCluster.push(sleepPeriodRecords[i]);
    }
    sleepClusters.push(curCluster);
  }

  // Pick the primary sleep session (longest contiguous cluster with >= 20 records / ~10+ min)
  const primarySleepRecords = sleepClusters
    .filter((c) => c.length >= 20)
    .sort((a, b) => {
      const spanA = a[a.length - 1].ts - a[0].ts;
      const spanB = b[b.length - 1].ts - b[0].ts;
      return spanB - spanA;
    })[0] || [];

  // Similarly cluster 0x5d overnight vitals if no 0x6a cluster exists
  const bounds = primarySleepRecords.length ? undefined : bedPeriod;
  const primaryVitals = primarySleepRecords.length > 0
    ? overnightVitals.filter(
        (v) =>
          v.ts >= primarySleepRecords[0].ts - 15 * 60000 &&
          v.ts <= primarySleepRecords[primarySleepRecords.length - 1].ts + 15 * 60000
      )
    : bounds ? overnightVitals.filter(v => v.ts >= bounds.start && v.ts <= bounds.end) : overnightVitals;

  if (primarySleepRecords.length >= 20 || primaryVitals.length >= 6) {
    const bedtimeMs = primarySleepRecords.length > 0
      ? primarySleepRecords[0].ts
      : bounds?.start ?? primaryVitals[0].ts;
    const wakeTimeMs = primarySleepRecords.length > 0
      ? primarySleepRecords[primarySleepRecords.length - 1].ts
      : bounds?.end ?? primaryVitals[primaryVitals.length - 1].ts;
    const totalSpanMs = Math.max(5 * 60000, wakeTimeMs - bedtimeMs);
    const timeInBedMin = Math.max(5, Math.round(totalSpanMs / 60000));

    // Sleep onset latency: first 0x6a record where sleepState >= 1
    const firstAsleep = primarySleepRecords.find((r) => r.sleepState >= 1);
    const latencyMin = firstAsleep
      ? Math.max(0, Math.min(90, Math.round((firstAsleep.ts - bedtimeMs) / 60000)))
      : 10;

    // Overnight HR & HRV summary from 0x5d (5-min clean averages within primary sleep window)
    let lowestHrBpm: number | null = null;
    let lowestHrTimeMs: number | null = null;
    let avgHrBpm: number | null = null;
    let avgHrvMs: number | null = null;
    let peakHrvMs: number | null = null;
    if (primaryVitals.length > 0) {
      let minPt = primaryVitals[0];
      for (const v of primaryVitals) {
        if (v.bpm < minPt.bpm) minPt = v;
      }
      lowestHrBpm = minPt.bpm;
      lowestHrTimeMs = minPt.ts;
      avgHrBpm = Math.round(primaryVitals.reduce((s, v) => s + v.bpm, 0) / primaryVitals.length);
      // Exclude final wake-up artifact (within 10 min of wakeTimeMs) from overnight peak HRV
      const asleepVitals = primaryVitals.filter((v) => v.ts <= wakeTimeMs - 10 * 60000);
      const hrvPool = asleepVitals.length >= 3 ? asleepVitals : primaryVitals;
      avgHrvMs = Math.round(hrvPool.reduce((s, v) => s + v.hrv, 0) / hrvPool.length);
      peakHrvMs = Math.max(...hrvPool.map((v) => v.hrv));
    }

    // Group primary 0x6a and 0x5d into 5-minute sleep epochs across [bedtimeMs, wakeTimeMs]
    const epochMs = 5 * 60000;
    const startBucket = Math.floor(bedtimeMs / epochMs) * epochMs;
    const endBucket = Math.floor((wakeTimeMs - (bounds ? 1 : 0)) / epochMs) * epochMs;
    const motionByBucket = new Map<number, { motionSum: number; asleepCount: number; total: number; breathVals: number[]; hrVals: number[] }>();
    for (const r of primarySleepRecords) {
      const k = Math.floor(r.ts / epochMs) * epochMs;
      const b = motionByBucket.get(k) || { motionSum: 0, asleepCount: 0, total: 0, breathVals: [], hrVals: [] };
      b.motionSum += r.motion;
      if (r.sleepState >= 1) b.asleepCount += 1;
      b.total += 1;
      if (r.breath > 0) b.breathVals.push(r.breath);
      if (r.hr > 0) b.hrVals.push(r.hr);
      motionByBucket.set(k, b);
    }

    const vitalByBucket = new Map<number, { bpm: number; hrv: number }>();
    for (const v of primaryVitals) {
      const k = Math.floor(v.ts / epochMs) * epochMs;
      vitalByBucket.set(k, { bpm: v.bpm, hrv: v.hrv });
    }

    const nightBaseHr = lowestHrBpm ?? restingHr ?? 52;
    const nightAvgHrv = avgHrvMs ?? hrvRmssd ?? 65;

    const hypnogram: Array<{ ts: number; stage: SleepStage }> = [];
    const stageMins = { deep: 0, light: 0, rem: 0, awake: 0 };
    let restlessBuckets = 0;
    let sleepBuckets = 0;

    for (let t = startBucket; t <= endBucket; t += epochMs) {
      const mb = motionByBucket.get(t);
      const vb = vitalByBucket.get(t);
      const progress = (t - startBucket) / Math.max(epochMs, endBucket - startBucket);
      const isFirstEpoch = t === startBucket;

      let stage: SleepStage;
      if (!mb && !vb) {
        // Account for internal missing epochs so stage totals sum exactly to timeInBedMin
        stage = 'awake';
      } else {
        const bpm = vb?.bpm ?? (mb && mb.hrVals.length > 0 ? Math.round(mb.hrVals.reduce((a, c) => a + c, 0) / mb.hrVals.length) : nightBaseHr + 4);
        const hrv = vb?.hrv ?? nightAvgHrv;
        const motionAvg = mb && mb.total > 0 ? mb.motionSum / mb.total : 0;

        if (isFirstEpoch || motionAvg >= 3.0 || bpm >= nightBaseHr + 16) {
          stage = 'awake';
        } else {
          sleepBuckets += 1;
          if (motionAvg >= 0.8) restlessBuckets += 1;
          // Calibrated sleep stage classification targeting realistic 15-25% Deep and 18-25% REM
          const deepThreshold = progress < 0.45 ? nightBaseHr + 2.5 : nightBaseHr + 1.0;
          const remHrThreshold = progress > 0.25 ? nightBaseHr + 3.5 : nightBaseHr + 6.5;
          if (progress < 0.65 && motionAvg < 0.2 && bpm <= deepThreshold && hrv >= nightAvgHrv * 0.90) {
            stage = 'deep';
          } else if (motionAvg < 0.45 && ((bpm >= remHrThreshold && bpm <= nightBaseHr + 14) || (progress > 0.35 && hrv >= nightAvgHrv * 1.08))) {
            stage = 'rem';
          } else {
            stage = 'light';
          }
        }
      }

      hypnogram.push({ ts: t, stage });
      stageMins[stage] += 5;
    }

    // Light 1-step smoothing to remove isolated 5-min flicker inside long stages
    for (let i = 1; i < hypnogram.length - 1; i++) {
      if (hypnogram[i - 1].stage === hypnogram[i + 1].stage && hypnogram[i].stage !== hypnogram[i - 1].stage && hypnogram[i].stage !== 'awake') {
        stageMins[hypnogram[i].stage] -= 5;
        hypnogram[i].stage = hypnogram[i - 1].stage;
        stageMins[hypnogram[i].stage] += 5;
      }
    }

    if (bounds) {
      // Count only the part of the first and last five-minute epochs in bed.
      const leading = Math.round((bedtimeMs - startBucket) / 60000);
      const trailing = hypnogram.length * 5 - timeInBedMin - leading;
      stageMins[hypnogram[0].stage] -= leading;
      stageMins[hypnogram[hypnogram.length - 1].stage] -= trailing;
      hypnogram[0].ts = bedtimeMs;
    }
    const durationMin = stageMins.deep + stageMins.light + stageMins.rem;
    const accountedTimeInBedMin = durationMin + stageMins.awake;
    const efficiencyPct = Math.max(0, Math.min(100, Math.round((durationMin / Math.max(5, accountedTimeInBedMin)) * 100)));
    const restfulnessPct = sleepBuckets > 0
      ? Math.max(0, Math.min(100, Math.round(((sleepBuckets - restlessBuckets) / sleepBuckets) * 100)))
      : 90;

    // Match sleep onset latency exactly to leading awake epochs in hypnogram
    let leadingAwakeEpochs = 0;
    for (const pt of hypnogram) {
      if (pt.stage === 'awake') leadingAwakeEpochs += 1;
      else break;
    }
    const alignedLatencyMin = leadingAwakeEpochs > 0
      ? Math.min(timeInBedMin, leadingAwakeEpochs * 5 - (bounds ? Math.round((bedtimeMs - startBucket) / 60000) : 0))
      : Math.max(5, latencyMin);

    // Oura-style Sleep Score (0 – 100)
    const durScore = Math.min(1, durationMin / 450) * 35; // 7h30m = full 35 pts
    const effScore = Math.min(1, efficiencyPct / 92) * 20;
    const deepPct = durationMin > 0 ? stageMins.deep / durationMin : 0;
    const remPct = durationMin > 0 ? stageMins.rem / durationMin : 0;
    const deepScore = Math.min(1, deepPct / 0.18) * 15;
    const remScore = Math.min(1, remPct / 0.22) * 15;
    const restScore = (restfulnessPct / 100) * 10;
    const latencyScore = alignedLatencyMin >= 5 && alignedLatencyMin <= 25 ? 5 : 3;
    const score = Math.max(25, Math.min(100, Math.round(durScore + effScore + deepScore + remScore + restScore + latencyScore)));
    const scoreStatus = score >= 85 ? 'Optimal' : (score >= 70 ? 'Good' : (score >= 55 ? 'Fair' : 'Pay Attention'));

    sleep = {
      score,
      scoreStatus,
      durationMin,
      timeInBedMin: accountedTimeInBedMin,
      efficiencyPct,
      latencyMin: alignedLatencyMin,
      restfulnessPct,
      bedtimeMs,
      wakeTimeMs,
      lowestHrBpm,
      lowestHrTimeMs,
      avgHrBpm,
      avgHrvMs,
      peakHrvMs,
      phases: stageMins,
      totalEpochs: hypnogram.length,
      hypnogram,
      overnightVitals: primaryVitals,
    };
  } else {
    const totalSleepEpochs = sleepPhaseCounts.deep + sleepPhaseCounts.light + sleepPhaseCounts.rem + sleepPhaseCounts.awake;
    if (sleepDurationMin > 0 || totalSleepEpochs > 0) {
      const dur = sleepDurationMin || Math.round((totalSleepEpochs - sleepPhaseCounts.awake) * 0.5);
      sleep = {
        score: Math.min(100, Math.round((dur / 450) * 85)),
        scoreStatus: dur >= 420 ? 'Optimal' : 'Good',
        durationMin: dur,
        timeInBedMin: dur,
        efficiencyPct: 90,
        latencyMin: 10,
        restfulnessPct: 90,
        bedtimeMs: null,
        wakeTimeMs: null,
        lowestHrBpm: restingHr,
        lowestHrTimeMs: null,
        avgHrBpm: heartRate?.avg ?? null,
        avgHrvMs: hrvRmssd,
        peakHrvMs: hrvRmssd,
        phases: sleepPhaseCounts,
        totalEpochs: totalSleepEpochs,
        hypnogram: [],
        overnightVitals: [],
      };
    }
  }

  const breathing = reportedBreath === null && options?.ring5 && sleep?.bedtimeMs != null && sleep.wakeTimeMs != null
    ? estimateBreathing(beatPackets.sort((a, b) => a.ts - b.ts), sleep.bedtimeMs, sleep.wakeTimeMs)
    : null;
  const breathAvg = reportedBreath ?? breathing?.rate ?? null;
  const breathSource = reportedBreath !== null ? 'ring' : breathing ? 'ibi-estimate' : null;


  // Also detect any evening sleep onset (>= 8:00 PM on selectedDate) so daytime HR/zones exclude evening sleep
  const eveningSleepStart = (() => {
    const eve = rows
      .filter((r) => r.tag === '0x6a')
      .map((r) => (ringBootMs !== null && r.ring_ts > 0 ? ringBootMs + r.ring_ts * 100 : r.event_time_ms))
      .filter((ms) => ms >= nextMidnightMs - 4 * 3600000)
      .sort((a, b) => a - b);
    return eve.length >= 20 ? eve[0] : null;
  })();

  const isInAnySleep = (ts: number): boolean => {
    if (sleep?.bedtimeMs != null && sleep?.wakeTimeMs != null && ts >= sleep.bedtimeMs && ts <= sleep.wakeTimeMs) return true;
    if (eveningSleepStart !== null && ts >= eveningSleepStart) return true;
    return false;
  };

  // Neighbor-consistent HR artifact rejection + time-weighted daily/awake/sleep HR stats
  hrSeries.sort((a, b) => a.ts - b.ts);
  const motionByMin = new Map<number, number>();
  for (const m of motionEvents) {
    const k = Math.floor(m.ts / 60000);
    motionByMin.set(k, Math.max(motionByMin.get(k) ?? 1.0, m.estMet));
  }
  const cleanHrSeries = hrSeries.filter((pt, i) => {
    if (pt.bpm < 41 || pt.bpm > 185) return false;
    const prev = i > 0 ? hrSeries[i - 1].bpm : pt.bpm;
    const next = i < hrSeries.length - 1 ? hrSeries[i + 1].bpm : pt.bpm;
    const met = motionByMin.get(Math.floor(pt.ts / 60000)) ?? 1.0;
    // Reject impossible spikes during sleep (> 105 bpm while asleep & still)
    if (isInAnySleep(pt.ts) && (pt.bpm > 105 || pt.max > 115) && met < 2.0) return false;
    // Reject isolated optical spike > 30 bpm above both neighbors while sedentary (< 2.0 MET)
    if (met < 2.0 && pt.bpm - prev > 30 && pt.bpm - next > 30) return false;
    return true;
  }).map((pt) => {
    // Clamp per-packet max/min if asleep so overnight hourly buckets never show 173 bpm glitches
    if (isInAnySleep(pt.ts) && pt.max > 105) {
      return { ...pt, max: Math.min(pt.max, pt.bpm + 6) };
    }
    return pt;
  });

  // Time-weighted 5-minute HR buckets so 500 sleep readings/hr don't drown out 25 awake readings/hr
  const hr5mBuckets = new Map<number, number[]>();
  const awake5mBuckets = new Map<number, number[]>();
  const sleep5mBuckets = new Map<number, number[]>();
  for (const pt of cleanHrSeries) {
    const k = Math.floor(pt.ts / 300000);
    const arr = hr5mBuckets.get(k) || [];
    arr.push(pt.bpm);
    hr5mBuckets.set(k, arr);
    const targetMap = isInAnySleep(pt.ts) ? sleep5mBuckets : awake5mBuckets;
    const tArr = targetMap.get(k) || [];
    tArr.push(pt.bpm);
    targetMap.set(k, tArr);
  }
  const bucketAvg = (m: Map<number, number[]>): number | null => {
    if (m.size === 0) return null;
    const meds = Array.from(m.values()).map((arr) => {
      const s = [...arr].sort((a, b) => a - b);
      return s[Math.floor(s.length / 2)];
    });
    return Math.round(meds.reduce((a, b) => a + b, 0) / meds.length);
  };
  const timeWeightedAvgHr = bucketAvg(hr5mBuckets);
  const awakeAvgHr = bucketAvg(awake5mBuckets);
  const sleepAvgHr = bucketAvg(sleep5mBuckets);
  const cleanRestingHr = sleep?.lowestHrBpm ?? restingHr;

  const cleanHeartRate = cleanHrSeries.length > 0
    ? {
        latest: cleanHrSeries[cleanHrSeries.length - 1].bpm,
        resting: cleanRestingHr,
        avg: timeWeightedAvgHr ?? Math.round(cleanHrSeries.reduce((a, b) => a + b.bpm, 0) / cleanHrSeries.length),
        awakeAvg: awakeAvgHr,
        sleepAvg: sleepAvgHr,
        min: cleanHrSeries.reduce((min, p) => Math.min(min, p.bpm), Infinity),
        max: cleanHrSeries.reduce((max, p) => Math.max(max, p.bpm), -Infinity),
        beatCount: cleanHrSeries.reduce((s, p) => s + p.beats, 0),
        series: full ? cleanHrSeries : cleanHrSeries.slice(-160),
      }
    : heartRate;

  // Smooth isolated single 30-second MET spikes and compute realistic Active Burn (>=2.0 MET above 1.5 baseline, awake only) & Vigorous (>=6.0 MET)
  for (let i = 1; i < motionEvents.length - 1; i++) {
    if (motionEvents[i - 1].estMet < 1.5 && motionEvents[i + 1].estMet < 1.5 && motionEvents[i].estMet > 3.5) {
      motionEvents[i].estMet = Number(((motionEvents[i - 1].estMet + motionEvents[i + 1].estMet) / 2 + 0.4).toFixed(2));
    }
  }
  activeKcalPerKg = 0;
  highIntensitySeconds = 0;
  let smoothedPeakMet = 1.0;
  for (const m of motionEvents) {
    if (m.estMet > smoothedPeakMet) smoothedPeakMet = m.estMet;
    if (isInAnySleep(m.ts)) continue;
    if (m.estMet >= 6.0) highIntensitySeconds += 30;
    // Only count active burn for genuine movement (>= 2.0 MET), subtracting 1.5 MET resting/desk floor
    if (m.estMet >= 2.0) {
      activeKcalPerKg += (((m.estMet - 1.5) * 3.5) / 200) * 0.5;
    }
  }
  for (const am of activityMets) {
    if (am.met > smoothedPeakMet) smoothedPeakMet = am.met;
  }
  peakMet = smoothedPeakMet;

  // Full-day BMR resting burn (Mifflin-St Jeor, default age 34) scaled to actual tracked span on partial days
  const bmrDailyKcal = 10 * profile.weightKg + 6.25 * profile.heightCm - 5 * 34 + 5;
  const nowMs = Date.now();
  const isTodaySelected = nowMs >= selectedMidnightMs && nowMs < nextMidnightMs;
  const dayEndMs = isTodaySelected ? nowMs : nextMidnightMs;
  let firstEventMs = rows.length ? Infinity : selectedMidnightMs;
  for (const r of rows) {
    const eventMs = ringBootMs !== null && r.ring_ts > 0 ? ringBootMs + r.ring_ts * 100 : r.event_time_ms;
    if (eventMs < firstEventMs) firstEventMs = eventMs;
  }
  // If data for this day starts > 2 hours after midnight (e.g. first setup day Dec 13 at 2:30pm), don't credit pre-wear hours
  const effectiveStartMs = firstEventMs - selectedMidnightMs > 2 * 3600000 ? firstEventMs : selectedMidnightMs;
  const elapsedHours = Math.max(0.25, Math.min((nextMidnightMs - selectedMidnightMs) / 3600000, (dayEndMs - effectiveStartMs) / 3600000));
  const restingKcal = Math.round((bmrDailyKcal / 24) * elapsedHours);
  const activeKcal = Math.round(activeKcalPerKg * profile.weightKg);
  const totalKcal = restingKcal + activeKcal;
  // Ring 5 emits detailed 0x47 events only for moving windows. Count
  // quiet 0x6b windows as coverage without inventing activity or steps.
  const quietWindows = packedMotion.filter(m => m.level === 0 && m.ts >= selectedMidnightMs && m.ts < dayEndMs).length;
  const motionCoveragePct = Math.min(100, Math.round((((motionEvents.length + quietWindows) * 0.5) / Math.max(1, elapsedHours * 60)) * 100));

  // Nightly sleep-only median skin temp (>= 85°F on-finger readings only)
  const sleepTemps = sleep?.bedtimeMs != null && sleep?.wakeTimeMs != null
    ? tempSeries.filter((t) => t.ts >= sleep!.bedtimeMs! && t.ts <= sleep!.wakeTimeMs!)
    : [];
  let nightlyMedianTempF: number | null = null;
  if (sleepTemps.length > 0) {
    const s = sleepTemps.map((t) => t.maxF).sort((a, b) => a - b);
    nightlyMedianTempF = Number(s[Math.floor(s.length / 2)].toFixed(1));
  }
  const latestTemp = tempSeries.length > 0 ? tempSeries[tempSeries.length - 1] : null;
  const heightM = profile.heightCm / 100;
  const estDistanceMiles = Number(((totalSteps * heightM * 0.43) / 1609.344).toFixed(2));

  // WHOOP-style logarithmic Day Strain (0.0 – 21.0) using awake-only HRR (Karvonen) zones with fixed maxHr = 186
  // Separates confirmed tagged workouts ("Workout Strain") from everyday non-workout life ("Ambient Strain")
  const maxHrEst = 186;
  const zoneRhr = cleanRestingHr ?? 52;
  const hrr = Math.max(60, maxHrEst - zoneRhr);

  const rawActivityRows = (options?.activities || []).slice().sort((a, b) => a.start_ms - b.start_ms);
  const confirmedRows = rawActivityRows.filter((a) => (a.status || 'confirmed') === 'confirmed');
  const dismissedRows = rawActivityRows.filter((a) => a.status === 'dismissed');

  const isInConfirmedActivity = (ts: number): boolean =>
    confirmedRows.some((a) => ts >= a.start_ms && ts <= a.end_ms);

  // Build 1-minute median HR buckets (awake only)
  const awakeMinuteHr = new Map<number, number>();
  if (cleanHrSeries.length > 0) {
    const minuteBuckets = new Map<number, number[]>();
    for (const pt of cleanHrSeries) {
      if (isInAnySleep(pt.ts)) continue;
      const minKey = Math.floor(pt.ts / 60000);
      const arr = minuteBuckets.get(minKey) || [];
      arr.push(pt.bpm);
      minuteBuckets.set(minKey, arr);
    }
    for (const [minKey, bpms] of minuteBuckets.entries()) {
      const sorted = bpms.sort((a, b) => a - b);
      awakeMinuteHr.set(minKey, sorted[Math.floor(sorted.length / 2)]);
    }
  }

  const computeHrWindowStats = (startMs: number, endMs: number) => {
    const zones: HRZones = { z1: 0, z2: 0, z3: 0, z4: 0, z5: 0 };
    let cardio = 0;
    const bpms: number[] = [];
    for (const [minKey, bpm] of awakeMinuteHr.entries()) {
      const ts = minKey * 60000;
      if (ts < startMs - 30000 || ts > endMs + 30000) continue;
      bpms.push(bpm);
      const hrrPct = (bpm - zoneRhr) / hrr;
      if (hrrPct >= 0.85) { cardio += 8.0; zones.z5 += 1; }
      else if (hrrPct >= 0.70) { cardio += 5.0; zones.z4 += 1; }
      else if (hrrPct >= 0.60) { cardio += 2.5; zones.z3 += 1; }
      else if (hrrPct >= 0.50) { cardio += 1.0; zones.z2 += 1; }
      else { zones.z1 += 1; }
    }
    const avgHrBpm = bpms.length > 0 ? Math.round(bpms.reduce((a, b) => a + b, 0) / bpms.length) : null;
    const maxHrBpm = bpms.length > 0 ? Math.max(...bpms) : null;
    return { zones, cardio, avgHrBpm, maxHrBpm };
  };

  // Evaluate each confirmed tagged activity separately
  const confirmedActivities: ConfirmedActivitySummary[] = [];
  let workoutLoad = 0;
  let workoutKcal = 0;
  let workoutMinutes = 0;
  let workoutCardioLoad = 0;
  let workoutVigorousLoad = 0;
  let workoutPeakMetLoad = 0;

  for (const act of confirmedRows) {
    const meta = getActivityMeta(act.activity_type);
    const intMult = INTENSITY_MULTIPLIERS[act.intensity] ?? 1.0;
    const durationMin = Number(Math.max(1, (act.end_ms - act.start_ms) / 60000).toFixed(1));
    const wins = motionEvents.filter((m) => m.ts >= act.start_ms && m.ts <= act.end_ms);
    const hrStats = computeHrWindowStats(act.start_ms, act.end_ms);

    const obsKcal = Math.round(
      wins.reduce((s, m) => s + (m.estMet >= 2.0 ? (((m.estMet - 1.5) * 3.5) / 200) * 0.5 : 0), 0) * profile.weightKg
    );
    const obsSteps = wins.reduce((s, m) => s + m.estSteps, 0);
    const obsHighSec = wins.reduce((s, m) => s + (m.estMet >= 6.0 ? 30 : m.highIntensity), 0);
    const obsAvgMet = wins.length > 0 ? wins.reduce((s, m) => s + m.estMet, 0) / wins.length : 0;
    const obsPeakMet = wins.length > 0 ? Math.max(...wins.map((m) => m.estMet)) : 0;

    // For sports where ring accelerometers undercount (strength, cycling, rowing, surfing, HIIT, etc.)
    // or when the ring was taken off during the session, apply a conservative physiological floor
    const effectiveMet = meta.defaultMet * intMult;
    const floorKcal = meta.undercountedByRing || wins.length < Math.max(2, durationMin * 0.5)
      ? Math.round(((Math.max(0, effectiveMet - 1.5) * 3.5) / 200) * durationMin * profile.weightKg * 0.72)
      : 0;
    const actActiveKcal = Math.max(obsKcal, floorKcal);
    const actAvgMet = Number(Math.max(obsAvgMet, meta.undercountedByRing ? effectiveMet * 0.75 : obsAvgMet || effectiveMet * 0.7).toFixed(1));
    const actPeakMet = Number(Math.max(obsPeakMet, actAvgMet).toFixed(1));

    const actVigMin = obsHighSec / 60;
    const baseKcalLoad = actActiveKcal * 0.65;
    const baseVigLoad = actVigMin * 10.0;
    const baseCardioLoad = hrStats.cardio * 3.0;
    const basePeakLoad = Math.max(0, actPeakMet - 3.0) * 6;
    const actRawLoad = Number(
      ((baseKcalLoad + baseVigLoad + baseCardioLoad + basePeakLoad) * meta.strainMultiplier * (intMult >= 1 ? 0.85 + 0.15 * intMult : intMult)).toFixed(1)
    );
    const actStrain = strainFromLoad(actRawLoad);

    workoutLoad += actRawLoad;
    workoutKcal += actActiveKcal;
    workoutMinutes += durationMin;
    workoutCardioLoad += baseCardioLoad;
    workoutVigorousLoad += baseVigLoad;
    workoutPeakMetLoad = Math.max(workoutPeakMetLoad, basePeakLoad);

    confirmedActivities.push({
      id: act.id,
      dayKey: act.day_key,
      startMs: act.start_ms,
      endMs: act.end_ms,
      durationMin,
      activityType: meta.type,
      title: act.title || meta.label,
      category: meta.category,
      intensity: act.intensity || 'moderate',
      strainScore: actStrain,
      rawLoad: actRawLoad,
      activeKcal: actActiveKcal,
      avgMet: actAvgMet,
      peakMet: actPeakMet,
      estSteps: obsSteps,
      highIntensitySec: obsHighSec,
      avgHrBpm: hrStats.avgHrBpm,
      maxHrBpm: hrStats.maxHrBpm,
      hrZoneMinutes: hrStats.zones,
      notes: act.notes ?? null,
      source: act.source || 'ios',
    });
  }

  // Compute overall HR zones (for parity with get_daytime_stress_and_zones) AND ambient-only load
  const hrZoneMinutes: HRZones = { z1: 0, z2: 0, z3: 0, z4: 0, z5: 0 };
  let totalCardioLoad = 0;
  let ambientCardioLoad = 0;
  for (const [minKey, bpm] of awakeMinuteHr.entries()) {
    const ts = minKey * 60000;
    const inWorkout = isInConfirmedActivity(ts);
    const hrrPct = (bpm - zoneRhr) / hrr;
    let pts = 0;
    if (hrrPct >= 0.85) { pts = 8.0; hrZoneMinutes.z5 += 1; }
    else if (hrrPct >= 0.70) { pts = 5.0; hrZoneMinutes.z4 += 1; }
    else if (hrrPct >= 0.60) { pts = 2.5; hrZoneMinutes.z3 += 1; }
    else if (hrrPct >= 0.50) { pts = 1.0; hrZoneMinutes.z2 += 1; }
    else { hrZoneMinutes.z1 += 1; }
    totalCardioLoad += pts;
    if (!inWorkout) ambientCardioLoad += pts;
  }

  // Ambient (non-workout) movement calories & vigorous time
  let ambientActiveKcalPerKg = 0;
  let ambientHighSec = 0;
  let ambientPeakMet = 1.0;
  for (const m of motionEvents) {
    if (isInAnySleep(m.ts) || isInConfirmedActivity(m.ts)) continue;
    if (m.estMet > ambientPeakMet) ambientPeakMet = m.estMet;
    if (m.estMet >= 6.0) ambientHighSec += 30;
    if (m.estMet >= 2.0) {
      ambientActiveKcalPerKg += (((m.estMet - 1.5) * 3.5) / 200) * 0.5;
    }
  }
  const ambientKcal = Math.round(ambientActiveKcalPerKg * profile.weightKg);
  const ambientVigMin = ambientHighSec / 60;
  const ambientKcalLoad = Number((ambientKcal * 0.65).toFixed(1));
  const ambientVigLoad = Number((ambientVigMin * 10.0).toFixed(1));
  const ambientCardioWeighted = Number((ambientCardioLoad * 3.0).toFixed(1));
  const ambientPeakLoad = Number((Math.max(0, ambientPeakMet - 3.0) * 6).toFixed(1));
  const ambientLoad = Number((ambientKcalLoad + ambientVigLoad + ambientCardioWeighted + ambientPeakLoad).toFixed(1));

  // Combine Workout + Ambient into authoritative Day totals
  const finalActiveKcal = confirmedActivities.length > 0 ? ambientKcal + workoutKcal : activeKcal;
  const finalTotalKcal = restingKcal + finalActiveKcal;
  const activeKcalLoad = Number((finalActiveKcal * 0.65).toFixed(1));
  const vigorousLoad = Number(((highIntensitySeconds / 60) * 10.0).toFixed(1));
  const cardioLoadWeighted = Number((totalCardioLoad * 3.0).toFixed(1));
  const peakMetLoad = Number((Math.max(0, peakMet - 3.0) * 6).toFixed(1));
  const rawStrainLoad = confirmedActivities.length > 0
    ? Number((workoutLoad + ambientLoad).toFixed(1))
    : Number((activeKcalLoad + vigorousLoad + cardioLoadWeighted + peakMetLoad).toFixed(1));
  const strainScore = rows.length > 0 ? strainFromLoad(rawStrainLoad) : 0.0;
  const workoutStrainScore = strainFromLoad(workoutLoad);
  const ambientStrainScore = strainFromLoad(ambientLoad);
  const strainLevel =
    strainScore >= 18 ? 'All Out'
    : strainScore >= 14 ? 'Strenuous'
    : strainScore >= 10 ? 'Moderate'
    : strainScore >= 6 ? 'Light'
    : 'Restorative';

  // Detect ALL contiguous effort bouts (>= 2.5 MET or >= 5s high intensity, bridging <= 2.5 min gaps) — uncapped!
  const effortBouts: Array<{
    startMs: number;
    endMs: number;
    durationMin: number;
    peakMet: number;
    avgMet: number;
    estSteps: number;
    estKcal: number;
    highIntensitySec: number;
  }> = [];
  {
    const activeWins = motionEvents.filter((m) => !isInAnySleep(m.ts) && (m.estMet >= 2.5 || m.highIntensity >= 5));
    let cur: typeof activeWins = [];
    const flushBout = () => {
      if (cur.length < 2) { cur = []; return; }
      const startMs = cur[0].ts;
      const endMs = cur[cur.length - 1].ts + 30000;
      const durationMin = Number((Math.max(0.5, (endMs - startMs) / 60000)).toFixed(1));
      const bPeakMet = Number(Math.max(...cur.map((m) => m.estMet)).toFixed(1));
      const bAvgMet = Number((cur.reduce((s, m) => s + m.estMet, 0) / cur.length).toFixed(1));
      const bSteps = cur.reduce((s, m) => s + m.estSteps, 0);
      const bHighSec = cur.reduce((s, m) => s + m.highIntensity, 0);
      const bKcal = Math.round(
        cur.reduce((s, m) => s + (m.estMet >= 2.0 ? ((Math.max(0, m.estMet - 1.5) * 3.5) / 200) * 0.5 : 0), 0) * profile.weightKg
      );
      effortBouts.push({ startMs, endMs, durationMin, peakMet: bPeakMet, avgMet: bAvgMet, estSteps: bSteps, estKcal: bKcal, highIntensitySec: bHighSec });
      cur = [];
    };
    for (const w of activeWins) {
      if (cur.length > 0 && w.ts - cur[cur.length - 1].ts > 150000) {
        flushBout();
      }
      cur.push(w);
    }
    flushBout();
  }

  // Automatic Activity Detection (AAD): cluster sustained movement + elevated HR windows (bridging <= 4 min rest gaps)
  // Excludes any window overlapping an already confirmed or dismissed activity.
  const detectedActivities: DetectedActivityCandidate[] = [];
  {
    const overlapRatio = (s1: number, e1: number, s2: number, e2: number): number => {
      const inter = Math.max(0, Math.min(e1, e2) - Math.max(s1, s2));
      const minDur = Math.max(1, Math.min(e1 - s1, e2 - s2));
      return inter / minDur;
    };

    const signalWins = motionEvents.filter((m) => {
      if (isInAnySleep(m.ts)) return false;
      if (m.estMet >= 2.5 || m.highIntensity >= 5) return true;
      const hr = awakeMinuteHr.get(Math.floor(m.ts / 60000));
      return hr != null && (hr - zoneRhr) / hrr >= 0.52;
    });

    let cur: typeof signalWins = [];
    const flushCandidate = () => {
      if (cur.length < 4) { cur = []; return; }
      const startMs = cur[0].ts;
      const endMs = cur[cur.length - 1].ts + 30000;
      const durationMin = Number(((endMs - startMs) / 60000).toFixed(1));
      const cPeakMet = Number(Math.max(...cur.map((m) => m.estMet)).toFixed(1));
      const cAvgMet = Number((cur.reduce((s, m) => s + m.estMet, 0) / cur.length).toFixed(1));
      const cSteps = cur.reduce((s, m) => s + m.estSteps, 0);
      const cHighSec = cur.reduce((s, m) => s + (m.estMet >= 6.0 ? 30 : m.highIntensity), 0);
      const cKcal = Math.round(
        cur.reduce((s, m) => s + (m.estMet >= 2.0 ? (((m.estMet - 1.5) * 3.5) / 200) * 0.5 : 0), 0) * profile.weightKg
      );
      const hrStats = computeHrWindowStats(startMs, endMs);
      const z2Plus = hrStats.zones.z2 + hrStats.zones.z3 + hrStats.zones.z4 + hrStats.zones.z5;
      const z3Plus = hrStats.zones.z3 + hrStats.zones.z4 + hrStats.zones.z5;
      const activeDensity = (cur.length * 0.5) / Math.max(1, durationMin);

      // High-signal workout detection (zero rest-day spam):
      // Require sustained active effort (>= 10 min & >= 45 kcal, or >= 8 min intense effort with >= 35 kcal & high MET/HR)
      const isQualifying =
        activeDensity >= 0.30 &&
        ((durationMin >= 10.0 && cKcal >= 45) ||
          (durationMin >= 8.0 && cKcal >= 35 && (cPeakMet >= 5.5 || z2Plus >= 4 || z3Plus >= 2)));

      const alreadyHandled =
        confirmedRows.some((a) => overlapRatio(startMs, endMs, a.start_ms, a.end_ms) >= 0.35) ||
        dismissedRows.some((a) => overlapRatio(startMs, endMs, a.start_ms, a.end_ms) >= 0.35);

      if (isQualifying && !alreadyHandled) {
        const stepsPerMin = cSteps / Math.max(1, durationMin);
        const rhythmicRatio = cur.filter((m) => m.rhythmicGait).length / Math.max(1, cur.length);
        const highRatio = cur.filter((m) => m.estMet >= 5.0 || m.highIntensity >= 5).length / Math.max(1, cur.length);

        let suggestedType = 'other';
        if (stepsPerMin >= 110 && cAvgMet >= 5.2) suggestedType = 'running';
        else if (stepsPerMin >= 65 && cAvgMet >= 3.8 && cPeakMet < 6.8) suggestedType = 'hiking';
        else if (stepsPerMin >= 50 && rhythmicRatio >= 0.5 && cAvgMet < 4.5) suggestedType = 'walking';
        else if (cPeakMet >= 6.2 && highRatio >= 0.25 && stepsPerMin < 95) suggestedType = 'hiit';
        else if (cAvgMet >= 4.0 && stepsPerMin < 75 && cHighSec >= 30) suggestedType = 'rowing';
        else if (cAvgMet >= 3.0 && stepsPerMin < 55) suggestedType = 'strength_training';

        const meta = getActivityMeta(suggestedType);
        const candLoad = Number(
          (cKcal * 0.65 + (cHighSec / 60) * 10.0 + hrStats.cardio * 3.0 + Math.max(0, cPeakMet - 3.0) * 6).toFixed(1)
        );
        const confidence: 'high' | 'medium' =
          durationMin >= 12 || cKcal >= 65 || cPeakMet >= 5.5 || z3Plus >= 3 ? 'high' : 'medium';

        detectedActivities.push({
          candidateKey: `${startMs}-${endMs}`,
          startMs,
          endMs,
          durationMin,
          suggestedType: meta.type,
          suggestedTitle: meta.label,
          confidence,
          strainScore: strainFromLoad(candLoad),
          estKcal: cKcal,
          avgMet: cAvgMet,
          peakMet: cPeakMet,
          estSteps: cSteps,
          highIntensitySec: cHighSec,
          avgHrBpm: hrStats.avgHrBpm,
          maxHrBpm: hrStats.maxHrBpm,
          hrZoneMinutes: hrStats.zones,
        });
      }
      cur = [];
    };

    for (const w of signalWins) {
      // Bridge up to 4-minute rest intervals between sets / intervals
      if (cur.length > 0 && w.ts - cur[cur.length - 1].ts > 240000) {
        flushCandidate();
      }
      cur.push(w);
    }
    flushCandidate();
  }

  // Unified Daily Readiness (0 – 100) using sleep-only HRV, sleep lowest HR, nightly median temp (±5 cap), and sleep duration
  const readinessHrv = sleep?.avgHrvMs ?? null;
  const readinessRhr = sleep?.lowestHrBpm ?? null;
  let readinessScore = 80;
  let hrvImpact = 0;
  let rhrImpact = 0;
  let tempImpact = 0;
  let sleepImpact = 0;
  if (readinessHrv !== null) {
    if (readinessHrv >= 65) hrvImpact = 7;
    else if (readinessHrv >= 45) hrvImpact = 2;
    else hrvImpact = -10;
    readinessScore += hrvImpact;
  }
  if (readinessRhr !== null) {
    if (readinessRhr <= 55) rhrImpact = 5;
    else if (readinessRhr <= 65) rhrImpact = 1;
    else if (readinessRhr >= 74) rhrImpact = -8;
    readinessScore += rhrImpact;
  }
  const baselineDaysAvailable = options?.priorSleepNights ?? 0;
  const isCalibratingReadiness = options?.priorSleepNights !== undefined && baselineDaysAvailable < 7;
  const daysUntilCalibrated = Math.max(0, 7 - baselineDaysAvailable);

  if (nightlyMedianTempF !== null && !isCalibratingReadiness) {
    if (nightlyMedianTempF >= 99.5 || nightlyMedianTempF <= 88.0) tempImpact = -4;
    else tempImpact = 2;
    readinessScore += tempImpact;
  }
  if (sleep && sleep.durationMin > 0) {
    if (sleep.durationMin >= 420) sleepImpact = 6;
    else if (sleep.durationMin < 330) sleepImpact = -10;
    readinessScore += sleepImpact;
  }
  readinessScore = Math.max(20, Math.min(100, readinessScore));
  const readinessStatus = readinessScore >= 82 ? 'Optimal' : (readinessScore >= 68 ? 'Good' : 'Pay Attention');

  return {
    selectedDate,
    availableDates,
    totalEvents: rows.length,
    allTimeEvents,
    maxRingTs,
    tagCounts,
    dayStrain: {
      score: strainScore,
      max: 21.0,
      level: strainLevel,
      breakdown: {
        rawLoad: rawStrainLoad,
        activeKcalLoad,
        vigorousLoad,
        cardioLoad: cardioLoadWeighted,
        peakMetLoad,
        workoutLoad: Number(workoutLoad.toFixed(1)),
        ambientLoad,
        workoutStrainScore,
        ambientStrainScore,
        workoutKcal,
        ambientKcal,
        workoutMinutes: Number(workoutMinutes.toFixed(1)),
        maxHrEst,
        hrZoneMinutes,
        effortBouts,
        totalEffortBouts: effortBouts.length,
        truncated: false,
      },
    },
    activities: confirmedActivities,
    detectedActivities,
    readiness: {
      score: isCalibratingReadiness ? null : readinessScore,
      provisionalScore: readinessScore,
      status: isCalibratingReadiness ? 'Calibrating' : readinessStatus,
      isCalibrating: isCalibratingReadiness,
      baselineDaysAvailable,
      daysUntilCalibrated,
      factors: {
        baseScore: 80,
        hrvImpact,
        rhrImpact,
        tempImpact,
        sleepImpact,
      },
    },
    timeline: options?.timeline ? chartTimeline(cleanHrSeries, motionEvents, tempSeries,
                                                options.timeline.start, options.timeline.end) : undefined,
    // Preserve the dashboard caps. Health exports need the whole day and
    // a stable device tick for each reading inside a packed packet.
    daytime: daytimeWindows(selectedMidnightMs, isInAnySleep, hr5mBuckets, motionEvents,
                            packedMotion, sleepSignals, [...confirmedActivities, ...detectedActivities], nextMidnightMs),
    health: options?.health ? {
      pulse: uniqueReadings(cleanHrSeries.map(p => ({tick: p.sampleTick ?? p.ringTs, ts: p.ts, value: p.bpm}))),
      steps: uniqueReadings(motionEvents.filter(p => p.estSteps > 0).map(p => ({tick: p.ringTs, ts: p.ts, value: p.estSteps}))),
    } : undefined,
    heartRate: cleanHeartRate,
    hrvRmssd: readinessHrv,
    spo2Avg,
    breathAvg,
    breathSource,
    breathWindows: breathing?.windows ?? null,
    sleep,
    latestTemp,
    nightlyMedianTempF,
    tempSeries: full ? tempSeries : tempSeries.slice(-160),
    packedMotion: full ? packedMotion : packedMotion.slice(-240),
    packedTemperature: full ? packedTemperature : packedTemperature.slice(-240),
    motionCount: motionEvents.length,
    motionCoveragePct,
    isPartialDay: isTodaySelected || elapsedHours < 18 || motionCoveragePct < 70,
    motionEvents: full ? motionEvents : motionEvents.slice(-240),
    activityMets: full ? activityMets : activityMets.slice(-120),
    totalSteps,
    estDistanceMiles,
    activeSeconds,
    highIntensitySeconds,
    peakMet: Number(peakMet.toFixed(1)),
    restingKcal,
    bmrFullDayKcal: Math.round(bmrDailyKcal),
    trackedHours: Number(elapsedHours.toFixed(1)),
    eveningSleepStartMs: eveningSleepStart,
    activeKcal: finalActiveKcal,
    totalKcal: finalTotalKcal,
    stateTransitions: full ? stateTransitions : stateTransitions.slice(-40),
  };
}
