// Require positive evidence of quiet wear. Missing motion packets aren't rest.
export function daytimeWindows(
  midnight: number, asleep: (t: number) => boolean,
  pulse: Map<number, number[]>, motion: {ts: number; estMet: number}[],
  packed: {ts: number; level: number}[], sleepSignals: number[],
  workouts: {startMs: number; endMs: number}[], end = midnight + 86400000,
) {
  const unit = 300000;
  const bucket = (t: number) => Math.floor(t / unit);
  const quiet = new Map<number, Set<number>>();
  const moving = new Set<number>();
  function sample(ts: number, still: boolean) {
    const key = bucket(ts);
    if (!still) { moving.add(key); return; }
    if (!quiet.has(key)) quiet.set(key, new Set());
    quiet.get(key)!.add(Math.floor(ts / 30000));
  }
  for (const m of motion) sample(m.ts, m.estMet < 1.5);
  for (const m of packed) sample(m.ts, m.level === 0);
  const eligible = (t: number) => t >= midnight && t < end &&
    !asleep(t) && !asleep(t + unit - 1) &&
    !workouts.some(w => w.startMs < t + unit && w.endMs + 900000 > t);
  const signals = new Set(sleepSignals.map(bucket));
  const starts = [...signals].sort((a,b) => a-b).filter(k => {
    const t = k * unit;
    return t >= end - 15*3600000 && t < end - 4*3600000 && eligible(t) && !moving.has(k);
  });
  const naps: {start: number; minutes: number}[] = [];
  for (let i = 0; i < starts.length;) {
    let j = i+1;
    while (j < starts.length && starts[j] === starts[j-1]+1) j++;
    const minutes = (j-i)*5;
    if (minutes >= 20 && minutes <= 120) naps.push({start: starts[i]*unit, minutes});
    i = j;
  }
  const quietPulse: number[] = [];
  for (const [k, values] of pulse) {
    if (!eligible(k*unit) || moving.has(k) || signals.has(k) || (quiet.get(k)?.size ?? 0) < 5) continue;
    const sorted = [...values].sort((a,b) => a-b);
    quietPulse.push(sorted[Math.floor(sorted.length/2)]);
  }
  return { naps, quietPulse };
}

export function uniqueReadings(values: {tick: number; ts: number; value: number}[]) {
  const seen = new Set<number>();
  return values.filter(({tick}) => {
    if (tick <= 0 || seen.has(tick)) return false;
    seen.add(tick);
    return true;
  });
}
