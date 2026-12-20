// Rings without 0x6a can still produce an overnight summary via 0x5d.
// Use the same six-pair minimum and 18:00–15:00 local window as the decoder.
export async function priorSleepNights(db: D1Database, ringId: string, selectedDate: string, tzOffsetMin: number) {
  const { results } = await db.prepare(
    `SELECT day_key, sleep FROM event_days
     WHERE ring_id = ? AND day_key < ? AND sleep != '[]' ORDER BY day_key DESC`
  ).bind(ringId, selectedDate).all<{day_key: string; sleep: string}>();
  const rows = results.flatMap(({day_key, sleep}) =>
    (JSON.parse(sleep) as [string,number,string][]).map(([tag,event_time_ms,hex]) => ({tag,day_key,event_time_ms,hex})));
  const nights = new Set<string>();
  const counts = new Map<string, number>();
  for (const row of rows) {
    if (row.tag === '0x6a') {
      nights.add(row.day_key);
      continue;
    }
    const payload = row.hex.slice(12);
    if (!payload.length || payload.length % 4) continue;
    for (let i = 0; i < payload.length; i += 4) {
      const bpm = parseInt(payload.slice(i, i+2), 16);
      const hrv = parseInt(payload.slice(i+2, i+4), 16);
      if (!(bpm > 25 && bpm < 230 && hrv > 0 && hrv < 250)) continue;
      const localMs = row.event_time_ms - tzOffsetMin * 60000 - ((payload.length-i)/4 - 1) * 300000;
      const hour = new Date(localMs).getUTCHours();
      if (hour >= 15 && hour < 18) continue;
      const night = new Date(localMs + 6 * 3600000).toISOString().slice(0,10);
      if (night >= selectedDate) continue;
      const count = (counts.get(night) ?? 0) + 1;
      counts.set(night, count);
      if (count >= 6) nights.add(night);
    }
  }
  return nights.size;
}
