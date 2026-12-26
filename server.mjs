import { decodeDaySummary } from './cloudflare/src/decoder.ts';
import { unpackRing5 } from './cloudflare/src/ring5.ts';
import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { spawn } from 'node:child_process';
import readline from 'node:readline';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const PORT = Number(process.env.PORT || 4173);
const SCANNER_BIN = path.join(__dirname, fs.existsSync(path.join(__dirname, '.build/ble-scanner')) ? '.build/ble-scanner' : 'ble-scanner');
const [mode, frame, ...extra] = process.argv.slice(2);
const pair = mode === '--pair';
const once = pair || mode === '--sync';
if (mode && (!once || extra.length || ((pair || frame !== undefined) && !/^b20204[0-9a-f]{4}01$/.test(frame ?? '')))) {
  throw new Error('Usage: node server.mjs [--pair FRAME | --sync [FRAME]]');
}
if (pair && !(parseInt(frame.slice(6, 8), 16) & 1)) throw new Error('Ring is not advertising pairing mode');
if (mode === '--sync' && frame && (parseInt(frame.slice(6, 8), 16) & 1)) throw new Error('Ring is not paired');
const OURA_SERVICE = '98ED0001-A541-11E4-B6A0-0002A5D5C51B';
const INDEX_HTML = path.join(__dirname, 'index.html');
const KEY_FILE = path.join(__dirname, 'oura-key.json');
const EVENTS_LOG = path.join(__dirname, 'oura-events.jsonl');
const PROFILE_FILE = path.join(__dirname, 'oura-profile.json');
const CF_SYNC_FILE = path.join(__dirname, 'cloudflare-sync.json');

function loadCloudflareSyncConfig() {
  try {
    if (fs.existsSync(CF_SYNC_FILE)) {
      const cfg = JSON.parse(fs.readFileSync(CF_SYNC_FILE, 'utf8'));
      if (cfg.workerUrl && cfg.syncToken) return cfg;
    }
  } catch {
    // optional
  }
  return null;
}

const CF_SYNC = loadCloudflareSyncConfig();
// Forward only sensor records understood by the dashboard. Boot diagnostics,
// serial numbers, opaque telemetry and the radio address stay on the Mac.
const SENSOR_TAGS = new Set([
  '0x46','0x47','0x4b','0x4e','0x50','0x5a','0x5d','0x60','0x69',
  '0x6a','0x6f','0x75','0x76','0x80','0x86',
]);

async function pushRecentEventsToCloudflare() {
  if (!CF_SYNC) return;
  const { workerUrl, syncToken } = CF_SYNC;
  if (new URL(workerUrl).protocol !== 'https:') throw new Error('Worker requires HTTPS');
  const ringId = '0x' + LOCKED_RING_TAG;
  const headers = { Authorization: `Bearer ${syncToken}`, 'Content-Type': 'application/json' };
  const request = async (route, init = {}) => {
    const response = await fetch(workerUrl + route, {
      headers, redirect: 'error', signal: AbortSignal.timeout(15000), ...init,
    });
    if (!response.ok) throw new Error('Worker returned HTTP ' + response.status);
    return response.json();
  };
  const remote = await request('/api/state?view=cursor&ringId=' + encodeURIComponent(ringId));
  if (remote.ring.id !== ringId) throw new Error('Unexpected Worker ring ID');
  const cursor = remote.summary.maxRingTs;
  const events = state.events.filter(e => e.ringTs >= cursor && SENSOR_TAGS.has(e.tag))
    .sort((a,b) => a.ringTs - b.ringTs)
    .map(({ tag, ringTs, eventTimeMs, dayKey, hex }) => ({ tag, ringTs, eventTimeMs, dayKey, hex }));
  const r = state.ring;
  const status = {
    name: r.name, firmware: r.version?.firmware, api: r.version?.api,
    bootloader: r.version?.bootloader, btStack: r.version?.btStack,
    batteryLevel: r.battery?.level, chargeState: r.battery?.chargeState,
    onCharger: !!r.advFlags?.onCharger, fullyCharged: !!r.advFlags?.fullyCharged,
    rssi: r.rssi,
  };
  let inserted = 0;
  // Match the iPhone's bounded upload size. Include the boundary tick
  // because multiple distinct packets can have the same hardware time.
  const pageSize = 320;
  for (let i = 0; i < Math.max(events.length, 1); i += pageSize) {
    const body = { ringId, status, events: events.slice(i, i+pageSize), tzOffsetMin: new Date().getTimezoneOffset() };
    const reply = await request('/api/ingest', { method: 'POST', body: JSON.stringify(body) });
    if (!reply.ok) throw new Error('Ingest failed');
    inserted += reply.inserted;
  }
  if (once) console.log('Sensor records uploaded:', inserted);
}

function loadProfile() {
  const defaults = { weightLbs: 195, heightFeet: 6, heightInches: 1, weightKg: 88.45, heightCm: 185.42 };
  try {
    if (fs.existsSync(PROFILE_FILE)) {
      const p = JSON.parse(fs.readFileSync(PROFILE_FILE, 'utf8'));
      const weightLbs = Number(p.weightLbs) || defaults.weightLbs;
      const heightFeet = Number(p.heightFeet) || defaults.heightFeet;
      const heightInches = Number(p.heightInches ?? defaults.heightInches);
      const totalInches = heightFeet * 12 + heightInches;
      return {
        weightLbs,
        heightFeet,
        heightInches,
        weightKg: Number((weightLbs * 0.45359237).toFixed(2)),
        heightCm: Number((totalInches * 2.54).toFixed(2)),
      };
    }
  } catch {
    // use defaults
  }
  return defaults;
}

function saveProfile(p) {
  const weightLbs = Math.max(60, Math.min(450, Number(p.weightLbs) || 195));
  const heightFeet = Math.max(3, Math.min(8, Number(p.heightFeet) || 6));
  const heightInches = Math.max(0, Math.min(11, Number(p.heightInches ?? 1)));
  const totalInches = heightFeet * 12 + heightInches;
  const normalized = {
    weightLbs,
    heightFeet,
    heightInches,
    weightKg: Number((weightLbs * 0.45359237).toFixed(2)),
    heightCm: Number((totalInches * 2.54).toFixed(2)),
  };
  fs.writeFileSync(PROFILE_FILE, JSON.stringify(normalized, null, 2) + '\n', { mode: 0o600 });
  return normalized;
}

const saved = fs.existsSync(KEY_FILE) ? JSON.parse(fs.readFileSync(KEY_FILE, 'utf8')) : null;
const LOCKED_RING_TAG = (saved?.ringTag ?? process.env.OURA_RING_TAG ?? frame?.slice(8, 10) ?? '59').toLowerCase();
if (!/^[a-f0-9]{2}$/.test(LOCKED_RING_TAG) || (frame && LOCKED_RING_TAG !== frame.slice(8, 10))) {
  throw new Error('Ring tag mismatch');
}
if (once && !pair && (!saved || (!frame && !saved.ringTag))) throw new Error('No pairing key configured');
if (pair && saved) throw new Error('Refusing to replace an existing key file');
const ring5 = Boolean(saved?.ringTag || pair);
if (ring5) SENSOR_TAGS.add('0x6b');
const OURA_WRITE_UUID = '98ED0002-A541-11E4-B6A0-0002A5D5C51B';
const OURA_NOTIFY_UUID = '98ED0003-A541-11E4-B6A0-0002A5D5C51B';

function loadOrCreateAuthKey() {
  if (saved) {
    if (typeof saved.keyHex !== 'string' || !/^[a-f0-9]{32}$/i.test(saved.keyHex)) throw new Error('Invalid ring key file');
    return saved.keyHex.toLowerCase();
  }
  const keyHex = crypto.randomBytes(16).toString('hex');
  fs.writeFileSync(KEY_FILE, JSON.stringify({ keyHex, ringTag: pair ? LOCKED_RING_TAG : undefined, createdAt: new Date().toISOString() }, null, 2), { mode: 0o600, flag: 'wx' });
  return keyHex;
}

function encryptOuraNonce(keyHex, nonceHex) {
  const key = Buffer.from(keyHex, 'hex');
  const nonce = Buffer.from(nonceHex, 'hex');
  const cipher = crypto.createCipheriv('aes-128-ecb', key, null);
  cipher.setAutoPadding(true);
  return Buffer.concat([cipher.update(nonce), cipher.final()]).toString('hex');
}

let AUTH_KEY_HEX = pair ? null : loadOrCreateAuthKey();

function extractOuraRingTag(companyId, mfgHex) {
  if (companyId === '0x02B2' && typeof mfgHex === 'string' && mfgHex.length >= 10) {
    return mfgHex.slice(8, 10).toLowerCase();
  }
  return null;
}

function parseAdvFlags(mfgHex) {
  if (typeof mfgHex !== 'string' || mfgHex.length < 8) return null;
  const flagByte = parseInt(mfgHex.slice(6, 8), 16);
  if (Number.isNaN(flagByte)) return null;
  return {
    raw: '0x' + mfgHex.slice(6, 8).toLowerCase(),
    pairingMode: Boolean(flagByte & 0x01),
    onCharger: Boolean(flagByte & 0x02),
    // A Ring 5 advertised bit 2 at 79% on the charger.
    fullyCharged: (flagByte & 0x10) ? state.ring.battery?.level === 100 : Boolean(flagByte & 0x04),
  };
}

function localDateKey(ms) {
  const d = new Date(ms);
  const y = d.getFullYear();
  const m = String(d.getMonth() + 1).padStart(2, '0');
  const day = String(d.getDate()).padStart(2, '0');
  return `${y}-${m}-${day}`;
}

function parseEventRecord(rec) {
  const bytes = Buffer.from(rec.hex, 'hex');
  const tag = bytes[0];
  const tagHex = '0x' + tag.toString(16).padStart(2, '0');
  const ringTs = bytes.length >= 6 ? bytes.readUInt32LE(2) : 0;
  const payload = bytes.subarray(6);
  const eventTimeMs = rec.eventTimeMs || rec.ts || Date.now();

  const out = {
    ts: rec.ts || Date.now(),
    eventTimeMs,
    dayKey: rec.dayKey || localDateKey(eventTimeMs),
    ringTs,
    tag: tagHex,
    len: bytes.length,
    hex: rec.hex,
    category: 'other',
    summary: `Tag ${tagHex} (${bytes.length}B)`,
    data: null,
  };

  if (ring5 && (tag === 0x6b || tag === 0x75)) {
    const packed = unpackRing5(tag, payload, eventTimeMs);
    if (packed) {
      out.category = packed.kind;
      out.data = packed;
      out.summary = packed.samples.length + ' half-minute ' + packed.kind + ' samples';
    }
    return out;
  }
  if (tag === 0x41) {
    out.category = 'system';
    if (bytes.length >= 17) {
      out.summary = `Ring Boot · FW ${bytes[11]}.${bytes[12]}.${bytes[13]} · BL ${bytes[14]}.${bytes[15]}.${bytes[16] ?? 0}`;
    } else {
      out.summary = 'Ring Boot / Start';
    }
  } else if (tag === 0x43) {
    out.category = 'system';
    const text = payload.toString('utf8').replace(/[^\x20-\x7e]/g, '').trim();
    out.summary = text ? `Log: ${text}` : `Log (${payload.length}B)`;
    out.data = { text };
  } else if (tag === 0x45) {
    out.category = 'system';
    const sub = payload.length > 0 ? payload[0] : 0;
    const text = payload.subarray(1).toString('utf8').replace(/[^\x20-\x7e]/g, '').trim();
    out.summary = text ? `State [${sub}]: ${text}` : `State [${sub}]`;
    out.data = { sub, text };
  } else if ((tag === 0x46 || tag === 0x69 || tag === 0x75) && payload.length >= 6) {
    out.category = 'temp';
    const t1 = payload.readUInt16LE(0) / 100;
    const t2 = payload.readUInt16LE(2) / 100;
    const t3 = payload.readUInt16LE(4) / 100;
    const maxC = ring5 ? t1 : Math.max(t1, t2, t3);
    const maxF = (maxC * 9) / 5 + 32;
    out.summary = `Skin Temp ${maxC.toFixed(2)}°C (${maxF.toFixed(1)}°F) · sensors [${t1.toFixed(2)}, ${t2.toFixed(2)}, ${t3.toFixed(2)}]`;
    out.data = { t1, t2, t3, maxC, maxF };
  } else if (tag === 0x80 && payload.length >= 2) {
    out.category = 'hr';
    const ibiMs = [];
    const hrBpm = [];
    for (let i = 0; i + 1 < payload.length; i += 2) {
      const ibi = (payload[i + 1] & 0x07) | (payload[i] << 3);
      const q = (payload[i + 1] >> 3) & 0x03;
      if (q === 1 && ibi >= 300 && ibi <= 2000) {
        ibiMs.push(ibi);
        hrBpm.push(Math.round(60000 / ibi));
      }
    }
    const avgBpm = hrBpm.length ? Math.round(hrBpm.reduce((a, b) => a + b, 0) / hrBpm.length) : null;
    out.summary = avgBpm ? `Green PPG HR: ${avgBpm} bpm (${hrBpm.length} beats)` : 'Green PPG (no lock)';
    out.data = { ibiMs, hrBpm, avgBpm };
  } else if (tag === 0x60 && payload.length === 14) {
    out.category = 'hr';
    const b = payload;
    const rawIbis = [
      (b[6] & 1) | (b[0] << 3) | ((b[12] >> 5) & 6),
      (b[7] & 1) | (b[1] << 3) | ((b[12] >> 3) & 6),
      (b[8] & 1) | (b[2] << 3) | ((b[12] >> 1) & 6),
      (b[9] & 1) | (b[3] << 3) | ((b[12] & 3) << 1),
      (b[10] & 1) | (b[4] << 3) | ((b[13] >> 5) & 6),
      (b[11] & 1) | (b[5] << 3) | ((b[13] >> 3) & 6),
    ];
    const ibiMs = rawIbis.filter((v) => v >= 300 && v <= 2000);
    const hrBpm = ibiMs.map((v) => Math.round(60000 / v));
    const avgBpm = hrBpm.length ? Math.round(hrBpm.reduce((a, c) => a + c, 0) / hrBpm.length) : null;
    out.summary = avgBpm ? `IBI HR: ${avgBpm} bpm` : 'IBI sample';
    out.data = { ibiMs, hrBpm, avgBpm };
  } else if (tag === 0x5d && payload.length >= 2 && payload.length % 2 === 0) {
    out.category = 'hr';
    const hrBpm = [];
    const rmssdMs = [];
    for (let i = 0; i < payload.length; i += 2) {
      if (payload[i] > 25 && payload[i] < 230) hrBpm.push(payload[i]);
      if (payload[i + 1] > 0) rmssdMs.push(payload[i + 1]);
    }
    out.summary = `HRV (5m): HR=${hrBpm.join(',')} bpm · RMSSD=${rmssdMs.join(',')} ms`;
    out.data = { hrBpm, rmssdMs };
  } else if (tag === 0x86 && payload.length >= 3) {
    out.category = 'hr';
    const count = payload[2];
    const hrBpm = [];
    for (let i = 0; i < count && 3 + 2 * i < payload.length; i++) {
      const bpm = payload[3 + 2 * i];
      if (bpm > 25 && bpm < 230) hrBpm.push(bpm);
    }
    const avgBpm = hrBpm.length ? Math.round(hrBpm.reduce((a, c) => a + c, 0) / hrBpm.length) : null;
    out.summary = avgBpm ? `Active HR: ${avgBpm} bpm` : 'Active HR';
    out.data = { hrBpm, avgBpm };
  } else if (tag === 0x6f && payload.length >= 2) {
    out.category = 'spo2';
    const end = payload[payload.length - 1] === 0xff ? payload.length - 1 : payload.length;
    const samples = [];
    for (let i = 1; i < end; i++) {
      if (payload[i] >= 70 && payload[i] <= 100) samples.push(payload[i]);
    }
    out.summary = samples.length ? `SpO2: ${samples.join(', ')}%` : 'SpO2';
    out.data = { samples };
  } else if ((tag === 0x4b || tag === 0x4e || tag === 0x5a) && payload.length >= 2) {
    out.category = 'sleep';
    const PHASE = ['deep', 'light', 'rem', 'awake'];
    const phases = [];
    for (let i = 1; i < payload.length; i++) {
      for (const sh of [6, 4, 2, 0]) {
        phases.push(PHASE[(payload[i] >> sh) & 0x03]);
      }
    }
    out.summary = `Sleep Phases (${phases.length} epochs)`;
    out.data = { phases };
  } else if (tag === 0x76 && payload.length >= 8) {
    out.category = 'sleep';
    const startDs = payload.readUInt32LE(0);
    const endDs = payload.readUInt32LE(4);
    const durationMin = Math.round(Math.max(0, endDs - startDs) / 600);
    out.summary = `Bedtime Period: ${(durationMin / 60).toFixed(1)} hrs`;
    out.data = { startDs, endDs, durationMin };
  } else if (tag === 0x6a && payload.length >= 10) {
    out.category = 'sleep';
    const motionCount = payload[6];
    const sleepState = payload.readInt8(7);
    if (motionCount < 120 && sleepState >= 0 && sleepState < 3) {
      const avgHr = Number((payload[0] * 0.5).toFixed(1));
      const breathRate = Number((payload[4] / 8).toFixed(1));
      out.summary = `Sleep Period: HR ${avgHr} bpm · Breath ${breathRate}/min`;
      out.data = { avgHr, breathRate, sleepState };
    }
  } else if (tag === 0x47 && payload.length >= 4) {
    out.category = 'motion';
    const orientation = payload[0] >> 5;
    const motionSeconds = payload[0] & 0x1f;
    const avgX = payload.readInt8(1) * 8;
    const avgY = payload.readInt8(2) * 8;
    const avgZ = payload.readInt8(3) * 8;
    const rhythmicGait = payload.length > 4 ? Boolean(payload[4] & 0x80) : false;
    const lowIntensity = payload.length > 4 ? (payload[4] & 0x3f) : 0;
    const highIntensity = payload.length > 5 ? (payload[5] & 0x3f) : 0;

    // Estimate steps & MET for this 30-second window from rhythmic gait + intensity seconds
    let estSteps = 0;
    if (rhythmicGait) {
      const walkOnlySec = Math.max(0, lowIntensity - highIntensity);
      const sprintCadence = highIntensity >= 20 ? 2.7 : 2.1;
      estSteps = Math.round(highIntensity * sprintCadence + walkOnlySec * 1.65);
    } else if (highIntensity > 0) {
      estSteps = Math.round(highIntensity * 1.4);
    }
    const estMet = Number((1.0 + (lowIntensity / 30) * 1.6 + (highIntensity / 30) * 6.2).toFixed(2));

    out.summary = `Motion ${motionSeconds}s/30s · ${rhythmicGait ? 'Rhythmic Gait' : 'Non-rhythmic'} · low=${lowIntensity}s high=${highIntensity}s · ~${estSteps} steps · ${estMet} MET`;
    out.data = {
      orientation,
      motionSeconds,
      avgX,
      avgY,
      avgZ,
      rhythmicGait,
      lowIntensity,
      highIntensity,
      estSteps,
      estMet,
      rawPayloadHex: payload.toString('hex'),
    };
  } else if (tag === 0x50 && payload.length >= 2) {
    out.category = 'motion';
    const actState = payload[0];
    const mets = [];
    for (let i = 1; i < payload.length; i++) {
      const b = payload[i];
      const m = b < 0x80 ? b * 0.1 : 12.8 + (b - 128) * 0.2;
      mets.push(Number(m.toFixed(2)));
    }
    out.summary = `Activity METs (state=${actState}): [${mets.join(', ')}]`;
    out.data = { actState, mets };
  } else if (tag === 0x5b) {
    out.category = 'system';
    out.summary = `BLE Connection Event (${payload.length}B)`;
  } else if (tag === 0x6d) {
    out.category = 'telemetry';
    out.summary = `Measurement Quality Stream (${payload.length}B)`;
  } else if (tag === 0x53) {
    out.category = 'system';
    const text = payload.subarray(1).toString('utf8').replace(/[^\x20-\x7e]/g, '').trim();
    out.summary = `Event 0x53: ${text || payload.toString('hex')}`;
  } else if (tag === 0x61 && payload.length >= 1) {
    out.category = 'telemetry';
    const sub = '0x' + payload[0].toString(16).padStart(2, '0');
    out.summary = `Telemetry sub=${sub} (${payload.length - 1}B) · ${payload.subarray(1).toString('hex')}`;
    out.data = { sub, bodyHex: payload.subarray(1).toString('hex') };
  }

  return out;
}

function decodeWireFrame(hex) {
  if (!hex) return '';
  const bytes = Buffer.from(hex, 'hex');
  if (bytes.length === 0) return 'Empty frame';
  const tag = bytes[0];

  if (hex === '2f012b') return 'CMD: Request Auth Nonce';
  if (hex === '0803000000') return 'CMD: Get Version Info';
  if (hex === '0c00') return 'CMD: Get Battery Level';
  if (hex.startsWith('2410') && bytes.length === 18) return 'CMD: Install 16-byte Custom Auth Key';
  if (hex === '250100') return 'SET AUTH KEY OK (0x250100)';
  if (tag === 0x25 && bytes.length >= 3) return `SET AUTH KEY FAILED (0x${bytes[2].toString(16)})`;
  if (tag === 0x10) return `CMD: Get Events (startTs=${bytes.length >= 6 ? bytes.readUInt32LE(2) : 0}, count=${bytes[6] ?? 0})`;
  if (tag === 0x11 && bytes.length >= 8) {
    return `BATCH SUMMARY: returned=${bytes[2]}, remaining=${bytes.readUInt32LE(4)}`;
  }
  if (tag === 0x2f && bytes.length >= 3) {
    if (bytes[2] === 0x2c) return `AUTH NONCE (${bytes.length - 3}B)`;
    if (bytes[2] === 0x2d) return 'CMD: Send Encrypted Nonce';
    if (bytes[2] === 0x2e) return bytes[3] === 0x00 ? 'AUTH OK (0x2f022e00)' : `AUTH FAILED (0x${bytes[3]?.toString(16)})`;
    if (bytes[2] === 0x2f) return bytes[3] === 0x01 ? 'UNAUTHENTICATED (0x2f022f01)' : `EXT ERR 0x${bytes[3]?.toString(16)}`;
  }
  if (tag === 0x09 && bytes.length >= 14) {
    const mac = Array.from(bytes.subarray(14, 20)).map((b) => b.toString(16).padStart(2, '0')).join(':');
    return `VERSION: API ${bytes[2]}.${bytes[3]}.${bytes[4]} · FW ${bytes[5]}.${bytes[6]}.${bytes[7]} · BL ${bytes[8]}.${bytes[9]}.${bytes[10]} · BT ${bytes[11]}.${bytes[12]}.${bytes[13]}${mac ? ' · ID ' + mac : ''}`;
  }
  if (tag === 0x0d && bytes.length >= 4) {
    return `BATTERY: ${bytes[2]}%`;
  }
  if (tag >= 0x40) {
    return parseEventRecord({ hex }).summary;
  }
  return `Frame 0x${tag.toString(16).padStart(2, '0')} (${bytes.length}B)`;
}

const state = {
  bluetoothState: 'starting',
  lockedRingTag: LOCKED_RING_TAG,
  authKeyPreview: null,
  profile: loadProfile(),
  ring: {
    id: null,
    name: 'Oura Ring',
    rssi: null,
    lastSeen: null,
    mfgHex: null,
    advFlags: null,
    status: 'disconnected', // disconnected | connecting | connected | failed
    error: null,
    authenticated: false,
    syncing: false,
    autoAuthOnConnect: true,
    autoDrainAfterAuth: true,
    pendingAuth: false,
    version: {
      api: null,
      firmware: null,
      bootloader: null,
      btStack: null,
      mac: null,
    },
    battery: null, // { level, chargeState, updatedAt }
    lastSyncAt: null,
    remainingEvents: 0,
  },
  events: [],
  eventKeys: new Set(),
  maxRingTs: 0,
  wireLog: [],
};

function loadPersistedEvents() {
  if (!fs.existsSync(EVENTS_LOG)) return;
  const lines = fs.readFileSync(EVENTS_LOG, 'utf8').split('\n');
  for (const line of lines) {
    const trimmed = line.trim();
    if (!trimmed) continue;
    try {
      const rec = JSON.parse(trimmed);
      if (!rec.hex) continue;
      const parsed = parseEventRecord(rec);
      const key = `${parsed.tag}:${parsed.ringTs}:${parsed.hex}`;
      if (state.eventKeys.has(key)) continue;
      state.eventKeys.add(key);
      state.events.push(parsed);
      if (parsed.ringTs > state.maxRingTs) state.maxRingTs = parsed.ringTs;
    } catch {
      // skip malformed line
    }
  }
  state.events.sort((a, b) => a.ringTs - b.ringTs);
  // Estimate the boot time using the least delayed receipt across sessions.
  anchorEvents();
}

function anchorEvents() {
  let boot = Infinity;
  for (const event of state.events) {
    if (event.ringTs > 0) boot = Math.min(boot, event.ts - event.ringTs * 100);
  }
  if (!Number.isFinite(boot)) return;
  for (const event of state.events) {
    event.eventTimeMs = boot + event.ringTs * 100;
    event.dayKey = localDateKey(event.eventTimeMs);
    if (event.data?.samples && event.data.kind) {
      const b = Buffer.from(event.hex, 'hex');
      event.data = unpackRing5(b[0], b.subarray(6), event.eventTimeMs);
    }
  }
}

loadPersistedEvents();

const clients = new Set();

function broadcast(eventName, payload) {
  const chunk = `event: ${eventName}\ndata: ${JSON.stringify(payload)}\n\n`;
  for (const res of clients) {
    try {
      res.write(chunk);
    } catch {
      clients.delete(res);
    }
  }
}

function computeSummary(selectedDate = null) {
  const dayKey = selectedDate || localDateKey(Date.now());
  const availableDatesSet = new Set([localDateKey(Date.now())]);
  for (const ev of state.events) {
    if (ev.dayKey) availableDatesSet.add(ev.dayKey);
  }
  const availableDates = Array.from(availableDatesSet).sort();

  const dayEvents = state.events.filter((ev) => ev.dayKey === dayKey);
  if (ring5) {
    // Use the same overnight window, filtering and time units as the Worker.
    const row = ev => ({
      tag: ev.tag, ring_ts: ev.ringTs, event_time_ms: ev.eventTimeMs, day_key: ev.dayKey, hex: ev.hex,
    });
    const midnight = new Date(dayKey + 'T00:00:00');
    const prior = new Date(midnight);
    prior.setDate(prior.getDate() - 1);
    const priorKey = localDateKey(prior.getTime());
    const prevEveningRows = state.events
      .filter(ev => ev.dayKey === priorKey && ['0x5d', '0x6a', '0x60'].includes(ev.tag)).map(row);
    const summary = decodeDaySummary(dayEvents.map(row), state.profile, dayKey, availableDates,
      state.maxRingTs, state.events.length, {
        ring5: true, prevEveningRows, tzOffsetMin: midnight.getTimezoneOffset(),
      });
    // The local bridge has no Worker baseline query.
    const { readiness, ...local } = summary;
    return local;
  }
  const tagCounts = {};
  const tempSeries = [];
  const motionEvents = [];
  const activityMets = [];
  const hrSeries = [];
  const allHrBpms = [];
  const allIbis = [];
  const hrvSamples = [];
  const spo2Samples = [];
  const breathSamples = [];
  const sleepPhaseCounts = { deep: 0, light: 0, rem: 0, awake: 0 };
  let sleepDurationMin = 0;
  const logs = [];
  let totalSteps = 0;
  let activeSeconds = 0;
  let highIntensitySeconds = 0;
  let peakMet = 1.0;

  let activeKcalPerKg = 0;
  let totalKcalPerKg = 0;

  for (const ev of dayEvents) {
    tagCounts[ev.tag] = (tagCounts[ev.tag] || 0) + 1;
    if ((ev.tag === '0x46' || ev.tag === '0x69' || ev.tag === '0x75') && ev.data) {
      tempSeries.push({ ringTs: ev.ringTs, ts: ev.eventTimeMs, ...ev.data });
    } else if (ev.tag === '0x47' && ev.data) {
      motionEvents.push({ ringTs: ev.ringTs, ts: ev.eventTimeMs, ...ev.data });
      totalSteps += ev.data.estSteps || 0;
      if (ev.data.rhythmicGait || ev.data.highIntensity > 0) {
        activeSeconds += ev.data.motionSeconds || 0;
      }
      highIntensitySeconds += ev.data.highIntensity || 0;
      if (ev.data.estMet > peakMet) peakMet = ev.data.estMet;
      const met = ev.data.estMet || 1.0;
      totalKcalPerKg += (met * 3.5 / 200) * 0.5;
      activeKcalPerKg += (Math.max(0, met - 1.0) * 3.5 / 200) * 0.5;
    } else if (ev.tag === '0x50' && ev.data?.mets) {
      for (const [i, m] of ev.data.mets.entries()) {
        const ts = ev.eventTimeMs - (ev.data.mets.length - 1 - i) * 60000;
        activityMets.push({ ringTs: ev.ringTs, ts, met: m });
        if (m > peakMet) peakMet = m;
      }
    } else if ((ev.tag === '0x80' || ev.tag === '0x60' || ev.tag === '0x86') && ev.data) {
      if (Array.isArray(ev.data.ibiMs)) {
        for (const ibi of ev.data.ibiMs) allIbis.push(ibi);
      }
      if (Array.isArray(ev.data.hrBpm) && ev.data.hrBpm.length > 0) {
        for (const b of ev.data.hrBpm) allHrBpms.push(b);
        hrSeries.push({
          ringTs: ev.ringTs,
          ts: ev.eventTimeMs,
          bpm: ev.data.avgBpm || Math.round(ev.data.hrBpm.reduce((a, c) => a + c, 0) / ev.data.hrBpm.length),
          min: Math.min(...ev.data.hrBpm),
          max: Math.max(...ev.data.hrBpm),
          beats: ev.data.hrBpm.length,
        });
      }
    } else if (ev.tag === '0x5d' && ev.data) {
      for (const b of ev.data.hrBpm || []) {
        allHrBpms.push(b);
        hrSeries.push({ ringTs: ev.ringTs, ts: ev.eventTimeMs, bpm: b, min: b, max: b, beats: 1 });
      }
      for (const r of ev.data.rmssdMs || []) hrvSamples.push(r);
    } else if (ev.tag === '0x6f' && ev.data?.samples) {
      for (const s of ev.data.samples) spo2Samples.push(s);
    } else if ((ev.tag === '0x4b' || ev.tag === '0x4e' || ev.tag === '0x5a') && ev.data?.phases) {
      for (const ph of ev.data.phases) {
        if (sleepPhaseCounts[ph] !== undefined) sleepPhaseCounts[ph] += 1;
      }
    } else if (ev.tag === '0x76' && ev.data?.durationMin) {
      sleepDurationMin += ev.data.durationMin;
    } else if (ev.tag === '0x6a' && ev.data) {
      if (ev.data.breathRate > 5 && ev.data.breathRate < 40) breathSamples.push(ev.data.breathRate);
      if (ev.data.avgHr > 25 && ev.data.avgHr < 220) {
        allHrBpms.push(Math.round(ev.data.avgHr));
      }
    } else if ((ev.tag === '0x43' || ev.tag === '0x45') && ev.data?.text) {
      logs.push({ ringTs: ev.ringTs, ts: ev.eventTimeMs, tag: ev.tag, text: ev.data.text });
    }
  }

  // Compute HRV (RMSSD in ms) from consecutive IBIs or 0x5d HRV events
  let hrvRmssd = null;
  if (hrvSamples.length > 0) {
    hrvRmssd = Math.round(hrvSamples.reduce((a, b) => a + b, 0) / hrvSamples.length);
  } else if (allIbis.length >= 4) {
    const sqDiffs = [];
    for (let i = 1; i < allIbis.length; i++) {
      const diff = allIbis[i] - allIbis[i - 1];
      if (Math.abs(diff) < 250) sqDiffs.push(diff * diff);
    }
    if (sqDiffs.length >= 3) {
      hrvRmssd = Math.round(Math.sqrt(sqDiffs.reduce((a, b) => a + b, 0) / sqDiffs.length));
    }
  }

  const heartRate = allHrBpms.length > 0 ? {
    latest: allHrBpms[allHrBpms.length - 1],
    avg: Math.round(allHrBpms.reduce((a, b) => a + b, 0) / allHrBpms.length),
    min: Math.min(...allHrBpms),
    max: Math.max(...allHrBpms),
    beatCount: allHrBpms.length,
    series: hrSeries.slice(-120),
  } : null;

  const spo2Avg = spo2Samples.length > 0
    ? Number((spo2Samples.reduce((a, b) => a + b, 0) / spo2Samples.length).toFixed(1))
    : null;

  const breathAvg = breathSamples.length > 0
    ? Number((breathSamples.reduce((a, b) => a + b, 0) / breathSamples.length).toFixed(1))
    : null;

  const totalSleepEpochs = sleepPhaseCounts.deep + sleepPhaseCounts.light + sleepPhaseCounts.rem + sleepPhaseCounts.awake;
  const sleep = (sleepDurationMin > 0 || totalSleepEpochs > 0) ? {
    durationMin: sleepDurationMin || Math.round((totalSleepEpochs - sleepPhaseCounts.awake) * 0.5),
    phases: sleepPhaseCounts,
    totalEpochs: totalSleepEpochs,
  } : null;

  const latestTemp = tempSeries.length > 0 ? tempSeries[tempSeries.length - 1] : null;
  const weightKg = state.profile.weightKg;
  const heightM = state.profile.heightCm / 100;
  const estDistanceMiles = Number(((totalSteps * heightM * 0.43) / 1609.344).toFixed(2));

  return {
    selectedDate: dayKey,
    availableDates,
    totalEvents: dayEvents.length,
    allTimeEvents: state.events.length,
    maxRingTs: state.maxRingTs,
    tagCounts,
    heartRate,
    hrvRmssd,
    spo2Avg,
    breathAvg,
    sleep,
    latestTemp,
    tempSeries: tempSeries.slice(-120),
    motionCount: motionEvents.length,
    motionEvents: motionEvents.slice(-180),
    activityMets: activityMets.slice(-120),
    totalSteps,
    estDistanceMiles,
    activeSeconds,
    highIntensitySeconds,
    peakMet: Number(peakMet.toFixed(1)),
    activeKcalPerKg,
    totalKcalPerKg,
    activeKcal: Math.round(activeKcalPerKg * weightKg),
    totalKcal: Math.round(totalKcalPerKg * weightKg),
    recentLogs: logs.slice(-20).reverse(),
  };
}

function getSnapshot(selectedDate = null) {
  return {
    bluetoothState: state.bluetoothState,
    lockedRingTag: state.lockedRingTag,
    authKeyPreview: state.authKeyPreview,
    profile: state.profile,
    today: localDateKey(Date.now()),
    now: Date.now(),
    ring: state.ring,
    summary: computeSummary(selectedDate),
  };
}

function pushWire(dir, hex, decoded) {
  const entry = { ts: Date.now(), dir, hex: hex || null, decoded: decoded || null };
  state.wireLog.push(entry);
  if (state.wireLog.length > 250) state.wireLog.shift();
}

let scannerProc = null;
function sendScannerCommand(cmdObj) {
  if (!scannerProc || !scannerProc.stdin || scannerProc.killed) return false;
  scannerProc.stdin.write(JSON.stringify(cmdObj) + '\n');
  return true;
}

function writeOuraHex(id, hex) {
  return sendScannerCommand({
    cmd: 'write',
    id,
    characteristic: OURA_WRITE_UUID,
    hex,
    withResponse: true,
  });
}

let batchStart;
function requestEventBatch(id, startTs, count = 200) {
  batchStart = startTs;
  const buf = Buffer.alloc(11);
  buf[0] = 0x10;
  buf[1] = 0x09;
  buf.writeUInt32LE(startTs >>> 0, 2);
  buf[6] = Math.max(1, Math.min(250, count));
  buf.writeUInt32LE(0xffffffff, 7);
  state.ring.syncing = true;
  writeOuraHex(id, buf.toString('hex'));
}

function triggerAutoSync() {
  if (state.bluetoothState !== 'poweredOn') return;
  if (state.ring.status === 'connecting' || state.ring.syncing) return;
  if (state.ring.status !== 'connected' || !state.ring.id) {
    state.ring.autoAuthOnConnect = true;
    state.ring.autoDrainAfterAuth = true;
    sendScannerCommand({ cmd: 'connect_oura', ringTag: LOCKED_RING_TAG });
    return;
  }
  if (!state.ring.authenticated) {
    state.ring.pendingAuth = true;
    state.ring.autoDrainAfterAuth = true;
    writeOuraHex(state.ring.id, '2f012b');
    return;
  }
  writeOuraHex(state.ring.id, '0c00');
  requestEventBatch(state.ring.id, state.maxRingTs > 0 ? state.maxRingTs + 1 : 0, 200);
}

// Periodic background sync every 60s when a browser tab is open
setInterval(() => {
  if (clients.size > 0) {
    triggerAutoSync();
  }
}, 60000).unref();

function handleScannerEvent(ev) {
  if (ev.type === 'state') {
    state.bluetoothState = ev.message || 'unknown';
    if (clients.size) broadcast('update', getSnapshot());
    if (state.bluetoothState === 'poweredOn' && clients.size > 0) {
      triggerAutoSync();
    }
    return;
  }

  // Strictly only process advertisements for the configured ring
  if (ev.type === 'advertisement' || ev.type === 'connected') {
    if (!ev.isOura) return;
    const tag = extractOuraRingTag(ev.companyId, ev.manufacturerDataHex);
    if (tag !== LOCKED_RING_TAG || (state.ring.status === 'connected' && state.ring.id !== ev.id)) return;

    state.ring.id = ev.id || state.ring.id;
    if (ev.localName || ev.name) state.ring.name = /^Oura Ring [45]$/.test(ev.localName || ev.name) ? (ev.localName || ev.name) : state.ring.name;
    if (typeof ev.rssi === 'number' && ev.rssi !== 127) state.ring.rssi = ev.rssi;
    state.ring.lastSeen = Date.now();
    if (ev.manufacturerDataHex) {
      state.ring.mfgHex = ev.manufacturerDataHex;
      state.ring.advFlags = parseAdvFlags(ev.manufacturerDataHex);
    }
    broadcast('ring_ping', { ring: state.ring, now: Date.now() });
    return;
  }

  if (!ev.type || !ev.type.startsWith('gatt_')) return;

  if (ev.type === 'gatt_status') {
    if (ev.id && ev.id !== 'oura-auto') state.ring.id = ev.id;
    state.ring.status = ev.status || 'disconnected';
    state.ring.error = ev.error || null;
    if (state.ring.status === 'connected') {
      state.ring.authenticated = false;
      state.ring.syncing = false;
    } else if (state.ring.status === 'disconnected' || state.ring.status === 'failed') {
      state.ring.authenticated = false;
      state.ring.pendingAuth = false;
      state.ring.syncing = false;
    }
    pushWire('SYS', null, `Status: ${state.ring.status}${state.ring.error ? ' (' + state.ring.error + ')' : ''}`);
    if (clients.size) broadcast('update', getSnapshot());
    return;
  }

  if (ev.type === 'gatt_notify_state' && ev.characteristicUUID?.toUpperCase() === OURA_NOTIFY_UUID) {
    pushWire('SYS', null, ev.error ? `Notify error: ${ev.error}` : `Oura notify channel ${ev.notifying ? 'READY' : 'OFF'}`);
    if (ev.notifying && state.ring.autoAuthOnConnect && ev.id) {
      // Automatically authenticate the moment the notify channel is ready!
      state.ring.pendingAuth = true;
      writeOuraHex(ev.id, '2f012b');
    }
    if (clients.size) broadcast('update', getSnapshot());
    return;
  }

  if (ev.type === 'gatt_tx') {
    const hex = (ev.valueHex || '').toLowerCase();
    if (!hex.startsWith('2410') && !hex.startsWith('2f')) pushWire('TX', hex, decodeWireFrame(hex));
    if (clients.size) broadcast('update', getSnapshot());
    return;
  }

  if (ev.type === 'gatt_error') {
    state.ring.error = ev.error || 'GATT error';
    pushWire('ERR', null, state.ring.error);
    if (clients.size) broadcast('update', getSnapshot());
    return;
  }

  if (ev.type === 'gatt_rx' && ev.characteristicUUID?.toUpperCase() === OURA_NOTIFY_UUID && ev.valueHex) {
    const hex = ev.valueHex.toLowerCase();
    const bytes = Buffer.from(hex, 'hex');
    const decoded = decodeWireFrame(hex);
    if (!hex.startsWith('2f')) pushWire('RX', hex, decoded);

    // Nonce -> encrypt & reply immediately
    if (hex.startsWith('2f102c') && bytes.length === 18 && state.ring.pendingAuth) {
      const encryptedHex = encryptOuraNonce(AUTH_KEY_HEX, hex.slice(6));
      writeOuraHex(ev.id, '2f112d' + encryptedHex);
    }

    // Auth OK -> fetch version + battery + drain new events!
    if (hex === '2f022e00' && state.ring.pendingAuth) {
      state.ring.authenticated = true;
      state.ring.pendingAuth = false;
      writeOuraHex(ev.id, '0803000000');
      writeOuraHex(ev.id, '0c00');
      if (state.ring.autoDrainAfterAuth) {
        requestEventBatch(ev.id, state.maxRingTs > 0 ? state.maxRingTs + 1 : 0, 200);
      }
    } else if (hex.startsWith('2f022e') && hex !== '2f022e00') {
      state.ring.authenticated = false;
      state.ring.pendingAuth = false;
      state.ring.error = 'Auth rejected (wrong key — install custom key first on a factory-reset ring)';
    }

    // Version response
    if (bytes[0] === 0x09 && bytes.length >= 14) {
      if (bytes[2] === 2 && bytes[3] === 1 && bytes[4] === 0) state.ring.name = 'Oura Ring 5';
      const mac = bytes.length >= 20
        ? Array.from(bytes.subarray(14, 20)).map((b) => b.toString(16).padStart(2, '0')).join(':')
        : state.ring.version.mac;
      state.ring.version = {
        api: `${bytes[2]}.${bytes[3]}.${bytes[4]}`,
        firmware: `${bytes[5]}.${bytes[6]}.${bytes[7]}`,
        bootloader: `${bytes[8]}.${bytes[9]}.${bytes[10]}`,
        btStack: `${bytes[11]}.${bytes[12]}.${bytes[13]}`,
        mac,
      };
    }

    // Battery response
    if (bytes[0] === 0x0d && bytes.length >= 4) {
      if (bytes[2] > 100) return;
      const extended = bytes.length === 8 && bytes[1] === 6;
      state.ring.battery = { level: bytes[2], chargeState: extended ? null : bytes[3], updatedAt: Date.now() };
      if (extended && state.ring.advFlags) state.ring.advFlags.fullyCharged = bytes[2] === 100;
    }

    // History/telemetry event (>= 0x40)
    if (bytes.length >= 6 && bytes[0] >= 0x40 && bytes[1] === bytes.length - 2) {
      const nowMs = Date.now();
      const ringTs = bytes.readUInt32LE(2);
      const refMax = Math.max(state.maxRingTs, ringTs);
      const eventTimeMs = nowMs - Math.max(0, refMax - ringTs) * 100;
      const rec = {
        ts: nowMs,
        eventTimeMs,
        dayKey: localDateKey(eventTimeMs),
        ringTs,
        tag: '0x' + bytes[0].toString(16).padStart(2, '0'),
        len: bytes.length,
        hex,
      };
      const parsed = parseEventRecord(rec);
      const key = `${parsed.tag}:${parsed.ringTs}:${parsed.hex}`;
      if (!state.eventKeys.has(key)) {
        state.eventKeys.add(key);
        state.events.push(parsed);
        if (parsed.ringTs > state.maxRingTs) state.maxRingTs = parsed.ringTs;
        try {
          fs.appendFileSync(EVENTS_LOG, JSON.stringify(rec) + '\n', { mode: 0o600 });
        } catch (err) {
          state.ring.error = 'Unable to save events: ' + err.code;
          if (once) finishSession(state.ring.error);
        }
      }
    }

    // Batch summary (0x11) -> auto-paginate if remaining > 0 and we actually received events
    if (bytes[0] === 0x11 && bytes.length >= 8) {
      const returned = bytes[2];
      const remaining = bytes.readUInt32LE(4);
      state.ring.remainingEvents = remaining;
      state.ring.lastSyncAt = Date.now();
      if (remaining > 0 && state.ring.syncing) {
        if (!returned || state.maxRingTs < batchStart) {
          state.ring.syncing = false;
          state.ring.error = 'History cursor stalled with records remaining';
          if (once) finishSession(state.ring.error);
          return;
        }
        if (once) sessionTimeout.refresh();
        requestEventBatch(ev.id, state.maxRingTs + 1, 200);
      } else {
        state.ring.syncing = false;
        anchorEvents();
        if (!once) void pushRecentEventsToCloudflare().catch(e => console.error(e.message));
      }
    }

    if (clients.size && !state.ring.syncing) broadcast('update', getSnapshot());
  }
}

// A single foreground session uses a fresh, exact advertisement. No web
// listener, reconnect loop or automatic enrollment on failure. Cloud upload is optional.
const initialCount = state.events.length;
let sessionId, phase = 'waiting', finished = false;
function finishSession(error) {
  if (finished) return;
  finished = true;
  if (error) console.error(error);
  else {
    const { version, battery } = state.ring;
    console.log(JSON.stringify({ firmware: version.firmware, battery, tags: computeSummary().tagCounts,
      stored: state.events.length, added: state.events.length - initialCount, remaining: state.ring.remainingEvents }));
  }
  if (sessionId) sendScannerCommand({ cmd: 'disconnect', id: sessionId });
  clearTimeout(sessionTimeout);
  setTimeout(() => scannerProc.kill(), 300);
  if (error) process.exitCode = 1;
  else void pushRecentEventsToCloudflare().catch(e => {
    console.error('Local sync saved. Upload failed:', e.message);
    process.exitCode = 1;
  });
}
function handleSession(ev) {
  if (finished) return;
  if (ev.type === 'state') {
    if (!['poweredOn','unknown','resetting'].includes(ev.message)) finishSession(ev.message);
    return;
  }
  if (ev.type === 'advertisement') {
    if (sessionId || !ev.connectable || !ev.serviceUUIDs?.includes(OURA_SERVICE)) return;
    const observed = ev.manufacturerDataHex ?? '';
    if (frame ? observed !== frame : !/^b20204[0-9a-f]{4}01$/.test(observed)
      || observed.slice(8, 10) !== LOCKED_RING_TAG || parseAdvFlags(observed).pairingMode) return;
    sessionId = ev.id;
    handleScannerEvent(ev);
    phase = 'connecting';
    console.log(phase);
    sendScannerCommand({cmd: 'connect', id: sessionId});
    return;
  }
  if (!sessionId || ev.id !== sessionId) return;
  if (ev.error || (ev.type === 'gatt_status' && ['failed','disconnected'].includes(ev.status))) {
    return finishSession(ev.error || ev.status);
  }
  if (ev.type === 'gatt_notify_state' && ev.characteristicUUID === OURA_NOTIFY_UUID && ev.notifying && phase === 'connecting') {
    phase = 'checking version';
    writeOuraHex(sessionId, '0803000000');
    return;
  }
  if (ev.type === 'gatt_notify_state') return;
  if (ev.type === 'gatt_rx' && ev.characteristicUUID === OURA_NOTIFY_UUID) {
    const hex = ev.valueHex;
    if (phase === 'checking version') {
      if (!/^0912[0-9a-f]{36}$/.test(hex)) return finishSession('Unrecognized version reply');
      handleScannerEvent(ev);
      console.log('Firmware', state.ring.version.firmware);
      if (pair) {
        if (state.ring.version.api !== '2.1.0' || state.ring.version.firmware !== '2.2.14') return finishSession('Unexpected firmware for enrollment');
        AUTH_KEY_HEX = loadOrCreateAuthKey();
        phase = 'enrolling';
        writeOuraHex(sessionId, '2410' + AUTH_KEY_HEX);
        return;
      }
    } else if (phase === 'enrolling') {
      if (hex !== '250100') return finishSession('Enrollment was not acknowledged. Key retained locally.');
      console.log('Enrollment acknowledged');
    } else {
      if (hex.startsWith('2f022f') || (hex.startsWith('2f022e') && hex !== '2f022e00')) return finishSession('Authentication required or rejected');
      handleScannerEvent(ev);
      if (hex === '2f022e00') {
        phase = 'syncing';
        console.log('Authenticated');
      }
      if (phase === 'syncing' && state.ring.lastSyncAt && !state.ring.syncing && state.ring.battery) finishSession();
      return;
    }
    phase = 'authenticating';
    state.ring.pendingAuth = true;
    writeOuraHex(sessionId, '2f012b');
    return;
  }
  handleScannerEvent(ev);
}

function startScanner() {
  if (!fs.existsSync(SCANNER_BIN)) throw new Error('Build the Swift scanner before starting the bridge');
  scannerProc = spawn(SCANNER_BIN, [], { stdio: ['pipe', 'pipe', 'pipe'] });
  const rl = readline.createInterface({ input: scannerProc.stdout });
  rl.on('line', (line) => {
    const trimmed = line.trim();
    if (!trimmed.startsWith('{')) return;
    try {
      (once ? handleSession : handleScannerEvent)(JSON.parse(trimmed));
    } catch {
      if (once) finishSession("Invalid scanner event");
    }
  });
  scannerProc.stderr.on('data', (chunk) => process.stderr.write(`[ble-scanner] ${chunk}`));
  scannerProc.on('exit', () => {
    if (once) return finishSession('Scanner exited');
    state.bluetoothState = 'restarting';
    if (clients.size) broadcast('update', getSnapshot());
    setTimeout(startScanner, 2000);
  });
}

function readJsonBody(req) {
  return new Promise((resolve, reject) => {
    let raw = '';
    req.on('data', (chunk) => {
      raw += chunk;
      if (raw.length > 65536) reject(new Error('Body too large'));
    });
    req.on('end', () => {
      try {
        resolve(raw ? JSON.parse(raw) : {});
      } catch (err) {
        reject(err);
      }
    });
    req.on('error', reject);
  });
}

const server = http.createServer(async (req, res) => {
  const url = new URL(req.url || '/', `http://${req.headers.host}`);

  if (url.pathname === '/' || url.pathname === '/index.html') {
    fs.readFile(INDEX_HTML, (err, data) => {
      if (err) {
        res.writeHead(500, { 'Content-Type': 'text/plain' });
        res.end('Failed to read index.html');
        return;
      }
      res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-cache' });
      res.end(data);
    });
    return;
  }

  if (url.pathname === '/api/state') {
    const selectedDate = url.searchParams.get('date') || null;
    res.writeHead(200, { 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-cache' });
    res.end(JSON.stringify(getSnapshot(selectedDate)));
    return;
  }

  if (req.method === 'POST' && url.pathname === '/api/profile') {
    try {
      const body = await readJsonBody(req);
      state.profile = saveProfile({ ...state.profile, ...body });
      if (clients.size) broadcast('update', getSnapshot());
      res.writeHead(200, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ ok: true, profile: state.profile }));
    } catch (err) {
      res.writeHead(400, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ ok: false, error: err.message }));
    }
    return;
  }

  if (req.method === 'POST' && url.pathname.startsWith('/api/ring/')) {
    try {
      const body = await readJsonBody(req);
      const action = url.pathname.slice('/api/ring/'.length);

      if (action === 'connect') {
        state.ring.autoAuthOnConnect = true;
        state.ring.autoDrainAfterAuth = true;
        const ok = sendScannerCommand({ cmd: 'connect_oura', ringTag: LOCKED_RING_TAG });
        res.writeHead(ok ? 200 : 503, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ ok }));
        return;
      }

      if (action === 'disconnect') {
        const ok = sendScannerCommand({ cmd: 'disconnect', id: state.ring.id });
        res.writeHead(ok ? 200 : 503, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ ok }));
        return;
      }

      if (action === 'sync') {
        if (state.ring.status !== 'connected' || !state.ring.id) {
          state.ring.autoAuthOnConnect = true;
          state.ring.autoDrainAfterAuth = true;
          const ok = sendScannerCommand({ cmd: 'connect_oura', ringTag: LOCKED_RING_TAG });
          res.writeHead(ok ? 200 : 503, { 'Content-Type': 'application/json' });
          res.end(JSON.stringify({ ok, mode: 'connecting' }));
          return;
        }
        if (!state.ring.authenticated) {
          state.ring.pendingAuth = true;
          state.ring.autoDrainAfterAuth = true;
          writeOuraHex(state.ring.id, '2f012b');
          res.writeHead(200, { 'Content-Type': 'application/json' });
          res.end(JSON.stringify({ ok: true, mode: 'authenticating' }));
          return;
        }
        writeOuraHex(state.ring.id, '0c00');
        const fromStart = Boolean(body.fullResync);
        requestEventBatch(state.ring.id, fromStart ? 0 : (state.maxRingTs > 0 ? state.maxRingTs + 1 : 0), 200);
        res.writeHead(200, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ ok: true, mode: 'syncing' }));
        return;
      }

      if (saved?.ringTag && ['install-key', 'raw-hex'].includes(action)) {
        res.writeHead(403, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ ok: false, error: 'Managed pairing only allows sync operations' }));
        return;
      }
      if (action === 'install-key') {
        if (!state.ring.id || state.ring.status !== 'connected') {
          res.writeHead(400, { 'Content-Type': 'application/json' });
          res.end(JSON.stringify({ ok: false, error: 'Ring not connected' }));
          return;
        }
        const ok = writeOuraHex(state.ring.id, '2410' + AUTH_KEY_HEX);
        res.writeHead(ok ? 200 : 503, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ ok }));
        return;
      }

      if (action === 'raw-hex') {
        if (!state.ring.id || state.ring.status !== 'connected' || !body.hex) {
          res.writeHead(400, { 'Content-Type': 'application/json' });
          res.end(JSON.stringify({ ok: false, error: 'Ring not connected or missing hex' }));
          return;
        }
        const ok = writeOuraHex(state.ring.id, String(body.hex).trim());
        res.writeHead(ok ? 200 : 503, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ ok }));
        return;
      }

      if (action === 'clear-log') {
        state.wireLog = [];
        if (clients.size) broadcast('update', getSnapshot());
        res.writeHead(200, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ ok: true }));
        return;
      }

      res.writeHead(404, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ ok: false, error: 'Unknown action' }));
    } catch (err) {
      res.writeHead(400, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ ok: false, error: err.message }));
    }
    return;
  }

  if (url.pathname === '/events') {
    res.writeHead(200, {
      'Content-Type': 'text/event-stream',
      'Cache-Control': 'no-cache',
      Connection: 'keep-alive',
    });
    res.write(`event: update\ndata: ${JSON.stringify(getSnapshot())}\n\n`);
    clients.add(res);
    // Auto-connect & sync immediately on page load
    triggerAutoSync();

    const keepAlive = setInterval(() => {
      try {
        res.write(': keepalive\n\n');
      } catch {
        clearInterval(keepAlive);
        clients.delete(res);
      }
    }, 15000);

    req.on('close', () => {
      clearInterval(keepAlive);
      clients.delete(res);
    });
    return;
  }

  res.writeHead(404, { 'Content-Type': 'text/plain' });
  res.end('Not found');
});

startScanner();

let sessionTimeout;
if (once) sessionTimeout = setTimeout(() => finishSession('Timeout while ' + phase), 90000);
else server.listen(PORT, '127.0.0.1', () => {
  console.log(`Oura Local Companion listening at http://127.0.0.1:${PORT}`);
});

function shutdown() {
  if (scannerProc) scannerProc.kill('SIGTERM');
  server.close(() => process.exit(0));
}
process.on('SIGINT', shutdown);
process.on('SIGTERM', shutdown);
