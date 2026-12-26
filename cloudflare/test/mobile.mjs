import assert from 'node:assert/strict';
import { build } from 'esbuild';

export async function testMobile({mf, request, at, status, midnight}) {
  const { outputFiles } = await build({entryPoints: ['src/mobile.ts'], write:false, format:'esm', bundle:true});
  const {chartTimeline, sparsePulse} = await import('data:text/javascript;base64,' + Buffer.from(outputFiles[0].contents).toString('base64'));
  const point = (ts, bpm, beats) => ({ts, bpm, beats, min:bpm-1, max:bpm+1});
  const motion = ts => ({ts, estMet:2, estSteps:10, highIntensity:2, rhythmicGait:true});
  const temp = ts => ({ts, maxF:90});
  for (const hours of [23,24,25]) {
    const end = midnight + hours*3600000;
    const slots = [midnight-1, midnight, midnight+299999, end-1, end];
    const timeline = chartTimeline([point(end-1,100,1), point(midnight,60,3), point(midnight+299999,80,1), point(end,101,1)],
      slots.map(motion), slots.map(temp), midnight, end);
    assert.equal(timeline.pulse.length, 2);
    assert.deepEqual(timeline.pulse[0], {ts:midnight, count:4, sum:260, low:59, high:81});
    assert.equal(timeline.motion.length, 2);
    assert.equal(timeline.motion[0].steps, 20);
    assert.equal(timeline.motion[0].vigorous, 4);
    assert.equal(timeline.motion[1].gait, true);
    assert.equal(timeline.temperature.length, 2);
  }
  const sparse = sparsePulse([[-1,0], [0,1], [2,2], [300000,2], [300000,3], [600000,4]]
    .map(([ts,tick]) => ({ts,tick,value:65})), 0, 600000);
  assert.deepEqual(sparse.map(p => p.tick), [1,3]);

  const ringId = '0x91';
  const path = '/api/state?date=2026-03-08&tz=0&ringId=' + ringId;
  const events = Array.from({length: 360}, (_, i) => [
    at(0x5d, 6300 + i*300, [60+(i%4),50]), at(0x47,6301+i*300,[30,0,0,0,158,12])
  ]).flat();
  for (let i=0;i<events.length;i+=320) {
    await request('/api/ingest',{ringId, tzOffsetMin:0, events:events.slice(i,i+320), status});
  }
  const {summary: legacy} = await request(path+'&view=health');
  const phone = await request(path+'&view=phone&health=1');
  assert.equal(phone.recentCounts['2026-03-08'],events.length);
  const summary = phone.summary;
  assert.ok(legacy.health.pulse.length > 160);
  assert.equal(summary.timeline.pulse.length,37);
  assert.equal(summary.timeline.pulse[0].ts,midnight);
  assert.equal(summary.timeline.pulse.at(-1).ts,midnight + 10800000);
  assert.equal(summary.timeline.motion.reduce((sum,p) => sum+p.steps,0), legacy.totalSteps);
  assert.equal(summary.timeline.pulse.reduce((sum,p) => sum+p.count,0), legacy.health.pulse.length);
  assert.deepEqual(summary.health.steps,legacy.health.steps);
  assert.deepEqual(summary.health.pulse,legacy.health.pulse.filter((_,i) => i % 10 === 0));
  assert.equal(summary.heartRate.series.length,0);
  assert.equal(summary.motionEvents.length,0);
  assert.equal((await request(path+'&view=phone')).summary.health,undefined);
  assert.equal((await request(path+'&view=trends')).summary.timeline,undefined);
  assert.deepEqual((await request(path+'&view=trends&health=1')).summary.health,summary.health);
  const compact = await request(path+'&view=widget');
  assert.equal(compact.steps,summary.totalSteps);
  assert.equal(compact.day,'2026-03-08');
  assert.ok(JSON.stringify(compact).length<500);
  assert.equal(compact.hasData,true);
  assert.equal(compact.tags,undefined);
  assert.equal(compact.ring,undefined);
  assert.equal(compact.sleepScore,summary.sleep?.score ?? null);
  assert.equal((await request(path+'&view=widget&since='+compact.lastSyncAt+'&knownDay=2026-03-08')).day,'2026-03-08');
  for (const query of ['date=2026-02-29','date=malformed','tz=Infinity','view=phone&dayMinutes=0','view=phone&startOffset=-900']) {
    await request('/api/state?'+query, undefined,'GET',400);
  }
  console.log('Weighted full-day timelines, DST windows, phone/Health identity, compact widgets passed');

  const db = await mf.getD1Database('DB');
  const cache = () => db.prepare('SELECT revision FROM decoded_days WHERE ring_id=? AND day_key=?')
    .bind(ringId,'2026-03-08').first('revision');
  const initialRevision = await cache();
  assert.ok(initialRevision);
  assert.deepEqual((await request(path+'&view=health')).summary.health,legacy.health);
  assert.equal((await request(path)).summary.timeline,undefined);
  assert.equal((await request(path)).summary.health,undefined);
  const profile = {weightLbs:141,heightFeet:5,heightInches:7};
  await request('/api/profile',profile);
  const adjusted = (await request(path+'&view=phone')).summary;
  assert.notEqual(adjusted.activeKcal,summary.activeKcal);
  const afterWeight = await cache();
  assert.notEqual(afterWeight,initialRevision);
  const activity = (await request('/api/activities',{ringId,activityType:'running',tzOffsetMin:0,
    startMs:midnight + 1800000,endMs:midnight + 2000000,source:'ios'},'POST',201)).activity;
  assert.ok((await request(path+'&view=phone')).summary.activities.some(a=>a.id===activity.id));
  assert.notEqual(await cache(),afterWeight);
  await request('/api/activities/'+activity.id,undefined,'DELETE');
  assert.equal((await request(path+'&view=phone')).summary.activities.length,0);
  const beforeLate = await cache();
  const late = at(0x47, 7000,[30,0,0,0,158,16]);
  await request('/api/ingest',{ringId,events:[late],tzOffsetMin:0,status});
  assert.equal((await request(path+'&view=phone')).summary.totalEvents,events.length+1);
  assert.notEqual(await cache(),beforeLate);
  console.log('Private day cache, late records, profile and activity invalidation passed');

  // Only the newest 35 generated summaries for this ring remain cached.
  // Reopening an evicted day must still decode it from raw history.
  const cacheCount = ring=>db.prepare('SELECT COUNT(*) AS n FROM decoded_days WHERE ring_id=?').bind(ring).first('n');
  const others = await cacheCount('test');
  await db.prepare("WITH RECURSIVE d(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM d WHERE i<36) " +
    "INSERT INTO decoded_days SELECT ?,date('2026-03-08','+'||i||' days'),'test','{}','[]' FROM d").bind(ringId).run();
  const another = at(0x47,7001,[30,0,0,0,158,16]);
  await request('/api/ingest',{ringId,events:[another],tzOffsetMin:0,status});
  const rebuilt = await request(path+'&view=phone&health=1');
  assert.equal(await cacheCount(ringId),35);
  assert.equal(await cacheCount('test'),others);
  assert.equal(await cache(),null);
  const reopened = await request(path+'&view=phone&health=1');
  assert.equal(reopened.summary.totalEvents,events.length+2);
  assert.deepEqual(reopened.summary.health,rebuilt.summary.health);
  assert.equal(await cacheCount(ringId),35);
  console.log('Per-ring cache bound and raw history after summary eviction passed');

  // A packet at 07:30 UTC is filed on March 7 at UTC-8 but belongs to
  // March 8 on a phone that has since moved to UTC-7.
  const movingRing = '0x92';
  const crossing = [at(0x47,6000+270000,[30,0,0,0,158,12]),at(0x47,6000+288000,[30,0,0,0,158,12])];
  await request('/api/ingest',{ringId:movingRing,tzOffsetMin:480,events:crossing,status});
  const travel = (date,startOffset,dayMinutes=1440) =>
    request('/api/state?view=phone&health=1&date='+date+'&tz=420&ringId='+movingRing+'&startOffset='+startOffset+'&dayMinutes='+dayMinutes);
  const west = await travel('2026-03-07',480);
  const westNext = await travel('2026-03-08',480,1380);
  const mountain = await travel('2026-03-08',420);
  const mountainPrior = await travel('2026-03-07',420);
  assert.equal(west.summary.health.steps.length,1);
  assert.equal(westNext.summary.totalEvents,1);
  assert.equal(mountainPrior.summary.totalEvents,0);
  assert.equal(mountain.summary.totalEvents,2);
  assert.equal(mountain.summary.health.steps.length,2);
  assert.equal(mountain.summary.timeline.motion.reduce((n,v)=>n+v.steps,0),mountain.summary.totalSteps);
  assert.equal(mountain.summary.health.steps[0].tick,west.summary.health.steps[0].tick);
  console.log('Local day reassignment, adjacent days, exact midnight and stable sample identity passed');

  const tag = {requestId:'e11e5cab-543a-41ac-b8ed-184f0ae7db1b', label:'  Skiing  ', notes:' Private journal note ',
    dayKey:'2026-03-08', eventTimeMs:midnight+1000, tzOffsetMin:0, category:'Workout'};
  for (const method of ['POST','PUT','DELETE']) {
    const response = await mf.dispatchFetch('http://localhost/api/tags'+(method==='POST'?'':'/1'), {method});
    assert.equal(response.status,401);
  }
  for (const invalid of [{label:''},{requestId:'x'},{notes:'x'.repeat(2001)},{eventTimeMs:midnight-1},{tzOffsetMin:1000},{dayKey:'2026-02-31'},{category:null}]) {
    await request('/api/tags',{...tag,...invalid},'POST',400);
  }
  const [first,again] = await Promise.all([request('/api/tags',tag),request('/api/tags',tag)]);
  assert.equal(first.id,again.id);
  const tags = (await request(path+'&view=phone')).tags.filter(t=>t.id===first.id);
  assert.equal(tags.length,1);
  assert.equal(tags[0].label,'Skiing');
  assert.equal(tags[0].notes,'Private journal note');
  assert.equal(tags[0].category,'workout');
  const trends = await request(path+'&view=trends');
  assert.ok(trends.tagLabels.includes('Skiing'));
  assert.equal(trends.tags,undefined);
  assert.ok(!JSON.stringify(trends).includes('Private journal note'));
  const entry = '/api/tags/'+first.id;
  await request(entry,{...tag,label:'Night skiing'},'PUT');
  await request('/api/tags',tag);
  assert.equal((await request(path)).tags.filter(t=> t.label==='Night skiing').length,1);
  assert.equal((await request(entry,undefined,'DELETE')).deleted,1);
  assert.equal((await request(entry,undefined,'DELETE')).deleted,0);
  await request(entry,tag,'PUT',404);
  console.log('Journal authorization, input validation, concurrent retries, editing, redaction and deletion passed');
}
