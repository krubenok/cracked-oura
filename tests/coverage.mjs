// Local-only consistency check. Print aggregate counts and timing agreement,
// never raw frames, device identifiers, timestamps or biometric readings.
import {readFileSync} from 'node:fs';
import assert from 'node:assert/strict';
import {unpackRing5} from '../cloudflare/src/ring5.ts';

const frames = new Set();
const tags = {};
const windows = [];
const motion = [];
const temperatures = [];
const channels = [];
const heartIntervals = [], summaries = [];
for (const line of readFileSync(process.argv[2] ?? 'oura-events.jsonl', 'utf8').split('\n')) {
  if (!line.trim()) continue;
  const {hex} = JSON.parse(line);
  const buf = Buffer.from(hex, 'hex');
  assert.ok(buf.length >= 6 && buf[1] === buf.length - 2, 'Malformed event length');
  assert.ok(!frames.has(hex), 'Duplicate event');
  frames.add(hex);
  const tag = buf[0], ts = buf.readUInt32LE(2) * 100, payload = buf.subarray(6);
  const key = '0x' + tag.toString(16);
  tags[key] = 1 + (tags[key] ?? 0);
  if (tag === 0x47 && payload.length >= 4) windows.push({ts, seconds: payload[0] & 31});
  if (tag === 0x46 && payload.length === 6) channels.push({ts, first: payload.readUInt16LE(0)});
  if (tag === 0x60 && payload.length === 14) {
    for (let i = 0; i < 6; i++) {
      const extra = (payload[12 + (i >> 2)] >> (6 - 2*(i & 3))) & 3;
      const ms = (payload[i] << 3) | (extra << 1) | (payload[6+i] & 1);
      if (ms >= 340 && ms <= 1450) heartIntervals.push({ts, ms});
    }
  }
  if (tag === 0x5d && payload.length % 2 === 0) {
    for (let i = 0; i < payload.length; i+=2) {
      if (payload[i] > 25 && payload[i] < 230) {
        summaries.push({ts: ts - (payload.length - i - 2) / 2 * 300000, bpm:payload[i]});
      }
    }
  }
  const packed = unpackRing5(tag, payload, ts);
  if (packed?.kind === 'motion') motion.push(...packed.samples);
  if (packed?.kind === 'temperature') temperatures.push(...packed.samples);
}

function align(records, reference, tolerance, check) {
  const sorted = reference.slice().sort((a,b) => a.ts - b.ts);
  let pos = 0, aligned = 0, agreed = 0;
  for (const row of records.slice().sort((a,b) => a.ts - b.ts)) {
    const delta = i => Math.abs(row.ts - sorted[i].ts);
    while (pos + 1 < sorted.length && delta(pos+1) < delta(pos)) pos++;
    if (!sorted.length || delta(pos) > tolerance) continue;
    aligned++;
    if (check(row, sorted[pos])) agreed++;
  }
  return { total: records.length, aligned, agreed };
}
console.log('Unique length-checked events', frames.size, tags);
console.log('Moving windows matching 0x47 within 6.5 seconds',
  align(motion.filter(m => m.level > 0), windows, 6500, (_,w) => w.seconds > 0));
console.log('Detailed motion windows matching a nonzero packed level',
  align(windows, motion, 6500, (_,m) => m.level > 0));
console.log('Channel one within 0.1 C of nearest packed sample',
  align(channels, temperatures, 16000, (c,t) => Math.abs(c.first - Math.round(t.celsius*100)) <= 10));

// Compare two streams recorded by the same ring. This checks clock alignment,
// not absolute accuracy. Exclude sparse windows and large interval outliers.
function median(xs) {
  const sorted = xs.slice().sort((a,b) => a-b);
  const mid = sorted.length >> 1;
  return sorted.length % 2 ? sorted[mid] : (sorted[mid-1] + sorted[mid]) / 2;
}
const errors = [];
heartIntervals.sort((a,b) => a.ts - b.ts);
let start = 0;
for (const {ts,bpm} of summaries.sort((a,b) => a.ts - b.ts)) {
  while (start < heartIntervals.length && heartIntervals[start].ts <= ts-300000) start++;
  const beats = [];
  for (let j=start; j<heartIntervals.length && heartIntervals[j].ts<=ts; j++) beats.push(heartIntervals[j].ms);
  if (beats.length < 120) continue;
  const mid = median(beats);
  const stable = beats.filter(ms => Math.abs(ms-mid) < 200);
  if (!stable.length) continue;
  const estimate = 60000 * stable.length / stable.reduce((a,b) => a+b,0);
  errors.push(Math.abs(estimate-bpm));
}
if (errors.length) console.log('Five-minute comparisons', errors.length, 'median absolute BPM difference', median(errors).toFixed(2));
