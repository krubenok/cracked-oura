// Rings without 0x6a can still produce an overnight summary via 0x5d.
// Use the same six-pair minimum and 18:00–15:00 local window as the decoder.
export async function priorSleepNights(db: D1Database, ringId: string, selectedDate: string, tzOffsetMin: number,
                                      calibrationOnly = false) {
  const nights = new Set<string>();
  const counts = new Map<string, number>();
  // The phone and widgets only distinguish 0...6 prior nights from a
  // calibrated score. Page past sparse nights without loading years of blobs.
  const pageSize = calibrationOnly ? 8 : 64;
  let before = selectedDate;
  while (true) {
    // Read each log by primary key and merge matching dates before
    // moving the cursor. A night can span the storage cutover itself.
    const { results } = await db.prepare(
      "SELECT * FROM (SELECT day_key,sleep FROM event_days WHERE ring_id=? AND day_key<? AND sleep!='[]' ORDER BY day_key DESC LIMIT ?) " +
      "UNION ALL SELECT * FROM (SELECT day_key,sleep FROM ring_pack_days WHERE ring_id=? AND day_key<? AND sleep!='[]' ORDER BY day_key DESC LIMIT ?) " +
      "ORDER BY day_key DESC"
    ).bind(ringId,before,pageSize,ringId,before,pageSize).all<{day_key:string;sleep:string}>();
    const days = [...new Set(results.map(r=>r.day_key))].slice(0,pageSize);
    const last = days.at(-1);
    for (const {day_key, sleep} of results) {
      if (last && day_key < last) break;
      const packets = JSON.parse(sleep) as [string, number, string][];
      for (const [tag, time, hex] of packets) {
        if (tag === '0x6a') {
          nights.add(day_key);
          continue;
        }
        const payload = hex.slice(12);
        if (!payload.length || payload.length % 4) continue;
        for (let i = 0; i < payload.length; i += 4) {
          const bpm = parseInt(payload.slice(i, i+2), 16);
          const hrv = parseInt(payload.slice(i+2, i+4), 16);
          if (!(bpm > 25 && bpm < 230 && hrv > 0 && hrv < 250)) continue;
          const localMs = time - tzOffsetMin * 60000 - ((payload.length-i)/4 - 1) * 300000;
          const hour = new Date(localMs).getUTCHours();
          if (hour >= 15 && hour < 18) continue;
          const night = new Date(localMs + 6 * 3600000).toISOString().slice(0,10);
          if (night >= selectedDate || nights.has(night)) continue;
          const count = (counts.get(night) ?? 0) + 1;
          counts.set(night, count);
          if (count >= 6) nights.add(night);
        }
      }
      if (calibrationOnly && nights.size >= 7) return 7;
    }
    if (!last || days.length < pageSize) return nights.size;
    before = last;
  }
}
