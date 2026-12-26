import assert from 'node:assert/strict';

// Local D1 only. Charge the complete Worker route, including metadata,
// status writes, the day cache and both indexes. No production credentials.
export async function measureBudget({ db, call, reset, measured, poll }) {
  const status = { name: 'Oura Ring 5', firmware: '2.2.14', batteryLevel: 78 };
  const midnight = Math.floor(Date.now() / 86400000) * 86400000;
  const today = new Date(midnight).toISOString().slice(0, 10);
  function packet(i, interval = 60) {
    const tick = interval * i + 1;
    const at = midnight + 100 * tick;
    const payload = Buffer.alloc(20, 100 + (i % 17));
    payload[0] = 0x60;
    payload[1] = 18;
    payload.writeUInt32LE(tick, 2);
    return {
      tag: '0x60',
      ringTs: tick,
      eventTimeMs: at,
      dayKey: new Date(at).toISOString().slice(0, 10),
      hex: payload.toString('hex'),
    };
  }
  const emit = (ringId, events, offset = 0) => call('ingest', { ringId, status, events, tzOffsetMin: offset });
  const load = (ring, view) => call('state?tz=0&ringId=' + ring + '&view=' + view);
  const size = async () => {
    const result = await db.prepare('SELECT 1').run();
    return result.meta.size_after;
  };

  const daily = 'day-simulation';
  const startBytes = await size();
  reset();
  for (let i = 0; i < 48; i++) {
    const data = Array.from({ length: 300 }, (_, j) => packet(i * 300 + j));
    const reply = await emit(daily, data);
    assert.equal(reply.inserted, 300);
    assert.equal(reply.totalEvents, (i + 1) * 300);
    const phone = await load(daily, 'phone&health=1');
    assert.equal(phone.summary.totalEvents, reply.totalEvents);
    assert.equal(phone.summary.maxRingTs, data.at(-1).ringTs);
    assert.ok(phone.summary.health.pulse.length);
    const widget = await load(daily, 'widget');
    assert.equal(widget.day, today);
    await poll(daily, today, widget.lastSyncAt);
    // An identical transport replay must not count as another sync.
    assert.equal((await emit(daily, data)).inserted, 0);
  }
  const normal = measured();
  console.log('14,400 packets, 48 syncs + 48 replays, 48 phone, 48 widget and 48 unchanged checks', {
    ...normal,
    dayBytes: (await size()) - startBytes,
  });
  assert.ok(normal.reads < 20000, JSON.stringify(normal));
  assert.ok(normal.writes < 800, JSON.stringify(normal));

  const count = 59045;
  const backlog = Array.from({ length: count }, (_, i) => packet(i, 80));
  const run = async (ringId, pageSize, retry) => {
    reset();
    let accepted = 0;
    for (let i = 0; i < count; i += pageSize) {
      const events = backlog.slice(i, i + pageSize);
      const reply = await emit(ringId, events, retry ? 420 : 0);
      accepted += reply.inserted;
      assert.equal(reply.totalEvents, retry ? count : accepted);
    }
    assert.equal(accepted, retry ? 0 : count);
    const cursor = await load(ringId, 'cursor');
    assert.equal(cursor.summary.maxRingTs, backlog.at(-1).ringTs);
    assert.equal(cursor.summary.allTimeEvents, count);
    return measured();
  };
  const priorBytes = await size();
  const catchup = await run('phone-backlog', 320, false);
  const packedBytes = (await size()) - priorBytes;
  const replay = await run('phone-backlog', 277, true);
  console.log('59,045 packets in 320-record requests, then replay in 277s with a new time zone', {
    catchup,
    packedBytes,
    replay,
  });
  assert.ok(catchup.writes < 2000 && catchup.reads < 10000);
  assert.ok(replay.reads < 15000 && replay.writes === 0);
  const bridge = await run('bridge-backlog', 40, false);
  console.log('59,045 packets with older 40-record clients', bridge);
  assert.ok(bridge.writes < 10000 && bridge.reads < 40000);

  const stats = await db
    .prepare(
      'SELECT COUNT(*) AS blocks, SUM(packet_count) AS count, MAX(position+packet_count) AS total, ' +
        'MAX(length(events)) AS largest FROM ring_packs WHERE ring_id=?'
    )
    .bind('phone-backlog')
    .first();
  assert.equal(stats.count, count);
  assert.equal(stats.total, count);
  assert.ok(stats.largest <= 320 * 20);
  assert.equal(
    await db
      .prepare("SELECT SUM(length(events)) AS bytes FROM ring_packs WHERE ring_id=? AND typeof(events)='blob'")
      .bind('phone-backlog')
      .first('bytes'),
    count * 20
  );
  assert.equal(
    await db.prepare('SELECT count(*) FROM ring_events WHERE ring_id=?').bind('phone-backlog').first('count(*)'),
    0
  );
  assert.equal(
    await db
      .prepare('SELECT sum(event_count) AS n FROM ring_pack_days WHERE ring_id=?')
      .bind('phone-backlog')
      .first('n'),
    count
  );
  console.log('Block and calendar integrity', stats);
}
