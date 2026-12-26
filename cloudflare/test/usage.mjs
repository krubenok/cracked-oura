import assert from 'node:assert/strict';

// Measure actual D1 rows scanned rather than counting requests. Use the
// production handler with a small adapter to include first() query metadata.
export async function measureReads(db, bundle) {
  const worker = (await import('data:text/javascript;base64,' + Buffer.from(bundle).toString('base64'))).default;
  let reads = 0, writes = 0, windows = 0;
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
    prepare: sql => {
      if (sql.includes('FROM event_pages')) windows++;
      return wrap(db.prepare(sql));
    },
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
  assert.ok(ingestWrites <= 6, `40 new events cost ${ingestWrites} writes`);
  assert.ok(retryWrites === 0, `Replay cost ${retryWrites} writes`);
  const legacyRetry = {
    tzOffsetMin:480, events:Array.from({length:320},(_,n)=>{
      const i = 2000+n;
      return {tag:'0x46', ringTs:i, eventTimeMs:1772928000000+i*100, dayKey:'2026-03-08',
        hex:'460a'+i.toString(16).padStart(8,'0')+'900c900c900c'};
    })
  };
  reads = writes = 0;
  assert.equal((await call('ingest',legacyRetry)).inserted,0);
  assert.equal(writes,0);
  assert.ok(reads < 1000,'Scanned history on legacy replay: '+reads);
  console.log('Legacy 320-packet replay', {reads,writes});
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
  const widget = await call('state?view=widget&tz=0');
  reads = writes = 0;
  const unchanged = await worker.fetch(new Request('https://example.org/api/state?view=widget&tz=0&knownDay=' +
    widget.day + '&since=' + widget.lastSyncAt,{headers:{authorization:'Bearer sample'}}),env);
  assert.equal(unchanged.status,204);
  assert.equal(await unchanged.text(),'');
  assert.ok(reads <= 2 && writes === 0);
  console.log('Unchanged widget poll', {reads,writes});
  const rollover = await call('state?view=widget&tz=0&knownDay=2020-01-01&since='+widget.lastSyncAt);
  assert.equal(rollover.day,widget.day);
  console.log('D1 rows on synthetic 8,403-event history', {beforeMeta, oldDates, oldHistory, initialReads, warmReads, ingestReads, retryReads, ingestWrites, retryWrites});
  if (process.argv.includes('--budget')) {
    const {measureBudget} = await import('./budget.mjs');
    await measureBudget({
      db,
      call,
      reset: () => { reads = writes = 0; },
      measured: () => ({reads,writes}),
      poll: async (ring,day,since) => {
        const url = 'https://example.org/api/state?view=widget&tz=0&ringId='+ring+'&knownDay='+day+'&since='+since;
        const result = await worker.fetch(new Request(url,{headers:{authorization:'Bearer sample'}}),env);
        assert.equal(result.status,204);
      },
    });
  }

  // A quiet heartbeat confirms freshness periodically. An immediate
  // redelivery or a missing status payload shouldn't rewrite anything.
  const ping = {ringId:'heartbeat',events:[],status:{name:'Oura Ring 5',batteryLevel:80,onCharger:true}};
  await call('ingest',ping);
  reads = writes = 0;
  await call('ingest',ping);
  await call('ingest',{ringId:ping.ringId,events:[]});
  assert.equal(writes,0);
  await db.prepare('UPDATE ring_status SET last_sync_at=NULL WHERE ring_id=?').bind(ping.ringId).run();
  await call('ingest',ping);
  assert.equal(writes,1);
  await call('ingest',{...ping,status:{batteryLevel:75}});
  assert.equal(writes,2);
  const synced = (await call('state?ringId='+ping.ringId)).ring;
  assert.ok(synced.lastSyncAt);
  assert.equal(synced.name,ping.status.name);
  assert.equal(synced.advFlags.onCharger,true);
  assert.equal(synced.battery.level,75);
  console.log('Suppressed duplicate heartbeats, freshness and partial status updates passed');

  // A week of rolling counters and full-size series. The MCP summary
  // requests must reuse the phone's cache without truncating detail tools.
  const ringId = 'trend-test';
  const today = Math.floor(Date.now()/86400000)*86400000;
  const start = today-6*86400000;
  const days = Array.from({length:7},(_,i)=>new Date(start+i*86400000).toISOString().slice(0,10));
  const status = {name:'Oura Ring 5'};
  for (let day=0;day<days.length;day++) {
    const events = Array.from({length:300},(_,i)=>{
      const tick = day*864000+1+i*200;
      const frame = Buffer.from([0x5d,6,0,0,0,0,70,48]);
      frame.writeUInt32LE(tick,2);
      return {tag:'0x5d',ringTs:tick,eventTimeMs:start+tick*100,dayKey:days[day],hex:frame.toString('hex')};
    });
    await call('ingest',{ringId,status,events,tzOffsetMin:0});
  }
  const phoneDays = [];
  for(const date of days) {
    phoneDays.push((await call('state?view=phone&tz=0&ringId='+ringId+'&date='+date)).summary);
  }
  const tool = async (name,args={})=>{
    const req = new Request('https://example.org/mcp',{
      method:'POST', headers:{authorization:'Bearer local-mcp'},
      body: JSON.stringify({jsonrpc:'2.0',id:1,method:'tools/call',params:{name,arguments:{tz_offset_min:0,...args}}}),
    });
    const r = await worker.fetch(req,{...env,RING_ID:ringId,MCP_TOKEN:'local-mcp'});
    const data = await r.json();
    assert.equal(r.status,200);
    assert.equal(data.error,undefined,JSON.stringify(data.error));
    assert.equal(data.result.isError,false);
    return data.result.structuredContent;
  };
  reads = writes = windows = 0;
  const trends = await tool('get_multi_day_trends',{days:7});
  assert.deepEqual(trends.daily.map(d=>d.date),days);
  assert.deepEqual(trends.daily.map(d=>d.totalEvents),phoneDays.map(d=>d.totalEvents));
  assert.deepEqual(trends.daily.map(d=>d.readiness),phoneDays.map(d=>d.readiness));
  assert.equal(windows,0);
  assert.equal(writes,0);
  assert.ok(reads<150);
  console.log('MCP weekly report on phone-cached days', {reads,writes,windows});
  assert.deepEqual((await tool('get_daily_summary',{date:days[2]})).summary,trends.daily[2]);
  assert.equal(windows,0);
  const detail = await tool('get_heart_rate_timeline',{date:days[2],limit:1000});
  assert.equal(windows,1);
  assert.equal(detail.timeline.length,300);
  const brief = await tool('get_fitness_context_brief',{days:7});
  assert.equal(brief.daysTracked,7);
  assert.equal(windows,2);
  const shifted = await tool('get_daily_summary',{date:days[1],tz_offset_min:420});
  const shiftedPhone = await call('state?view=phone&tz=420&ringId='+ringId+'&date='+days[1]);
  assert.equal(shifted.summary.totalEvents,shiftedPhone.summary.totalEvents);
  assert.equal(shifted.summary.heartRate.beatCount,shiftedPhone.summary.heartRate.beatCount);
  console.log('Full MCP timeline, single decode for fitness brief and local day agreement passed');
}
