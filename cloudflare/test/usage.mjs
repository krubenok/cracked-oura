import assert from 'node:assert/strict';

// Measure actual D1 rows scanned rather than counting requests. Use the
// production handler with a small adapter to include first() query metadata.
export async function measureReads(db, bundle) {
  const worker = (await import('data:text/javascript;base64,' + Buffer.from(bundle).toString('base64'))).default;
  let reads = 0, writes = 0;
  const count = result => { reads += result.meta.rows_read; writes += result.meta.rows_written; return result; };
  function wrap(stmt) {
    return {
      stmt,
      bind: (...args) => wrap(stmt.bind(...args)),
      all: async () => count(await stmt.all()),
      run: async () => count(await stmt.run()),
      first: async key => {
        const row = count(await stmt.all()).results[0];
        return (key ? row?.[key] : row) ?? null;
      },
    };
  }
  const DB = {
    prepare: sql => wrap(db.prepare(sql)),
    batch: async stmts => (await db.batch(stmts.map(s => s.stmt))).map(count),
  };
  const env = {DB, RING_ID: 'test', SYNC_TOKEN: 'sample'};
  const call = async (path, body) => {
    const response = await worker.fetch(new Request('https://example.org/api/' + path, {
      headers: {authorization:'Bearer sample'}, method:body ? 'POST' : 'GET', body:JSON.stringify(body),
    }), env);
    const value = await response.json();
    assert.equal(response.status, 200, value.error);
    return value;
  };
  await db.prepare(`WITH RECURSIVE sample(i) AS (
    SELECT 1 UNION ALL SELECT i+1 FROM sample WHERE i < 8403
  ) INSERT INTO ring_events (ring_id,tag,ring_ts,event_time_ms,day_key,hex)
    SELECT 'test','0x46',i,1772928000000+i*100,'2026-03-08',printf('460a%08x900c900c900c',i) FROM sample`).run();
  const oldMeta = 'SELECT COUNT(*) as total, COALESCE(MAX(ring_ts),0) as max_ts FROM ring_events WHERE ring_id = ?';
  const beforeMeta = (await db.prepare(oldMeta).bind('test').all()).meta.rows_read;
  const oldDates = (await db.prepare('SELECT DISTINCT day_key FROM ring_events WHERE ring_id = ? ORDER BY day_key').bind('test').all()).meta.rows_read;
  const oldHistory = (await db.prepare('SELECT tag, ring_ts, event_time_ms, day_key, hex FROM ring_events WHERE ring_id = ? AND day_key = ? ORDER BY ring_ts ASC').bind('test','2026-03-08').all()).meta.rows_read;
  const path = 'state?date=2026-03-08&tz=0';
  const initial = await call(path);
  assert.equal(initial.summary.totalEvents, 8403);
  const initialReads = reads;
  reads = 0;
  const warm = await call(path);
  assert.equal(warm.summary.allTimeEvents, 8403);
  assert.equal(warm.summary.totalEvents, 8403);
  const warmReads = reads;
  assert.ok(warmReads < 100);
  const batch = {tzOffsetMin:0,events:Array.from({length:40}, (_,i) => ({
    tag:'0x46',ringTs:8404+i,eventTimeMs:1772928000000+(8404+i)*100,
    dayKey:'2026-03-08',hex:'460a'+(8404+i).toString(16).padStart(8,'0')+'900c900c900c',
  }))};
  reads = 0;
  writes = 0;
  const reply = await call('ingest',batch);
  assert.equal(reply.inserted,40);
  assert.equal(reply.totalEvents,8443);
  const ingestReads = reads;
  const ingestWrites = writes;
  writes = 0;
  assert.ok(ingestReads < 500);
  reads = 0;
  assert.equal((await call('ingest',batch)).inserted,0);
  const retryReads = reads;
  const retryWrites = writes;
  assert.ok(ingestWrites <= 90, `40 new events cost ${ingestWrites} writes`);
  assert.ok(retryWrites <= 5, `Replay cost ${retryWrites} writes`);
  const state = await call(path);
  assert.equal(state.summary.totalEvents,8443);
  assert.equal(state.summary.allTimeEvents,8443);
  assert.equal(state.summary.maxRingTs,8443);
  const late = { ...batch.events[0], ringTs:1, tag:'0x47', hex:'4706010000000102' };
  await Promise.all([call('ingest', {tzOffsetMin:0,events:[late]}), call('ingest', {tzOffsetMin:0,events:[late]})]);
  const after = await call(path);
  assert.equal(after.summary.totalEvents,8444);
  assert.equal(after.summary.maxRingTs,8443);
  assert.equal(after.summary.allTimeEvents,8444);
  console.log('D1 rows on synthetic 8,403-event history', {beforeMeta, oldDates, oldHistory, initialReads, warmReads, ingestReads, retryReads, ingestWrites, retryWrites});
}
