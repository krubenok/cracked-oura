import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { copyFileSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';

test('saved Ring 5 sync, pagination, deduplication and stalled cursor', t => {
  const dir = mkdtempSync(join(tmpdir(), 'oura-test-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  copyFileSync(new URL('../server.mjs', import.meta.url), join(dir, 'server.mjs'));
  mkdirSync(join(dir, 'cloudflare/src'), { recursive: true });
  for (const file of ['ring5.ts', 'decoder.ts', 'daytime.ts', 'mobile.ts']) {
    copyFileSync(new URL('../cloudflare/src/' + file, import.meta.url), join(dir, 'cloudflare/src', file));
  }
  const key = 'ab'.repeat(16);
  writeFileSync(join(dir, 'oura-key.json'), JSON.stringify({ ringTag: 'af', keyHex: key }));
  // No radio or network. Simulate replies from the scanner, including a
  // repeated boundary event and the longer battery response on firmware 2.2.14.
  writeFileSync(join(dir, 'ble-scanner'), `#!/usr/bin/env node
const id = 'test';
const characteristicUUID = '98ED0003-A541-11E4-B6A0-0002A5D5C51B';
const emit = (type, fields) => console.log(JSON.stringify({type, id, characteristicUUID, ...fields}));
const rx = valueHex => emit('gatt_rx', {valueHex});
emit('advertisement', {connectable:true, isOura:true, companyId:'0x02B2',
  manufacturerDataHex:'b2020470af01',serviceUUIDs:['98ED0001-A541-11E4-B6A0-0002A5D5C51B']});
require('node:readline').createInterface({ input:process.stdin }).on('line', line => {
  const {cmd,hex} = JSON.parse(line);
  if (cmd === 'connect') emit('gatt_notify_state', {notifying:true});
  else if (cmd === 'disconnect') process.exit(0);
  else if (hex === '0803000000') rx('091202010002020e010001090329000000000000');
  else if (hex === '2f012b') rx('2f022e00');
  else if (hex === '0c00') rx('0d06505000009710');
  else if (hex.startsWith('1009')) {
    const first = Buffer.from(hex,'hex').readUInt32LE(2);
    if (process.env.STALL) return rx('1106000001000000');
    if (first === 0) {
      rx('460a01000000e40ce40ce40c');
      rx('1106010001000000');
    } else if (first === 2) {
      rx('460a01000000e40ce40ce40c');
      rx('470a020000001e0000009e05');
      rx('1106020000000000');
    } else if (first === 3) rx('1106000000000000');
    else process.exit(2);
  } else process.exit(2);
});
`, { mode: 0o700 });
  function run(args, env = {}, options = []) {
    const result = spawnSync(process.execPath, [...options, 'server.mjs', ...args], {
      cwd: dir, timeout: 5000, encoding: 'utf8', env: { PATH: process.env.PATH, ...env },
    });
    assert.ok(!result.error);
    assert.ok(!result.stdout.includes(key) && !result.stderr.includes(key));
    return result;
  }
  assert.match(run(['--pair', 'b2020477af01']).stderr, /existing key/);
  assert.match(run(['--sync', 'b2020470ff01']).stderr, /tag mismatch/);
  for (const added of [2, 0]) {
    const result = run(['--sync']);
    assert.equal(result.status, 0, result.stderr);
    const report = JSON.parse(result.stdout.trim().split('\n').at(-1));
    assert.equal(report.battery.level, 80);
    assert.equal(report.battery.chargeState, null);
    assert.equal(report.added, added);
    assert.equal(report.remaining, 0);
    assert.equal(report.stored, 2);
  }
  assert.equal(readFileSync(join(dir, 'oura-events.jsonl'), 'utf8').trim().split('\n').length, 2);
  assert.match(run(['--sync'], { STALL: '1' }).stderr, /cursor stalled/);

  // A large local backlog with distinct packets on the cursor boundary.
  // Replace fetch before the bridge starts so this never contacts a Worker.
  const log = join(dir, 'oura-events.jsonl');
  const backlog = Array.from({length:640}, (_, n) => {
    const bytes = Buffer.from('470a020000001e0000009e01','hex');
    bytes.writeUInt16LE(n,7);
    return JSON.stringify({ts:Date.now(),hex:bytes.toString('hex')});
  });
  writeFileSync(log,readFileSync(log,'utf8').trimEnd()+'\n'+backlog.join('\n')+'\n');
  writeFileSync(join(dir, 'cloudflare-sync.json'), JSON.stringify({workerUrl:'https://worker.invalid',syncToken:'fixture'}));
  writeFileSync(join(dir, 'worker.mjs'), `
    import assert from 'node:assert/strict';
    import { appendFileSync } from 'node:fs';
    let cursor = false;
    globalThis.fetch = async (url, options) => {
      assert.equal(options.headers.Authorization, 'Bearer fixture');
      if (!cursor) {
        cursor = true;
        assert.equal(url, 'https://worker.invalid/api/state?view=cursor&ringId=0xaf');
        return Response.json({ring:{id:'0xaf'},summary:{maxRingTs:2}});
      }
      assert.equal(url, 'https://worker.invalid/api/ingest');
      assert.equal(options.method,'POST');
      const data = JSON.parse(options.body);
      assert.equal(data.ringId, '0xaf');
      assert.ok(data.events.every(e=>e.ringTs===2));
      appendFileSync('sent.jsonl',JSON.stringify(data.events.map(e=>e.hex))+'\\n');
      return Response.json({ok:true,inserted:data.events.length});
    };
  `);
  const upload = run(['--sync'],{},['--import','./worker.mjs']);
  assert.equal(upload.status,0,upload.stderr);
  const pages = readFileSync(join(dir,'sent.jsonl'),'utf8').trim().split('\n').map(line=>JSON.parse(line));
  assert.deepEqual(pages.map(p=>p.length),[320,320,1]);
  assert.equal(new Set(pages.flat()).size,641);
});
