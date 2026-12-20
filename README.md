# Cracked Oura

Direct Bluetooth Low Energy (BLE) telemetry, binary event decoding, $0/month Cloudflare Workers + D1 storage, a native SwiftUI + TCA iOS companion app (with Home Screen, Lock Screen & Dynamic Island widgets), and a Streamable HTTP **MCP server** for AI fitness agents — built for an **Oura Ring 4** without using the Oura cloud or subscription.

> Read the full story & engineering write-up: **[Cracking My Own Oura Ring](https://sawyerbillings.com/cracking-my-oura-ring.html)**

**Oura Ring 5** — [See the tested Ring 5 setup and feature matrix](RING5.md) for live BPM, authenticated history, local sync and the iOS companion. The walkthrough below describes the original Ring 4 setup. Skip its reset and key installation steps on an enrolled ring.

---

> [!CAUTION]
> ## Disclaimer — Independent Research Only
>
> - **Not Affiliated with Oura:** This project is an independent, unofficial research project. It is **not affiliated with, endorsed by, sponsored by, or connected to Oura Health Oy** in any way. "Oura" and "Oura Ring" are trademarks of Oura Health Oy.
> - **Research & Educational Purposes Only:** All code, protocol notes, and tools in this repository are published strictly for personal interoperability research and educational purposes on hardware **you personally own**.
> - **Use Entirely at Your Own Risk:** This project involves factory-resetting your ring and sending raw BLE GATT commands. The authors take **zero responsibility** for any harm, bricked hardware, voided warranty, firmware incompatibility, data loss, or accidentally interacting with a ring you do not own.
> - **Not a Medical Device:** Decoded metrics (heart rate, HRV, steps, calories, skin temperature, sleep) are experimental approximations derived from reverse-engineered binary payloads and must **not** be used for medical diagnosis or treatment.

---

![Cloudflare-Hosted Oura Ring 4 Dashboard](screenshots/dashboard-hero.png)

## Architecture

```text
Oura Ring 4 (BLE GATT 98ED0001-...)
   │
   ├──► macOS Local Bridge (scanner.swift + server.mjs)
   │        • Initial discovery, ring-tag lock, AES-128 key provisioning
   │
   └──► Native iOS Companion App (SwiftUI + TCA + CoreBluetooth)
            • Background BLE relay + SceneKit 3D ring + Widgets + Live Activity
            │
            ▼  POST /api/ingest (Bearer SYNC_TOKEN)
   Cloudflare Worker + D1 SQLite (cloudflare/)
            ├──► Static Web Dashboard (/) — WebGL 3D ring, charts, date picker
            ├──► JSON API (/api/state, /api/ingest, /api/profile)
            └──► Streamable HTTP MCP Server (/mcp, Bearer MCP_TOKEN)
                     └──► Grok Bot, Claude, Cursor & custom fitness agents
```

---

## Protocol Findings (Oura Ring 4, FW `2.7.0`)

### 1. Manufacturer Beacon (`0x02B2`) & Multi-Ring Isolation
Oura Ring 4 rotates its BLE privacy MAC address (RPA) every ~15 minutes (or ~1.1s on rejected connects), so MAC filtering doesn't work. However, its 6-byte manufacturer payload (Bluetooth SIG Company ID `0x02B2`, Oura Health Oy) includes a stable per-ring tag byte:

```text
b202  04  <flags>  <ring_tag>  01

Example flags observed:
  0x62 = on charger
  0x60 = off charger
  0x66 = fully charged / updated
  0x65 = factory-reset pairing mode
```

If there are **multiple Oura rings in your household**, inspect byte 4 (`<ring_tag>`) while putting *your* ring on and off the charger so you lock the scanner, server, and iOS app strictly to your own ring tag and never touch anyone else's ring.

### 2. GATT Service & AES-128-ECB Handshake
- **Custom Service:** `98ED0001-A541-11E4-B6A0-0002A5D5C51B`
  - Write characteristic: `98ED0002-A541-11E4-B6A0-0002A5D5C51B`
  - Notify characteristic: `98ED0003-A541-11E4-B6A0-0002A5D5C51B`
- **Unauthenticated commands:**
  - `0803000000` → Get Version (`0912 ...` API, FW, Bootloader, BT stack)
  - `0c00` → Get Battery (returns `2f022f01` `UNAUTHENTICATED` until authenticated)
- **Key provisioning (only accepted after factory reset in pairing mode):**
  - `TX -> 2410 <16-byte-aes-key>` → `RX <- 250100` (OK)
- **Challenge-response authentication:**
  - `TX -> 2f012b` → `RX <- 2f102c <15-byte-nonce>`
  - Encrypt the 15-byte nonce with `AES-128-ECB` (PKCS7 padding) using your 16-byte key
  - `TX -> 2f112d <16-byte-ciphertext>` → `RX <- 2f022e00` (`AUTH OK`)
- **Draining stored events:**
  - `TX -> 1009 <startTs uint32 LE> <maxCount uint16 LE> ffffffff` (auto-paginated on `0x11` batch summary packets)

### 3. Hardware Clock & Decoded Event Tags
Every packet carries an embedded 32-bit little-endian `ring_ts` hardware clock (bytes 2–5) ticking in exact **100 ms deciseconds** (`+300` per 30-second motion window, `+600` per 60-second temperature sample). The Cloudflare Worker anchors the ring's boot epoch (`ring_boot_ms = min(event_time_ms - ring_ts * 100)`) to reconstruct true occurrence timestamps and cross-midnight `day_key`s even when events sit offline in flash and sync hours later.

| Tag | Meaning |
| --- | --- |
| `0x43` | ASCII firmware/driver debug logs (e.g., `acm_bma456` Bosch accelerometer) |
| `0x45` | ASCII ring state transitions (`chg. stopped`, `hr enable`, `orientation`) |
| `0x46` / `0x69` / `0x75` | 3-channel skin temperature (`uint16 LE / 100` °C) |
| `0x47` | 30-second motion windows (orientation, motion seconds, rhythmic gait, low/high intensity bitfields → steps & METs) |
| `0x50` | Recorded Activity MET arrays (1-minute samples) |
| `0x80` | Optical green-LED PPG heartbeat intervals → BPM & HRV (RMSSD) |
| `0x6b` / `0x6c` / `0x6d` | Overnight sleep / PPG session / wear-state telemetry |

---

## Step-by-Step Setup

### Prerequisites
- macOS with Bluetooth (for initial BLE discovery & key provisioning)
- Swift toolchain (`swiftc`, included with Xcode Command Line Tools)
- Node.js **22.19+** (for local bridge & Wrangler)
- Free Cloudflare account (for Workers + D1)
- *(Optional)* Xcode 16+ & [XcodeGen](https://github.com/yonaskolb/XcodeGen) (for the native iOS app & widgets)

---

### Step 1 — Compile the macOS BLE Scanner & Identify Your Ring Tag

```bash
swiftc -O -framework CoreBluetooth -framework Foundation scanner.swift -o ble-scanner
```

Run the local bridge:

```bash
node server.mjs
```

Watch the logs (or open `http://localhost:8787`) as you place your ring on and off the charger to confirm your ring's unique tag byte (`b202 04 <flags> <ring_tag> 01`). Update the target ring tag in:
- `scanner.swift`
- `server.mjs`
- `ios/CrackedOura/Dependencies/OuraBluetoothClient.swift`

---

### Step 2 — Factory Reset & Provision Your Own AES-128 Key

1. Factory reset your Oura Ring 4 so it enters pairing mode (`flags = 0x65`).
2. **Important macOS tip:** If your Mac previously paired with the ring, open **System Settings → Bluetooth** and **Forget This Device** (`Oura Ring 4`) to avoid `Peer removed pairing information` errors.
3. Generate a random 16-byte (32 hex char) AES-128 key and save it to `oura-key.json` (gitignored):
   ```json
   { "keyHex": "<32-char-random-hex>" }
   ```
4. Connect via the local bridge (`server.mjs`) to send `2410 <key>` (`250100`), authenticate (`2f022e00`), and verify you can read battery (`0c00`) and drain events (`1009`).

---

### Step 3 — Deploy the $0/month Cloudflare Backend (Workers + D1 + MCP)

```bash
cd cloudflare
npm install

# 1. Create the D1 database
npx wrangler d1 create cracked-oura-db

# 2. Copy the example config and paste your new database_id
cp wrangler.jsonc.example wrangler.jsonc

# 3. Apply the D1 schema migration
npm run db:migrate:remote

# 4. Upload your write/ingest secret (used by iOS app / Mac bridge)
npx wrangler secret put SYNC_TOKEN

# 5. Use a separate MCP secret. MCP can edit tags and activities.
npx wrangler secret put MCP_TOKEN

# 6. Skip this command when using the Access configuration in RING5.md
npx wrangler secret put DASHBOARD_PASSWORD

# 7. Deploy Worker + Static Web Dashboard + MCP Server
npm run deploy
```

For a private deployment set `REQUIRE_AUTH` to `"true"` in Wrangler vars and follow the [Cloudflare Access setup](RING5.md#cloudflare-access) for a dedicated browser hostname. With standalone password authentication, your dashboard will be live at `https://<your-worker>.workers.dev` and your MCP server at `https://<your-worker>.workers.dev/mcp`.

---

### Step 4 — Build & Install the Native iOS Companion App

> **Note:** Stop `node server.mjs` on your Mac and forget the ring in macOS Bluetooth Settings before connecting from your iPhone — the ring only holds one active BLE bond at a time.

```bash
cd ios

# 1. Create your gitignored local config
cp CrackedOura/App/LocalConfig.swift.example CrackedOura/App/LocalConfig.swift
# Edit LocalConfig.swift with your Worker URL, SYNC_TOKEN, and 32-char ringAuthKeyHex

# 2. Update bundleIdPrefix / App Group in project.yml and entitlements to your own team/domain
# 3. Generate the Xcode project
xcodegen generate

# 4. Open in Xcode, select your Development Team, and run on your iPhone
open CrackedOura.xcodeproj
```

The iOS app uses **SwiftUI + The Composable Architecture (TCA)**, `CoreBluetooth` (with State Restoration) + `BGAppRefreshTask` (background BLE refresh requested after 30 minutes, scheduled by iOS) + `CommonCrypto` for AES-128-ECB auth, `SceneKit` for the 3D brushed titanium ring, `Swift Charts` (5m/10m/15m bucketed timelines with min–max bands and scrub haptics), and `WidgetKit` / `ActivityKit` for Home Screen, Lock Screen, and Dynamic Island Live Activities.

---

### Step 5 — Connect AI Fitness Agents via MCP (`/mcp`)

The Cloudflare Worker exposes a stateless **MCP Streamable HTTP** endpoint (`2025-03-26` & `2024-11-05`) at `/mcp`, authenticated via `Authorization: Bearer <MCP_TOKEN>`.

#### Available MCP Tools (16)
- `get_fitness_context_brief` — Single-call coaching snapshot (profile, battery/sync freshness, today's metrics, high-HR intervals, recent tags, and 7-day averages)
- `get_daily_summary` — Full decoded biometrics for today or any `YYYY-MM-DD`
- `get_heart_rate_timeline` — Full-day optical PPG heart rate time series with `start_time`/`end_time`, pagination (`offset`/`limit`), and optional `bucket_minutes`
- `get_activity_and_effort` — Full-day 30-second motion/effort windows, METs, and high-effort bursts with `start_time`/`end_time`, `min_met`, pagination, and optional `bucket_minutes`
- `get_temperature_trend` — Full-day skin temperature timeline (`°F` / `°C`) with `start_time`/`end_time` and pagination
- `get_multi_day_trends` — 1–30 day rollups and averages
- `get_sleep_analysis` — Estimated sleep stages and overnight vitals
- `get_activities` / `tag_activity` / `delete_activity` — Review and manage logged activities
- `get_readiness_and_recovery` — Rolling 14-day baselines (HRV, resting HR, skin temp deviation) + prior-day strain → 0–100 readiness breakdown
- `get_daytime_stress_and_zones` — Cardio HR Zones (`Z1–Z5`) and Daytime Autonomic State (`Restorative`, `Relaxed`, `Engaged`, `Stressed`)
- `log_tag` / `list_tags` / `delete_tag` — Agent write-back annotations (`user_tags` in D1) for workouts, sauna, cold plunge, meals, caffeine, etc.
- `list_available_dates` — All synced dates in D1 with event counts

#### Available MCP Resources
- `oura://today` · `oura://profile` · `oura://trends/7d`

#### Client Configuration Example
```json
{
  "mcpServers": {
    "cracked-oura": {
      "url": "https://<your-worker>.workers.dev/mcp",
      "headers": {
        "Authorization": "Bearer <YOUR_MCP_TOKEN>"
      }
    }
  }
}
```

---

## Repository Layout

```text
├── scanner.swift            # Native macOS CoreBluetooth scanner & GATT CLI
├── server.mjs               # Local Node.js BLE bridge, key provisioner & decoder
├── index.html               # Local web dashboard
├── cloudflare/
│   ├── src/index.ts         # Cloudflare Worker HTTP API + static assets
│   ├── src/decoder.ts       # Binary Oura Ring 4 event decoder
│   ├── src/mcp.ts           # Streamable HTTP MCP server for AI agents
│   ├── migrations/          # D1 SQLite schema
│   ├── public/index.html    # Hosted web dashboard (WebGL 3D ring + charts)
│   └── wrangler.jsonc.example
└── ios/
    ├── project.yml          # XcodeGen project spec (App + Widget Extension)
    ├── CrackedOura/         # SwiftUI + TCA app, CoreBluetooth + AES-128 client
    ├── CrackedOuraWidgets/  # Home Screen, Lock Screen & Dynamic Island Live Activity
    └── Shared/              # App Group models & shared widget store
```

## License

[MIT](LICENSE) — provided "AS IS", without warranty of any kind.
