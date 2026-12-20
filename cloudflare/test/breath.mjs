import assert from 'node:assert/strict';
import { estimateBreathing, unpackIbis } from '../src/ring5.ts';

export function signal(rate, minutes = 30, baseline = 850) {
  let ts = 0, seed = 37;
  const packets = [];
  while (ts < minutes * 60000) {
    const intervals = [];
    for (let i = 0; i < 6; ++i) {
      seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0;
      const wave = rate == null ? seed/2**31 - 1 : Math.sin(2*Math.PI*rate*ts/60000);
      const ms = Math.round(baseline + 60*wave);
      intervals.push(ms);
      ts += ms;
    }
    const b = Buffer.alloc(14);
    intervals.forEach((ms, i) => {
      b[i] = ms >> 3;
      b[i+6] = ms & 1;
      b[12 + (i>>2)] |= ((ms >> 1) & 3) << (6 - 2*(i & 3));
    });
    assert.deepEqual(unpackIbis(b), intervals);
    packets.push({ ts, intervals, b });
  }
  return packets;
}

for (const rate of [10, 13.5, 18, 22]) {
  assert.equal(estimateBreathing(signal(rate), 0, 1800000)?.rate, rate);
}
for (const invalid of [
  [], signal(0), signal(null), signal(14, 10),
  signal(14).filter((_, i) => i%10 < 5),
  signal(14).map(p => ({ ...p, intervals: [0, ...p.intervals.slice(1)] })),
  signal(14).map((p,i) => ({ ...p, ts: i*100 })),
]) assert.equal(estimateBreathing(invalid, 0, 1800000), null);
console.log('Beat interval packing, respiratory signals, missing data, noise and timing rejection passed');
