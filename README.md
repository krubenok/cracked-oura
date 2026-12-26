<picture>
  <source media="(prefers-color-scheme: dark)" srcset="screenshots/oura-local-dark.png">
  <img src="screenshots/oura-local.png" alt="Oura Local" width="96" height="96">
</picture>

# Oura Local

Read your own **Oura Ring 4 or Ring 5** over Bluetooth. Run a local dashboard on a Mac, or sync directly from an iPhone to a Cloudflare Worker and D1 database you control. The companion includes widgets, a Live Activity and an offline upload queue. The hosted dashboard and MCP server use the same decoder. Neither client needs an Oura cloud login.

This fork extends [sbilling/cracked-oura](https://github.com/sbilling/cracked-oura) and its [original Ring 4 research](https://sawyerbillings.com/cracking-my-oura-ring.html). We tested one Ring 5 with firmware **2.2.14** and device API **2.1.0**. Other versions remain unverified.

| What you want to do | Start here |
| --- | --- |
| Check a Ring 5 without changing its pairing | [Read-only discovery and heart rate](RING5.md#repeat-the-test) |
| Sync a Ring 5 already enrolled with this project | [Mac sync and local dashboard](RING5.md#authenticated-sync) |
| Move sync to an iPhone | [Worker setup](#hosted-dashboard-and-iphone) and [handoff notes](RING5.md#personal-worker-and-iphone) |
| Read the evidence and limitations | [Ring 5 field notes](RING5.md#what-changed-from-ring-4) |
| Use the original Ring 4 path | [Ring 4 protocol notes](#ring-4-protocol-notes) and [setup](#ring-4-setup) |

## What worked on Ring 5

The Ring 5 still advertises the Ring 4 service. The first connection was most reliable on a powered charger with the other Bluetooth client disconnected. After enrollment, both the Mac and iPhone reconnected while the ring was worn. We stopped the Mac sync client before handing off to the phone and kept the existing Mac pairing.

- **Live heart rate** comes from the standard Bluetooth Heart Rate Service. Check skin contact before accepting a measurement. The Mac received live BPM. The iOS app includes a two-minute check with the same contact rule.
- **Battery and history** required device authentication. The Ring 5 returned a longer battery reply and recorded movement and temperature in packed samples. The decoder places earlier samples before each packet's timestamp.
- **Sleep** crossed midnight. Five-minute heart rate and HRV measurements appeared before the ring supplied its final bedtime interval. A later sync can refine the estimate. A missing oxygen reading stays blank.
- **Offline recovery** worked after D1 stopped accepting requests. The phone held unsent records and replayed them after the daily limit reset. See [D1 usage and recovery](RING5.md#database-usage-and-interrupted-uploads) for the storage format, measured row costs and retry tests.

Steps, calories, sleep stages, breathing and readiness are estimates. This project does not reproduce Oura's proprietary scores or full membership feature set.

> [!IMPORTANT]
> This independent project has no affiliation with Oura Health Oy. Use it only with your own hardware. A factory reset erases unsynced ring data. Keep the device key, tokens, Bluetooth captures and health history private. The results are experimental and unsuitable for medical decisions.

![Cloudflare-Hosted Oura Ring 4 Dashboard](screenshots/dashboard-hero.png)

## Architecture

```text
Oura Ring 4 or 5 (Bluetooth LE)
   │
   ├──► macOS Local Bridge (scanner.swift + server.mjs)
   │        • Local history and dashboard at 127.0.0.1:4173
   │        • Optional forwarding to the same Worker
   │
   └──► Native iOS Companion App (SwiftUI + TCA + CoreBluetooth)
            • Background refresh, protected upload queue, widgets and Live Activity
            │
            ▼  POST /api/ingest (Bearer SYNC_TOKEN)
   Cloudflare Worker + D1 SQLite (cloudflare/)
            ├──► Web dashboard (Cloudflare Access or a standalone password)
            ├──► JSON API (/api/state, /api/ingest, /api/profile)
            └──► Streamable HTTP MCP Server (/mcp, Bearer MCP_TOKEN)
                     └──► Grok Bot, Claude, Cursor & custom fitness agents
```

---

## Ring 4 protocol notes

These observations came from Ring 4 firmware `2.7.0`. Use the [Ring 5 record guide](RING5.md#ring-5-packed-records) for the newer packed formats.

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

## Ring 4 setup

For the original Ring 4 path, use a Mac with Bluetooth, Swift and Node.js 22.19 or newer. For Ring 5, follow the [separate discovery and enrollment guide](RING5.md#repeat-the-test). An already enrolled ring should reuse its existing key.

### Step 1 — Build the scanner and identify the ring

Run these commands from the repository root.

```sh
mkdir -p .build
swiftc -O scanner.swift -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist \
  -Xlinker Bluetooth.plist -o .build/ble-scanner
.build/ble-scanner --duration 30
```

Compare the six-byte manufacturer frame as you place your ring on and off the charger. Confirm which ring you have before connecting. The two hex digits after the flags are the ring tag. Set `OURA_RING_TAG` to those digits when running the Ring 4 bridge. Use the same tag with a `0x` prefix for the Worker's `RING_ID`.

### Step 2 — Factory Reset & Provision Your Own AES-128 Key

1. Factory reset your Oura Ring 4 so it enters pairing mode (`flags = 0x65`).
2. **Important macOS tip:** If your Mac previously paired with the ring, open **System Settings → Bluetooth** and **Forget This Device** (`Oura Ring 4`) to avoid `Peer removed pairing information` errors.
3. Generate a random 16-byte (32 hex char) AES-128 key and save it to `oura-key.json` (gitignored):
   ```json
   { "keyHex": "<32-char-random-hex>" }
   ```
4. Connect via the local bridge (`server.mjs`) to send `2410 <key>` (`250100`), authenticate (`2f022e00`), and verify you can read battery (`0c00`) and drain events (`1009`).

---

Once enrolled, run `node server.mjs` and open <http://127.0.0.1:4173>. The Mac can operate without a Worker.

## Hosted dashboard and iPhone

### Deploy the Worker

The iPhone uses your Worker for storage and daily summaries. Read [the Access and client configuration](RING5.md#cloudflare-access) before publishing a dashboard. The free tier has [daily database limits](https://developers.cloudflare.com/d1/platform/pricing/).

```sh
cd cloudflare
npm ci
npx wrangler whoami
npx wrangler d1 create cracked-oura-db
cp wrangler.jsonc.example wrangler.jsonc
```

In the ignored `wrangler.jsonc`, enter the database ID, set `vars.RING_ID` to your ring's tag and set `vars.REQUIRE_AUTH` to the string `"true"`. Configure all four Access variables for a private browser hostname, or choose a dashboard password. Keep `assets.run_worker_first` enabled. Use different secrets for sync and MCP. The MCP token can edit tags and activities.

```sh
npm run db:migrate:remote
npx wrangler secret put SYNC_TOKEN
npx wrangler secret put MCP_TOKEN
# Only for a standalone password deployment
npx wrangler secret put DASHBOARD_PASSWORD
npm run deploy
```

Use the Worker URL for the phone and `/mcp`. When Access is enabled, open the custom hostname in your browser. A signed-out browser should encounter Access there, and an anonymous request to the Worker’s `/api/state` should return HTTP 401.

### Upgrade an existing Worker

In `cloudflare/`, keep your current configuration and secrets. Apply [D1 migrations](https://developers.cloudflare.com/d1/reference/migrations/) before deploying the Worker. Migration `0005_ring_packs.sql` adds empty tables and lookup indexes for future uploads. Existing packets remain in `ring_events`. New packets go to `ring_packs`. All clients use the same state API. After the first new upload, keep a Worker that understands both tables running.

```sh
npm ci
npm test
npm run test:budget
npx wrangler d1 migrations list DB --remote
npm run db:migrate:remote
npm run deploy -- --keep-vars
```

### Build the iOS app

Stop the Mac bridge first. Keep working Bluetooth pairings in place. We tested the project with Xcode 27.2 beta and [XcodeGen](https://github.com/yonaskolb/XcodeGen). The deployment target is iOS 17.

```sh
# From the repository root
cd ios
cp -n CrackedOura/App/LocalConfig.swift.example CrackedOura/App/LocalConfig.swift
xcodegen generate
open CrackedOura.xcodeproj
```

Set the URL, sync token and ring key placeholders in the ignored `LocalConfig.swift` to empty strings for runtime configuration. Choose your own `OURA_BUNDLE_ID` in `project.yml` and regenerate the project after changes. Select the same signing team for the app and widget. Open **Ring Settings**, enter the Worker URL, sync token and two-digit ring tag, then add your existing ring key for direct Bluetooth sync. Leave the key empty to view cloud data only. See [background refresh](RING5.md#background-refresh) for how iOS schedules updates.

The app target requires a signing profile with HealthKit enabled. The widget does not use HealthKit.

- **Ring Settings → Apple Health → Show workouts** requests read access to workouts only. The Activities section shows workouts starting on the selected day and flags time overlaps with confirmed or detected ring activity. These workouts stay separate from ring totals, are never uploaded to the Worker and are never written back to Health. Turning the toggle off hides them. Change permissions in Health.
- **Activity goal** lets you choose a daily step or active energy target. Changes apply from today. Rest Mode pauses the goal until you resume it. It leaves ring recording, scores and Health syncing active. Your goal history stays on this phone. Trends excludes paused, unfinished and low-coverage days from the goal count.
- **Journal & Tags** supports quick tags and custom entries. Tap a tag to change the time, category or note, or confirm deletion. Entries use the existing account-wide Worker journal, shared with the dashboard and MCP. Three days with a tag and three without, each followed by a measured night, unlock a sleep comparison. A comparison is descriptive and includes unlogged days in the group without the tag.
- **Trends & reports** shows the last 7, 28 or 30 calendar days through today. The app caches up to 90 daily summaries per Worker, token and ring on this phone. Load missing or unfinished days on demand with one request per available day. Opening a date refreshes its cached summary. **Share summary** opens the system share sheet with averages, sample counts and the reporting period. Activity averages for sharing exclude partial days. No notes, tags, raw readings, credentials or identifiers are included.
- **Personal recovery** in Trends & reports compares overnight HRV, lowest sleep pulse and sleep duration against the median of at least five previous readings in the selected period. Sleep consistency shows average absolute variation around usual bed and wake times, including across midnight. Plan tonight subtracts your sleep goal and median time to fall asleep from your usual or chosen wake time. Defaults are 8 hours and 7 AM until you adjust them or enough wake times arrive.
- **Background sync** keeps the existing pending refresh when you lock the phone again. An active Bluetooth read and upload request extra time to finish. A saved dashboard lets the next launch start reading the ring while the Worker is still connecting. The app retains up to 30 dated dashboards per account and ring. The saved time appears when viewing a cached day. Raw Health export arrays are discarded before saving the dashboard. iOS decides when to wake or suspend the app.
- **Charts and widgets** use the mobile Worker responses. Pulse, effort and temperature charts cover the recorded day at 5, 10 or 15 minute resolution. Gaps do not create synthetic readings. The widget uses today’s saved snapshot, then a compact request when needed. A changed calendar date forces a fresh response.

### Write ring data to Apple Health

Update the Worker and regenerate the Xcode project before installing. The app requests ring samples with `/api/state?view=phone&health=1` for today and `view=trends&health=1` for catch-up. Older clients can still use `view=health`. Apply the [Worker migrations](#upgrade-an-existing-worker) before upgrading. The Worker creates its private summary cache on demand. HealthKit data never goes to the Worker.

1. In **Ring Settings → Write ring data to Apple Health**, turn on each desired type. These switches take effect immediately and start off disabled for each Worker, token and ring.
2. Grant **both read and write** access. Use one exporter per type. HealthKit hides samples if read permission is denied, and another device can sync later. No app can guarantee zero cross-source overlaps in those cases.
3. Refresh today or select a day on the dashboard and tap **Export [date] now** in settings. While active and unlocked the app also checks the seven previous available calendar days, once per day after a successful check. A change to the enabled types, step delay or relevant packet counts can trigger an earlier check. Leave the app open during the initial catch-up. Browsing older days does not automatically export them.
4. **Wait before writing steps** defaults to two hours. Choose immediate or six hours if appropriate. Steps marked “waiting” are checked against Health again on a subsequent sync after the delay. Delayed sleep and step candidates keep a day eligible for retry.
5. Open **Export history and overlap checks**. The app reads back sync identifiers, counts new, skipped and unverified records, and checks for repeated identifiers, overlapping intervals and conflicts with other visible sources. A conflict may mean a later source covered a time the ring had already filled. Review the source in Health. A skipped sleep session can reflect just one overlapping interval. No existing data is deleted.
6. **Review step overlaps** checks the past seven days and today on demand. It shows the time, other sources and shared duration for each ring interval. Shared seconds are counted once even when multiple devices cover them. [Health prioritizes sources](https://support.apple.com/en-us/108779), so a time conflict alone cannot establish double counting. Check **Health → Steps → Data Sources & Access**. [HealthKit hides denied reads](https://developer.apple.com/documentation/healthkit/hkauthorizationstatus).

Each export checks visible records before writing. It skips pulse readings within 150 seconds of existing samples, overlapping step intervals and an entire sleep session if any part overlaps. Stable HealthKit sync identifiers and version 1 protect retries. The app never deletes or revises earlier Health entries. Disabling a switch stops future exports.

Heart rate uses at most one reading per five minutes. Steps come from individual motion estimates. Estimated sleep stages use five-minute epochs clipped to the sleep interval, with a two-hour wait after waking. Sleep times and stages can change with later ring uploads. HRV stays in the app because the ring reports RMSSD and HealthKit expects SDNN. Skin temperature, estimated energy and inferred breathing are also excluded.

### Sync and daily estimates

- **Background sync** shows queued records and recent sync attempts. Retry when ring returns uses a filtered Bluetooth scan after a failed connection, only for a previously paired identifier. iOS can delay discoveries. Optional local notifications cover six hours without sync, low battery and charging an hour before the configured sleep schedule.
- **Trends & reports** compares steps with next-night HRV using consecutive dates. Five pairs with variation are required. Reports include partial days. Sleep balance sums observed sleep relative to your goal, and debt shows any net shortfall.
- **Personal readiness** uses a transparent local estimate. Starting at 80, half the percentage change in overnight HRV contributes −20 to +10 points, a lower sleeping pulse adds two points per bpm within the same limits, and every six minutes above or below the sleep goal contributes one point within −30 to +5. The result is capped at 100. The dashboard keeps its original score.
- **Daytime estimates** compare low-motion five-minute pulse windows against the median of prior daily quiet medians. The elevated threshold is 12 bpm above baseline. Recovery uses windows at or below baseline. Sleep-like signals in consecutive daytime windows lasting 20–120 minutes are flagged as possible naps. Rest, stress, sleep and missed wear are hard to distinguish. These are exploratory indicators and are never written to Health.
- **Optional watchOS sources** live under `ios/watch.yml`. The standard iPhone project excludes these targets. They use WatchConnectivity for a read-only summary and include circular battery and rectangular daily complications. Watch signing and on-device testing are separate.

### Layered app icon

![Default, dark, clear and tinted previews of Oura Local for iOS and macOS 27](screenshots/icon-appearances.png)

Open [AppIcon.icon](ios/AppIcon.icon) in [Icon Composer](https://developer.apple.com/documentation/Xcode/creating-your-app-icon-using-icon-composer) to edit the band, inner surface, rim and two sensor layers. The shared artwork supports iOS and macOS. Xcode compiles the iOS icon and generates fallback images for older releases. The Mac bridge remains a command-line tool.

## Connect an MCP client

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
│   ├── src/decoder.ts       # Shared Ring 4 and Ring 5 decoder
│   ├── src/ring5.ts         # Packed movement, temperature and beat intervals
│   ├── src/ingest.ts        # Bounded, replay-safe D1 uploads and ring status
│   ├── src/event-packs.ts   # Lossless ring blocks and cross-format duplicate checks
│   ├── src/event-index.ts   # Legacy log index and combined history queries
│   ├── src/day-cache.ts     # Private daily result cache and local day bounds
│   ├── src/mobile.ts        # Chart aggregation, Health projections and widgets
│   ├── src/journal.ts       # Authenticated journal changes
│   ├── src/access.ts        # Browser identity checks
│   ├── src/mcp.ts           # Streamable HTTP MCP server for AI agents
│   ├── migrations/          # D1 SQLite schema
│   ├── public/index.html    # Hosted web dashboard (WebGL 3D ring + charts)
│   └── wrangler.jsonc.example
└── ios/
    ├── AppIcon.icon         # Layered Icon Composer artwork
    ├── project.yml          # XcodeGen project spec (App + Widget Extension)
    ├── CrackedOura/         # SwiftUI + TCA app, CoreBluetooth + AES-128 client
    ├── CrackedOuraWidgets/  # Home Screen, Lock Screen & Dynamic Island Live Activity
    └── Shared/              # Data models and Keychain-backed widget store
```

## License

[MIT](LICENSE) — provided "AS IS", without warranty of any kind.
