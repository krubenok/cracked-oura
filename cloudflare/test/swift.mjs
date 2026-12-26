import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { execFileSync } from 'node:child_process';

// Explicit opt-in for macOS development. Use the synthetic Miniflare
// fixture from ring.mjs and discard both the binary and the module cache.
export async function verifySwift(request) {
  const temp = mkdtempSync(join(tmpdir(), 'oura-contract-'));
  try {
    const tool = join(temp,'replay');
    execFileSync('swiftc', ['-module-cache-path',join(temp,'modules'),'-swift-version','6',
      '../ios/Shared/Models/OuraModels.swift','../ios/CrackedOura/Dependencies/HealthPlan.swift',
      '../tests/MobileReplay.swift','-o',tool], {stdio:'inherit'});
    const lines = [];
    for (const ringId of ['0xba','0xbc','0xbd','0xbe','0xbf','0x91','0x92','0x93']) {
      const base = '/api/state?tz=0&date=2026-03-08&ringId='+ringId;
      for (const view of ['health','phone&health=1','trends&health=1','widget']) {
        lines.push(JSON.stringify(await request(base+'&view='+view)));
      }
    }
    execFileSync(tool, [], {input:lines.join('\n')+'\n',stdio:['pipe','inherit','inherit'],env:{...process.env,TZ:'UTC'}});
  } finally {
    rmSync(temp,{recursive:true,force:true});
  }
}
