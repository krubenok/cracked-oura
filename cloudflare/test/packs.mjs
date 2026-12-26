import assert from 'node:assert/strict';

// Mix pre-migration packets with new ones at the same tick, on the same
// date, and across midnight. Everything here is synthetic and local.
export async function testPacks({ db, request, at, midnight, status, worker }) {
  const ringId = '0x93';
  const upload = (events, offset = 0, extra = status) =>
    request('/api/ingest', { ringId, tzOffsetMin: offset, status: extra, events });
  const query = '/api/state?ringId=' + ringId + '&tz=0&date=2026-03-08';
  const previous = at(0x5d, 3000, [60, 55, 61, 54, 62, 53]);
  const sameDay = at(0x47, 6300, [30, 1, 0, 0, 158, 10]);
  const newSleep = at(0x5d, 12000, [65, 54, 64, 53, 64, 52]);
  const change = at(0x47, 6300, [30, 1, 0, 0, 158, 15]);
  const late = at(0x47, 6200, [30, 1, 0, 0, 158, 9]);
  const old = [previous, sameDay];
  for (const event of old) {
    await db
      .prepare('INSERT INTO ring_events(ring_id,tag,ring_ts,event_time_ms,day_key,hex) VALUES (?,?,?,?,?,?)')
      .bind(
        ringId,
        event.tag,
        event.ringTs,
        event.eventTimeMs,
        new Date(event.eventTimeMs).toISOString().slice(0, 10),
        event.hex
      )
      .run();
  }
  const before = await request(query);
  assert.equal(before.summary.totalEvents, 1);
  assert.equal(before.summary.allTimeEvents, 2);
  const mixed = [newSleep, previous, sameDay, change, change, late];
  const first = await upload(mixed);
  assert.equal(first.inserted, 3);
  assert.equal(first.totalEvents, 5);
  assert.equal(first.maxRingTs, 12000);
  const actual = await request(query + '&view=phone&health=1');
  assert.equal(actual.summary.motionCount, 3);
  assert.equal(actual.summary.totalEvents, 4);
  assert.equal(actual.recentCounts['2026-03-08'], 4);
  assert.equal(actual.recentCounts['2026-03-07'], 1);
  assert.equal(actual.summary.health.steps.length, 2); // unique Health tick, distinct raw bytes
  assert.equal(actual.summary.sleep.overnightVitals.length, 6);
  const next = await request('/api/state?ringId=' + ringId + '&tz=0&date=2026-03-09');
  assert.equal(next.summary.readiness.baselineDaysAvailable, 1);
  const replay = await upload(
    mixed.toReversed().map(e => ({ ...e, hex: e.hex.toUpperCase(), eventTimeMs: e.eventTimeMs - 1800000 })),
    480
  );
  assert.equal(replay.inserted, 0);
  assert.equal(replay.totalEvents, 5);
  const replayed = await request(query + '&view=phone&health=1');
  assert.equal(replayed.ring.lastSyncAt, actual.ring.lastSyncAt);
  assert.deepEqual(replayed.summary.health, actual.summary.health);
  assert.equal(
    await db.prepare('SELECT COUNT(*) AS n FROM ring_events WHERE ring_id=?').bind(ringId).first('n'),
    old.length
  );
  const cursor = await request(query + '&view=cursor');
  assert.equal(cursor.summary.allTimeEvents, 5);
  assert.equal(cursor.summary.maxRingTs, 12000);
  assert.equal(cursor.ring.id, ringId);
  assert.equal(cursor.tags, undefined);
  const empty = await request('/api/state?ringId=0x00&view=cursor');
  assert.deepEqual(empty.summary, { maxRingTs: 0, allTimeEvents: 0 });
  console.log('Legacy + new packets, cross-midnight sleep, changed replay clock, shared ticks and cursor passed');

  const tagRing = '0x94';
  const zero = { ...at(0x47, 0, [30, 0, 0, 0, 158, 8]), eventTimeMs: midnight + 30000, dayKey: '2026-03-08' };
  const upper = { ...change, tag: '0x4F' }; // preserve explicit source metadata
  const odd = { ringId: tagRing, events: [zero, upper], tzOffsetMin: 0, status };
  assert.equal((await request('/api/ingest', odd)).inserted, 2);
  assert.equal((await request('/api/ingest', odd)).inserted, 0);
  const roundtrip = await request('/api/state?ringId=' + tagRing + '&tz=0&date=2026-03-08&view=health');
  assert.equal(roundtrip.summary.tagCounts['0x4F'], 1);
  assert.equal(roundtrip.summary.totalEvents, 2);
  assert.equal(roundtrip.summary.health.steps.length, 1);
  const invalid = { ...late, hex: 'not a packet' };
  await request('/api/ingest', { ...odd, events: [newSleep, invalid] }, 'POST', 400);
  assert.equal((await request('/api/state?ringId=' + tagRing + '&view=cursor')).summary.allTimeEvents, 2);

  const explicit = await db
    .prepare('SELECT events FROM ring_packs WHERE ring_id=? AND clock_ms IS NULL ORDER BY position')
    .bind(tagRing)
    .all();
  assert.deepEqual(
    explicit.results.flatMap(r => JSON.parse(r.events)),
    [zero, upper].map(e => [e.tag, e.ringTs, e.eventTimeMs, e.hex])
  );

  // The entire unsigned tick and the longest one-byte length must round
  // trip, including leading zeroes within ticks and payloads.
  const wireRing = '0x96';
  const wire = [
    at(0x47, 0x80000001, [0, 0, 0, 0]),
    at(
      0x60,
      0xfffffff0,
      [...Array(251)].map((_, k) => k)
    ),
    at(0x80, 0xffffffff, [0, 1, 0, 255]),
  ];
  const binary = { ringId: wireRing, events: wire, tzOffsetMin: 0, status };
  assert.equal((await request('/api/ingest', binary)).inserted, 3);
  const frames = await db
    .prepare(
      "SELECT lower(hex(events)) AS frames FROM ring_packs WHERE ring_id=? AND typeof(events)='blob' ORDER BY position"
    )
    .bind(wireRing)
    .all();
  assert.equal(frames.results.map(r => r.frames).join(''), wire.map(e => e.hex).join(''));
  const redelivered = await request('/api/ingest', { ...binary, events: wire.toReversed() });
  assert.equal(redelivered.maxRingTs, 0xffffffff);
  assert.equal(redelivered.inserted, 0);
  console.log('Bit-exact packed frames, unsigned ticks, longest packet, and explicit metadata passed');

  // A better boot estimate can bring a previously next-day block across
  // midnight. Its stored first_ms must not hide it from the requested day.
  const shifted = '0x97';
  const midnightPacket = at(0x47, 6001, [30, 0, 0, 0, 158, 8]);
  const corrected = { ...at(0x47, 7000, [30, 0, 0, 0, 158, 12]), eventTimeMs: midnight + 99000 };
  const fetchShifted = day =>
    request('/api/state?view=phone&health=1&ringId=' + shifted + '&tz=0&date=2026-03-' + day);
  await request('/api/ingest', { ringId: shifted, events: [midnightPacket], tzOffsetMin: 0, status });
  assert.equal((await fetchShifted('08')).summary.totalEvents, 1);
  await request('/api/ingest', { ringId: shifted, events: [corrected], tzOffsetMin: 0, status });
  assert.equal((await fetchShifted('07')).summary.totalEvents, 1);
  assert.equal((await fetchShifted('08')).summary.totalEvents, 1);

  // Both requests see the same initial head. Hold the first batch until
  // the second reaches the commit, forcing the unique position conflict.
  const raceRing = '0x95';
  let unlock;
  let timeout;
  const barrier = new Promise((resolve, reject) => {
    unlock = resolve;
    timeout = setTimeout(() => reject(new Error('Second upload never reached the append')), 5000);
  });
  let commits = 0;
  const racingDB = {
    prepare: sql => db.prepare(sql),
    async batch(batch) {
      commits++;
      if (commits === 2) {
        clearTimeout(timeout);
        unlock();
      }
      if (commits === 1) await barrier;
      return db.batch(batch);
    },
  };
  const send = async (DB, events) => {
    const response = await worker.fetch(
      new Request('https://local.invalid/api/ingest', {
        method: 'POST',
        headers: { authorization: 'Bearer test' },
        body: JSON.stringify({ ringId: raceRing, events, tzOffsetMin: 0, status }),
      }),
      { DB, SYNC_TOKEN: 'test' }
    );
    const data = await response.json();
    assert.equal(response.status, 200, data.error);
    return data;
  };
  const pair = await Promise.all([send(racingDB, [late, sameDay]), send(racingDB, [late, change])]);
  assert.equal(commits, 3);
  assert.equal(
    pair.reduce((total, r) => total + r.inserted, 0),
    3
  );
  assert.equal((await send(db, [late, sameDay, change])).inserted, 0);
  const summary = (await request('/api/state?ringId=' + raceRing + '&tz=0&date=2026-03-08')).summary;
  assert.equal(summary.totalEvents, 3);
  assert.equal(summary.allTimeEvents, 3);
  assert.equal(
    await db.prepare('SELECT event_count FROM ring_pack_days WHERE ring_id=?').bind(raceRing).first('event_count'),
    3
  );
  const beforeFail = (await request('/api/state?ringId=' + raceRing + '&view=cursor')).summary;
  const brokenDB = {
    prepare: sql => db.prepare(sql),
    batch: batch => db.batch([...batch, db.prepare("INSERT INTO ring_pack_days VALUES('0x95','2026-03-08',1,'[]')")]),
  };
  await assert.rejects(send(brokenDB, [newSleep]), /UNIQUE constraint failed/);
  assert.deepEqual((await request('/api/state?ringId=' + raceRing + '&view=cursor')).summary, beforeFail);
  assert.equal(
    await db.prepare('SELECT event_count FROM ring_pack_days WHERE ring_id=?').bind(raceRing).first('event_count'),
    3
  );
  assert.equal((await send(db, [newSleep])).inserted, 1);
  console.log('Atomic rollback, forced concurrent append, late and zero-tick replay passed');

  // Simulate the outage mid-request on an older client that posted more
  // than one page. The next attempt can change page boundaries and order.
  const backlog = Array.from({ length: 645 }, (_, i) => at(0x47, 7000 + 150 * i, [30, 0, 0, 0, 158, 1]));
  const large = { ringId: '0x98', events: backlog, tzOffsetMin: 0, status };
  let batches = 0;
  const limit = {
    prepare: sql => db.prepare(sql),
    async batch(queries) {
      if (++batches === 2) throw new Error("D1_ERROR: Exceeded D1's daily row write limit");
      return db.batch(queries);
    },
  };
  const outage = await worker.fetch(
    new Request('https://local.invalid/api/ingest', {
      method: 'POST',
      headers: { authorization: 'Bearer test' },
      body: JSON.stringify(large),
    }),
    { DB: limit, SYNC_TOKEN: 'test' }
  );
  assert.equal(outage.status, 503);
  const notice = await outage.json();
  assert.equal(notice.error, 'D1_DAILY_LIMIT');
  assert.equal(Date.parse(outage.headers.get('retry-after')), notice.resetAt);
  assert.equal(notice.resetAt % 86400000, 0);
  const progress = () => request('/api/state?ringId=0x98&view=cursor');
  assert.equal((await progress()).summary.allTimeEvents, 320);
  const resumed = await request('/api/ingest', { ...large, events: backlog.toReversed() });
  assert.equal(resumed.inserted, 325);
  assert.equal(resumed.totalEvents, 645);
  assert.equal((await request('/api/ingest', large)).inserted, 0);
  assert.equal((await progress()).summary.maxRingTs, backlog.at(-1).ringTs);
  const recap = await request('/api/state?ringId=0x98&date=2026-03-08&tz=0&view=phone&health=1');
  assert.equal(recap.summary.totalEvents, 645);
  assert.equal(recap.summary.health.steps.length, 645);
  console.log('Mid-upload quota interruption and reordered retry preserve exactly one copy of each packet');
}
