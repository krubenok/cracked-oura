import { testPacks } from './packs.mjs';
import { testMobile } from './mobile.mjs';
import { measureReads } from "./usage.mjs";
import { signal } from './breath.mjs';
import assert from 'node:assert/strict';
import { readFileSync, readdirSync } from 'node:fs';
import { build } from 'esbuild';
import { Miniflare } from 'miniflare';

const ringId = '0xab';
const { outputFiles } = await build({
  entryPoints: ['src/index.ts'], write: false, format: 'esm', bundle: true,
});
const mf = new Miniflare({
  workers: [{ config: {
    name: 'ring', compatibilityDate: '2026-12-01',
    manifest: { mainModule: 'index.js', modules: { 'index.js': { type: 'esm', contents: outputFiles[0].text } } },
    env: {
      DB: { type: 'd1', name: 'ring' }, SYNC_TOKEN: { type: 'text', value: 'test' },
      MCP_TOKEN: { type: 'text', value: 'test-mcp' }, DASHBOARD_PASSWORD: { type: 'text', value: 'test-only' }, REQUIRE_AUTH: { type: 'text', value: 'true' }, RING_ID: { type: 'text', value: ringId },
    },
  } }],
});
async function request(path, body, method = body ? 'POST' : 'GET', status = 200) {
  const response = await mf.dispatchFetch('http://localhost' + path, {
    method,
    headers: { authorization: path === '/mcp' ? 'Bearer test-mcp' : 'Bearer test', 'content-type': 'application/json' },
    body: body ? JSON.stringify(body) : undefined,
  });
  const result = await response.json();
  assert.equal(response.status, status, JSON.stringify(result.error));
  return result;
}
async function rpc(method, params = {}) {
  const { result, error } = await request('/mcp', { jsonrpc: '2.0', id: 1, method, params });
  assert.ok(!error, error?.message);
  assert.ok(!result.isError, params.name + ': ' + result.content?.[0]?.text);
  return result;
}
try {
  const db = await mf.getD1Database('DB');
  for (const file of readdirSync('migrations').filter(f => f.endsWith('.sql')).sort()) {
    const sql = readFileSync('migrations/' + file, 'utf8').replace(/--.*/g, '');
    for (const query of sql.split(';').map(q => q.trim()).filter(Boolean)) await db.prepare(query).run();
  }
  for (const [path, method] of [['/api/state', 'GET'], ['/api/ingest', 'POST'], ['/mcp', 'POST']]) {
    const response = await mf.dispatchFetch('http://localhost' + path, { method });
    assert.equal(response.status, 401);
  }
  const now = Date.now();
  const events = ['460a01000000e40ce40ce40c', '8006020000006408'].map((hex, index) => ({
    ringTs: index + 1, tag: '0x' + hex.slice(0, 2), eventTimeMs: now + index * 100, dayKey: '2000-01-01', hex,
  }));
  const body = { events, status: { name: 'Oura Ring 5', firmware: '2.2.14', batteryLevel: 81 } };
  assert.equal((await request('/api/ingest', body)).inserted, 2);
  assert.equal((await request('/api/ingest', body)).inserted, 0);
  await request('/api/ingest', {events: [], status: {...body.status, onCharger:true}});
  await request('/api/ingest', {events: [], status: body.status});
  const state = await request('/api/state');
  assert.equal(state.ring.advFlags.onCharger, true);
  assert.equal(state.ring.version.firmware, '2.2.14');
  assert.equal(state.summary.maxRingTs, 2);
  assert.equal((await request('/api/state?ringId=0x59')).summary.maxRingTs, 0);
  // Synthetic night crossing midnight. A real Ring 5 still needs overnight wear.
  const midnight = Date.UTC(2026, 2, 8);
  const at = (tag, tick, payload) => {
    const packet = Buffer.alloc(6 + payload.length);
    packet[0] = tag;
    packet[1] = packet.length - 2;
    packet.writeUInt32LE(tick, 2);
    packet.set(payload, 6);
    return {tag: '0x' + tag.toString(16), ringTs: tick, hex: packet.toString('hex'),
      dayKey: '2000-01-01', eventTimeMs: midnight + (tick - 6000) * 100};
  };
  const samples = [
    ...Array.from({length: 30}, (_, i) => at(0x6a, 3000 + 300 * i, [118,0,0,0,112,0,0,1,0,0])),
    at(0x5d, 9000, [59,50,60,46]), at(0x6f, 9300, [0,97,99,255]),
    at(0x47, 9600, [30,0,0,0,158,5]), at(0x50, 9900, [1,11,12,13]),
    at(0x6b, 17900, [16,27,...Array(12).fill(0)]),
    at(0x75, 18200, [72,13,82,13,92,13]),
    at(0x46, 10000, [228,12,228,13,228,13]), at(0x80, 10300, [100,8,100,8]),
  ];
  const night = {events: samples, status: body.status, ringId: '0xbc', tzOffsetMin: 0};
  assert.equal((await request('/api/ingest', night)).inserted, samples.length);
  const { summary } = await request('/api/state?ringId=0xbc&tz=0&date=2026-03-08');
  assert.equal(summary.tagCounts['0x6a'], 20);
  assert.equal(summary.sleep?.hypnogram.length, 3); // 15 minutes at five-minute resolution
  assert.equal(summary.spo2Avg, 98);
  assert.equal(summary.breathAvg, 14);
  assert.equal(summary.breathSource, 'ring');
  assert.equal(summary.hrvRmssd, 48);
  assert.equal(summary.latestTemp.maxC, 33);
  assert.deepEqual(summary.packedTemperature.map(s => s.celsius), [34,34.1,34.2]);
  assert.deepEqual(summary.packedTemperature.map(s => s.ts-midnight), [1160000,1190000,1220000]);
  assert.equal(summary.packedMotion.length, 52);
  assert.deepEqual(summary.packedMotion.slice(0,4).map(s => s.level), [0,1,2,3]);
  assert.equal(summary.motionCount, 1);
  assert.equal(summary.packedMotion.at(-1).ts - summary.packedMotion[0].ts, 51*30000);
  await request('/api/ingest', {...night, ringId: '0xbd', status: { name: 'Oura Ring 4' }});
  const legacy = (await request('/api/state?ringId=0xbd&tz=0&date=2026-03-08')).summary;
  assert.equal(legacy.packedMotion.length, 0);
  assert.equal(legacy.latestTemp.maxC, 34.2);
  assert.ok(summary.totalSteps > 0);
  assert.deepEqual(summary.activityMets.map(m => m.ts), [270000,330000,390000].map(ms => midnight + ms));
  console.log('Synthetic overnight vitals, cross-midnight sleep, motion and MET timing passed');
  const baseline = [];
  for (let day = 1; day <= 7; day++) {
    // Three pairs before midnight, three after. No 0x6a packets.
    const start = day * 864000;
    baseline.push(at(0x5d, start + 3000, [60,50,62,52,64,54]));
    baseline.push(at(0x5d, start + 12000, [61,52,63,54,65,56]));
  }
  baseline.push(at(0x5d, 8*864000+12000, [60,50,0,0,0,0,63,54,65,56,0,0]));
  await request('/api/ingest', {ringId:'0xbb', events:baseline, tzOffsetMin:0, status:body.status});
  for (const [date, count] of [['09',0],['10',1],['15',6],['16',7],['17',7]]) {
    const {summary} = await request('/api/state?ringId=0xbb&tz=0&date=2026-03-' + date);
    assert.equal(summary.readiness.baselineDaysAvailable, count);
    assert.equal(summary.readiness.isCalibrating, count < 7);
    const compact = await request('/api/state?view=phone&ringId=0xbb&tz=0&date=2026-03-' + date);
    assert.deepEqual(compact.summary.readiness, summary.readiness);
  }
  console.log('Seven-night 0x5d calibration, invalid pairs and date boundaries passed');
  const sparseNights = Array.from({length: 19}, (_, i) => at(0x5d, (i+1)*864000+48000,
    i%2 === 0 ? [65,45,62,43,60,40,65,45,62,43,60,40] : [0,0]));
  await request('/api/ingest', {ringId:'0x9a', events:sparseNights, tzOffsetMin:0, status:body.status});
  const sparsePath = '/api/state?ringId=0x9a&tz=0&date=2026-03-28';
  const calibrated = (await request(sparsePath)).summary.readiness;
  const compactScore = (await request(sparsePath+'&view=phone')).summary.readiness;
  assert.equal(calibrated.baselineDaysAvailable,10);
  assert.equal(compactScore.baselineDaysAvailable,7);
  assert.equal(compactScore.score,calibrated.score);
  assert.equal(compactScore.isCalibrating,false);
  console.log('Paged mobile calibration across gaps passed');
  const bed = Buffer.alloc(8);
  bed.writeUInt32LE(6900, 0);
  bed.writeUInt32LE(27300, 4);
  const finalized = [
    at(0x5d, 24000, [59,60,61,60,63,60,64,60,65,60,66,60]),
    at(0x5d, 33000, [65,60,66,140,67,145]),
    at(0x76, 80000, bed),
  ];
  await request('/api/ingest', {ringId:'0xba', events:finalized, tzOffsetMin:0, status:body.status});
  const bounded = (await request('/api/state?ringId=0xba&tz=0&date=2026-03-08')).summary.sleep;
  assert.equal(bounded.bedtimeMs, midnight + 90000);
  assert.equal(bounded.wakeTimeMs, midnight + 2130000);
  assert.equal(bounded.timeInBedMin, 34);
  assert.equal(bounded.avgHrvMs, 60);
  assert.equal(bounded.overnightVitals.length, 7);
  assert.equal(Object.values(bounded.phases).reduce((a,b) => a+b, 0), 34);
  console.log('Delayed bedtime period and exclusion of post-wake HRV passed');
  const breathingBed = Buffer.alloc(8);
  breathingBed.writeUInt32LE(10, 0);
  breathingBed.writeUInt32LE(18010, 4);
  const breathingNight = [
    ...signal(15).map(({ ts, b }) => at(0x60, 10 + Math.round(ts / 100), b)),
    at(0x5d, 18010, [72,60,71,60,72,60,71,60,72,60,71,60]),
    at(0x76, 24000, breathingBed),
  ];
  for (let i = 0; i < breathingNight.length; i += 40) {
    await request('/api/ingest', {ringId:'0xbf', events:breathingNight.slice(i,i+40), tzOffsetMin:0, status:body.status});
  }
  const ibiNight = (await request('/api/state?ringId=0xbf&tz=0&date=2026-03-08')).summary;
  assert.equal(ibiNight.health, undefined);
  const health = (await request('/api/state?view=health&ringId=0xbf&tz=0&date=2026-03-08')).summary.health;
  assert.equal(new Set(health.pulse.map(p => p.tick)).size, health.pulse.length);
  assert.ok(health.pulse.length > 0);
  for (const tick of [3010, 6010, 9010, 12010, 15010, 18010]) {
    assert.ok(health.pulse.some(p => p.tick === tick && p.value >= 71 && p.value <= 72));
  }
  assert.deepEqual(health.steps, []);
  assert.equal(ibiNight.breathAvg, 15);
  assert.equal(ibiNight.breathSource, 'ibi-estimate');
  assert.ok(ibiNight.breathWindows >= 18); // includes the ten minutes before midnight
  assert.equal(ibiNight.spo2Avg, null);
  const report = await request('/api/state?view=report&ringId=0xbf&tz=0&date=2026-03-08');
  assert.equal(report.breathing, 15);
  assert.equal(report.breathSource, 'ibi-estimate');
  assert.equal(report.sleep, ibiNight.sleep.durationMin);
  assert.equal(report.hasData, true);
  assert.equal(report.partial, true);
  assert.ok(!report.ring && !report.summary && !report.tags);
  console.log('Cross-midnight breathing estimate and absent oxygen passed');
  await rpc('initialize');
  const { tools } = await rpc('tools/list');
  const args = { log_tag: {label:'test'}, delete_tag: {id:1}, delete_activity: {id:1},
    tag_activity: {activity_type:'walking', start_time:'10:00', end_time:'10:20'} };
  for (const { name } of tools) {
    await rpc('tools/call', { name, arguments: args[name] ?? {} });
    if (name === 'tag_activity') assert.equal((await db.prepare('SELECT ring_id FROM activities').first()).ring_id, ringId);
  }
  const { resources } = await rpc('resources/list');
  for (const { uri } of resources) await rpc('resources/read', { uri });
  console.log('Local D1 ingestion, duplicate detection, ring selection,', tools.length, 'tools,', resources.length, 'resources passed');
  const workout = Array.from({length: 32}, (_, i) =>
    at(0x47, 438000 + 300*i, [30,0,0,0,158,20]));
  const statePath = '/api/state?ringId=0xbe&tz=0&date=2026-03-08';
  await request('/api/ingest', {ringId:'0xbe', events:workout, tzOffsetMin:0, status:body.status});
  const healthWorkout = (await request(statePath + '&view=health')).summary;
  assert.equal(healthWorkout.health.steps.length, workout.length);
  assert.equal(healthWorkout.health.steps.reduce((sum, s) => sum + s.value, 0), healthWorkout.totalSteps);
  assert.deepEqual(healthWorkout.health.steps.map(s => s.tick), workout.map(e => e.ringTs));
  const detected = (await request(statePath)).summary.detectedActivities;
  assert.equal(detected.length, 1);
  const {startMs, endMs} = detected[0];
  const entry = {ringId:'0xbe', activityType:'running', startMs, endMs, tzOffsetMin:0, source:'ios'};
  const {activity} = await request('/api/activities', entry, 'POST', 201);
  const saved = (await request(statePath)).summary;
  assert.equal(saved.activities.length, 1);
  assert.equal(saved.detectedActivities.length, 0);
  await request('/api/activities/' + activity.id, {...entry, title:'Edited run'}, 'PUT');
  assert.equal((await request(statePath)).summary.activities[0].title, 'Edited run');
  await request('/api/activities/' + activity.id, undefined, 'DELETE');
  assert.equal((await request(statePath)).summary.detectedActivities.length, 1);
  console.log('Synthetic workout detection, confirmation, editing and deletion passed');
  await measureReads(db, outputFiles[0].contents);
  const page = {ringId: '0x77', events: Array.from({length: 320}, (_, i) =>
    at(0x47, 430000 + 300*i, [30,0,0,0,158,20])), tzOffsetMin:0, status:body.status};
  assert.equal((await request('/api/ingest', page)).inserted, 320);
  assert.equal((await request('/api/ingest', page)).inserted, 0);
  console.log('320-event page and exact replay passed');
  await testMobile({mf,request,at,status:body.status,midnight});
  const worker = (await import('data:text/javascript;base64,' + Buffer.from(outputFiles[0].contents).toString('base64'))).default;
  await testPacks({db,request,at,status:body.status,midnight,worker});
  if (process.argv.includes('--verify-ios')) {
    const {verifySwift} = await import('./swift.mjs');
    await verifySwift(request);
  }
} finally {
  await mf.dispose();
}
