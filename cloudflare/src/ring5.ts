// API 2.1.0, firmware 2.2.14. Times within a packed record are approximate.
// The ring clock advances in deciseconds with a little drift between packets.
export function unpackRing5(tag: number, payload: Uint8Array, endMs: number) {
  if (tag === 0x6b && payload.length === 14) {
    // One counter byte, then 52 two-bit motion levels, oldest first.
    // Aligned against 0x47 motion windows. Never count these as extra steps.
    const samples = Array.from({length: 52}, (_, i) => ({
      ts: endMs - (51 - i) * 30000,
      level: (payload[1 + (i >> 2)] >> (6 - 2 * (i & 3))) & 3,
    }));
    return { kind: 'motion' as const, sequence: payload[0], samples };
  }
  if (tag === 0x75 && payload.length > 0 && payload.length <= 14 && payload.length % 2 === 0) {
    const count = payload.length / 2;
    const samples = Array.from({length: count}, (_, i) => ({
      ts: endMs - (count - 1 - i) * 30000,
      celsius: (payload[2*i] | payload[2*i+1] << 8) / 100,
    }));
    return { kind: 'temperature' as const, samples };
  }
  return null;
}

// Six inter-beat intervals in milliseconds. The two low middle bits of each
// interval are packed into the last two bytes of the record.
export function unpackIbis(b: Uint8Array): number[] {
  return Array.from({length: 6}, (_, i) =>
    (b[i] << 3) | (((b[12 + (i >> 2)] >> (6 - 2*(i & 3))) & 3) << 1) | (b[6+i] & 1));
}

export type BeatPacket = { ts: number; intervals: number[] };

function median(xs: number[]) {
  const sorted = xs.slice().sort((a, b) => a - b);
  const mid = sorted.length >> 1;
  return (sorted[mid] + sorted[sorted.length - 1 - mid]) / 2;
}

// Experimental respiratory sinus arrhythmia estimate. Reject uncertain
// windows instead of assigning a rate to every sequence of beats.
function respiratoryPeak(beats: number[]) {
  const typical = median(beats);
  const mean = beats.reduce((a,b) => a+b, 0) / beats.length;
  if (beats.some(ms => Math.abs(ms - typical) > typical * 0.35)) return null;
  // Reconstruct elapsed time from the intervals. Bluetooth timestamps
  // describe batches, so their spacing cannot be used as beat spacing.
  const samples: number[] = [];
  let end = 0;
  for (let i = 1; i < beats.length; i++) {
    const start = end;
    end += beats[i];
    while (samples.length * 500 < end) {
      const fraction = (samples.length * 500 - start) / beats[i];
      samples.push(beats[i-1] + (beats[i] - beats[i-1]) * fraction - mean);
    }
  }
  const n = samples.length;
  for (let i = 0; i < n; i++) samples[i] *= 0.5 - 0.5 * Math.cos(2 * Math.PI * i / (n - 1));

  // Goertzel power at 0.5 breaths/min spacing. Stay below the effective
  // beat sampling limit, even though the interpolated series is at 2 Hz.
  const powers: number[] = [];
  let peak = 0, total = 0;
  for (let rate = 6; rate <= Math.min(30, 27000 / mean); rate += 0.5) {
    const coeff = 2 * Math.cos(2 * Math.PI * rate / 120);
    let a = 0, b = 0;
    for (const x of samples) {
      const next = x + coeff * a - b;
      b = a;
      a = next;
    }
    const power = a*a + b*b - coeff*a*b;
    total += power;
    if (power > powers[peak]) peak = powers.length;
    powers.push(power);
  }
  const rate = 6 + peak * 0.5;
  if (rate < 8 || rate > 28 || peak + 1 >= powers.length || 4*Math.sqrt(powers[peak])/n < 8) return null;
  const band = powers[peak-1] + powers[peak] + powers[peak+1];
  return band >= 0.45 * total ? rate : null;
}

export function estimateBreathing(packets: BeatPacket[], start: number, end: number) {
  const rates: number[] = [];
  let beats: number[] = [], elapsed = 0, last = 0, first = 0;
  for (const packet of packets) {
    if (packet.ts < start || packet.ts > end) continue;
    if (packet.ts - last > 15000 || packet.ts <= last) {
      beats = [];
      elapsed = 0;
    }
    last = packet.ts;
    for (const ms of packet.intervals) {
      if (!Number.isFinite(ms) || ms < 340 || ms > 1450) {
        beats = [];
        elapsed = 0;
        continue;
      }
      if (!beats.length) first = last;
      beats.push(ms);
      elapsed += ms;
      if (elapsed < 90000) continue;
      if (Math.abs(last - first - elapsed) < 15000) {
        const rate = respiratoryPeak(beats);
        if (rate !== null) rates.push(rate);
      }
      beats = [];
      elapsed = 0;
    }
  }
  if (rates.length < 12 || rates.length * 90000 < 0.1 * (end - start)) return null;
  const center = median(rates);
  const consistent = rates.filter(r => Math.abs(r - center) <= 2);
  if (consistent.length < 12 || consistent.length < rates.length * 0.7) return null;
  return { rate: Number(median(consistent).toFixed(1)), windows: consistent.length };
}
