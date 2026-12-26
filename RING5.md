# Oura Ring 5 interoperability

These results cover one Ring 5 running firmware 2.2.14. The Mac and companion use Bluetooth and a personal Worker. No Oura cloud requests or membership credentials are involved. [Oura lists the same membership features for Ring 4 and Ring 5](https://support.ouraring.com/hc/en-us/articles/50997181300243-Discover-Oura-Ring-5). Ring 5 has two photodetectors and stores up to three days of data. Sync at least daily to leave room for missed connections.

## What changed from Ring 4

The same service UUID and packet framing let us reuse the Ring 4 transport. Three changes made the Ring 5 practical to use. We separated discovery from enrollment, checked measurements against other streams on the same ring, and made the phone keep records through network failures.

### Getting a reliable connection

1. **Identify the ring.** With the other client disconnected, we observed the same six-byte manufacturer layout as Ring 4. The generation byte still read `04`. We verified the tag by moving the ring on and off a powered charger, then checked the device version after connection. Neither the advertised name nor the one-byte tag alone identifies a particular ring.
2. **Separate the two services.** Standard heart rate notifications worked with the original phone pairing intact. The proprietary version request also worked, but the battery request returned an authentication requirement. A Bluetooth connection alone was insufficient for history sync.
3. **Keep the working enrollment.** On this newly paired test unit the owner chose to reset once to enroll the local client. That left a stale Mac Bluetooth bond. Clearing that stale bond and accepting the macOS pairing prompt allowed enrollment to proceed. A second connection with the saved key proved it was reusable. Preserve the key and any working OS pairings after this step.
4. **Finish each download.** The initial history took multiple requests. The bridge reads up to 200 events per page, checks that the ring clock advances while records remain, and ignores duplicates. A stalled page now ends the session with an error instead of retrying forever.
5. **Hand off to the phone.** We stopped the Mac bridge, configured the same ring tag and device key on the iPhone and started the first phone connection on the charger. The phone then synced again while worn. No second reset was needed. Background refresh improved when the app remembered the previously authenticated CoreBluetooth peripheral.

The Mac selects Ring 5 handling from the enrollment file's `ringTag`. The iPhone identifies the tested Ring 5 by device API `2.1.0` and reports `Oura Ring 5` to the Worker. The hosted decoder uses that reported model to select the packed formats. This is why an old Ring 4 key file or a custom client that sends only a generic ring name can give incomplete results.

### Troubleshooting

| Symptom | What to check first |
| --- | --- |
| No advertisements | Disconnect the other Bluetooth client, keep the ring nearby and try a powered charger. A charger helped initial discovery but later syncs worked off it. |
| Peer removed pairing information | After an intentional reset, remove only the stale Bluetooth entry on the affected host. |
| Encryption is insufficient | Check for an OS pairing prompt. Let the OS complete pairing before trying again. |
| Battery requires authentication | Confirm the client has the owner’s existing enrollment key. Preserve that key during troubleshooting. |
| Live heart rate has no contact | Wear the ring snugly with the orientation mark toward the palm and wait for contact. A notification count alone cannot establish a valid BPM. |
| Ring read succeeds but upload fails | Check the API response and [database status](#database-usage-and-interrupted-uploads). A successful Bluetooth read and a successful upload are separate events. |

## Authenticated sync

For an enrolled ring, keep the existing private `oura-key.json` and run these commands from the repository root. Use Node.js 22.19+ with built-in TypeScript support for the shared decoder. The first two lines build the scanner. Rebuild after scanner changes.

```sh
mkdir -p .build
swiftc -O scanner.swift -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker Bluetooth.plist -o .build/ble-scanner
node server.mjs --sync
```

The command waits for a connectable advertisement with the saved tag, authenticates, reads the battery and pages through history. Check for `remaining: 0`. If it times out, bring the ring close to the Mac, stop competing clients and retry. Use the charger if necessary. Keep the OS bond intact. For the local dashboard, run `node server.mjs` and open <http://127.0.0.1:4173>. Its periodic refresh runs while a tab is open. Use one sync client at a time.

Only for an owner setting up an **already unpaired** Ring 5 in pairing mode, use the discovery instructions below to identify the current manufacturer frame. A [factory reset](https://support.ouraring.com/hc/en-us/articles/360025446854-Factory-Reset-an-Oura-Product) erases unsynced history. Do not reset an enrolled ring to refresh data. The one-time enrollment command is `node server.mjs --pair "$frame"`. It checks the pairing bit, API 2.1.0 and firmware 2.2.14, and refuses to replace an existing key. Accept only the expected OS pairing prompt. If enrollment is interrupted, retain the saved file and try `--sync` first. Back up the key privately. Keep key files and raw history out of Git.

## Feature verification

| Capability | Evidence on this ring |
| --- | --- |
| Standard heart rate | Live BPM and sensor contact confirmed. No RR fields in the measured stream. |
| Pairing and history | Enrollment and repeated saved-key authentication succeeded on the Mac. The initial history spanned multiple pages. Later syncs worked while worn. |
| Battery | Authenticated reply has six payload bytes. The first tracked charge level. The second varied with charger use. Bit 0x04 was set at 79%, so the bridge uses the reported percentage for full charge. |
| Temperature | The first 16-bit value of 0x46 tracked the packed 0x75 series. The dashboard uses that first value in hundredths of a degree Celsius. The remaining two values were systematically higher. |
| Motion and activity | 0x47 windows roughly 30 seconds apart and 0x50 minute arrays decoded. Two arrays ended 1,201 ticks apart and the latter held two minutes. Samples are placed backward from the record time. |
| Optical history | 0x80 yielded quality-filtered intervals. 0x6c frames bracketed optical sessions alongside state logs. |
| Additional records | 0x72 supplied six 16-bit fields every 30 seconds during sleep, with large increases during movement. The [Ringverse event table](https://github.com/ringverse/protocol/blob/main/oura/BLE.md#events) identifies this family as sleep accelerometer data. Individual fields and units remain unverified. 0x82 and 0x83 appeared near optical sessions. Their meanings remain unknown. They stay local. |
| Overnight | 0x60 intervals and 0x5d HR/HRV pairs arrived overnight. The shared decoder uses 0x5d to estimate sleep across midnight. A later upload included a 0x76 bedtime interval with two valid ring timestamps. That interval now limits the sleep estimate and HRV sample selection. Earlier summaries can change after morning sync. The recording lacked 0x6a and 0x6f. The experimental breathing estimate uses 0x60 intervals. Oxygen remains unverified on this device. |
| Cloud and phone | Private Worker and D1, authenticated dashboard, MCP read, app dashboard, widget and Live Activity verified. Direct iPhone BLE succeeded twice, on and off the charger, without resetting or forgetting the Mac. Twelve read-only MCP tools and three resources returned live data. The four writing tools and workout detection passed isolated D1 tests. |

Steps, distance, energy, activity detection, sleep stages and scores are estimates. Set your own profile in the app before interpreting estimates. Readiness uses seven prior nights. Six valid HR/HRV pairs qualify a night when 0x6a is absent. The count was tested with synthetic nights and one real night. The tests establish data flow and format compatibility. They do not validate accuracy or reproduce Oura's proprietary scores.

## Ring 5 packed records

- **0x6b** has a header with a rolling low nibble followed by 13 bytes of two-bit movement levels, most significant pair first. Each of the 52 entries spans about 30 seconds, ending at the packet timestamp. Nonzero levels align with 0x47 events. The Worker counts the quiet periods towards coverage and uses only the detailed windows for step estimates.
- **0x75** carries up to seven consecutive little-endian temperature samples at roughly 30-second intervals. Compare the nearest sample with channel one of 0x46. The two-byte 0x69 payload appears about every half hour. Its aggregation method remains uncertain.
- The Worker exposes the two unpacked arrays in `summary.packedMotion` and `summary.packedTemperature`. The first post-midnight packet can include samples from the preceding evening. Use the individual sample timestamps for charts.

Run `node tests/coverage.mjs` on the Mac to check the match rates against local history. It reports aggregate match counts and the median absolute difference between the 0x5d summaries and heart rates estimated from 0x60 beat intervals. These are consistency checks across ring streams, not an independent calibration.

### How we checked the decoder

These comparisons use a single capture. They test timing and agreement between records, without exposing the owner’s individual readings. Run `node tests/coverage.mjs` with your own local event log to repeat them.

| Comparison | Result | Decoder choice |
| --- | --- | --- |
| Packed motion `0x6b` vs. detailed `0x47` | All 162 nonzero packed windows lined up with detailed movement within 6.5 seconds. Some detailed windows had no packed match. | Include quiet packed windows for coverage. Count steps only once from detailed movement. |
| Packed temperature `0x75` vs. channel one of `0x46` | 452 of 483 paired samples agreed within 0.1 °C. | Use the first channel as the primary temperature signal. Keep the packed series separate. |
| Interbeat intervals `0x60` vs. five-minute summaries `0x5d` | Across 97 windows, median absolute disagreement was 0.49 BPM. | Use interval durations for beat timing. Packet arrival times reflect batching. |

The overnight upload also contained a late `0x76` interval. When the ring supplies valid start and end times, the decoder uses them to exclude post-wake HRV from the sleep summary. Six valid heart rate and HRV pairs can establish a night in the absence of `0x6a`. An earlier morning summary may change after the final interval arrives.

## Personal Worker and iPhone

The bridge stores raw frames in `oura-events.jsonl` locally. Cloud forwarding is optional. To enable it, use a private `cloudflare-sync.json` with `workerUrl` (HTTPS) and `syncToken`. Set Worker variable `RING_ID` to the paired tag with a lowercase `0x` prefix. For private deployments set `REQUIRE_AUTH=true` and configure distinct `SYNC_TOKEN` and `MCP_TOKEN` secrets. Configure Access as described below or provide a separate `DASHBOARD_PASSWORD` for the standalone password page. Apply all D1 migrations. The Mac sends up to 40 frames at a time. The phone sends up to 320 frames and records a protected checkpoint after each acknowledged page. The Worker splits pages into groups of 16 records per insert. The ring key, hardware address, diagnostics and unknown tags stay off the Worker.

Generate the iOS project from `ios/project.yml` with XcodeGen. Choose a personal `OURA_BUNDLE_ID` and signing team for the app and widget. Use empty strings for the URL, token and ring key in the ignored `LocalConfig.swift` when configuring at runtime. In Ring Settings enter the HTTPS Worker URL, sync token and two-digit ring tag. Leave the ring key empty for cloud-only operation. For direct BLE, stop the Mac client first and provide the owner's existing ring key. The app and widget share Worker settings and a snapshot through Keychain. The ring key belongs only to the app.

For a development install the app can import a private JSON file named `tmp/oura-setup.json` in its own data container at startup. Use string fields `workerURL`, `syncToken`, `ringTag` and `ringKey`. The import removes the temporary file after reading it. Never commit or embed credentials. A direct BLE handoff can require a new OS bond.

### Cloudflare Access

Use a dedicated browser hostname. Keep the app and MCP client on the HTTPS Worker URL with their existing bearer tokens. MCP can write tags and activities. Treat both tokens as sensitive.

1. Create a self-hosted Access application for the entire browser hostname. Attach a reusable allow policy limited to the owner. Check that no other policy grants access.
2. Attach the hostname to this Worker as a custom domain. Leave `workers_dev` enabled for API clients and set `preview_urls` to false. Keep `assets.run_worker_first` enabled so static content passes through the Worker.
3. In the ignored Wrangler configuration, add all four variables below under `vars`, leaving `REQUIRE_AUTH` set to the string `true`. Deploy and check the browser and API independently.

| Variable | Value |
| --- | --- |
| `ACCESS_HOST` | Browser hostname only, such as `ring.example.org` |
| `ACCESS_ISSUER` | Team URL such as `https://team.cloudflareaccess.com` without a trailing slash |
| `ACCESS_AUD` | Application Audience (AUD) Tag in Access |
| `ACCESS_EMAIL` | Exact email of the owner allowed by the policy |

The Worker [validates the signed Access assertion](https://developers.cloudflare.com/cloudflare-one/access-controls/applications/http-apps/authorization-cookie/validating-json/) and checks the application audience and email. An incomplete Access configuration returns 503. On the API hostname, the root redirects to the dashboard, the legacy password route is disabled and old session cookies grant no access. Browser requests to both the home page and `/api/state` should trigger Access when signed out. On the Worker URL, anonymous requests for state and MCP should return 401.

Open **Trend report** below the metrics for seven or 30 calendar days ending on the selected date. The browser fetches compact daily summaries only when the report is open. Activity averages exclude partial days. Other averages count only recorded values. A tilde indicates an estimate derived from beat intervals.

### On-demand heart rate

After a successful direct sync, open today's **Heart Rate Timeline** and tap **Check live heart rate**. The app uses the saved peripheral and standard Bluetooth Heart Rate Measurement notifications. It requires the skin contact flag, removes stale values after six seconds and stops on dismissal, backgrounding or after two minutes. The range is held only for that check. The feature does not start a workout or upload the readings.

### Overnight breathing

When no usable 0x6a breathing readings exist, the Ring 5 decoder can estimate breathing from 0x60 beat intervals during the detected sleep period. This uses the [respiratory sinus arrhythmia principle](https://support.ouraring.com/hc/en-us/articles/360025443174-Respiratory-Rate). The signal processing and thresholds are local and experimental.

The decoder interpolates beats at 2 Hz, applies a Hann window and looks for a narrow spectral peak in each 90-second window. Gaps and outliers break the signal. Estimates require at least 12 consistent windows, qualifying windows covering at least 10% of the night, and agreement within two breaths per minute for 70% of qualifying windows. The median of the consistent peaks is returned in `breathAvg`. The `breathSource` field is `ring`, `ibi-estimate` or null. `breathWindows` counts the contributing windows. Tests use known artificial signals, flat or noisy data, gaps and midnight boundaries. No independent respiratory reference was available.

### Database usage and interrupted uploads

Apply `0005_ring_packs.sql` before deploying the updated Worker. See [the upgrade steps](README.md#upgrade-an-existing-worker). The migration creates two empty tables and two indexes. It leaves previous readings in place. The Worker combines both logs for the phone, web dashboard, reports, widgets and MCP.

| Table | Contents |
| --- | --- |
| `ring_events` | Original raw log. Its unique index checks retries that overlap pre-upgrade history. |
| `event_totals`, `event_days`, `event_pages` | Derived indexes for the original log. The first build reads the old rows once. Subsequent checks use the highest indexed row ID. |
| `ring_packs` | New raw log. Each row holds up to 320 packets for one ring, calendar day and hardware clock hour. |
| `ring_pack_days` | Counts and sleep calibration data for the new log. Updated in the same transaction as the packets. |
| `decoded_days` | Regenerable daily summaries for up to 35 dates per ring. Older dates remain available from both logs. |

The Mac and phone send at most 320 packets per request. A normal frame already contains the tag, length and tick. The Worker checks those fields before storing the original bytes together in a SQLite BLOB. For these blocks, `clock_ms + tick × 100` gives the stored event time in milliseconds. A null `clock_ms` identifies JSON tuples that preserve explicit metadata, including zero ticks.

The duplicate check uses the ring, tag, tick and complete packet bytes. It ignores upload time, time zone, batch boundaries and retry order. Distinct packets sharing a tick survive. Only potentially repeated ticks require a lookup. For new history the Worker checks the affected hardware hours by index. Each block's `position` is the number of packets already committed to the new log. If two clients append at that position, [D1 rolls back the conflicting batch](https://developers.cloudflare.com/d1/worker-api/d1-database/#batch) and the Worker checks for duplicates again before retrying. Identical retries with unchanged status perform zero writes.

Back up both logs, `ring_status` and `ring_pack_days` together. Keep a Worker that understands both formats after the first packed upload. A pre-upgrade Worker or a query against only `ring_events` would miss newer packets. Include all sensor tables and caches in any retention or erasure plan. Use the authenticated `/api/state?view=cursor` for the combined count and maximum tick. An unchanged dashboard or widget poll costs one status read.

The Duo saves each pending upload on the phone before transmission. It retries on the next cloud refresh or ring sync. The outbox and latest successful daily snapshot use iOS file protection, exclude backups and are scoped to the Worker URL, token and ring. Avoid uninstalling or changing these settings with a pending upload. The app merges repeated ring reads and clears the pending file after acknowledgement. If a connection drops after a partial upload, the phone resumes at the first unacknowledged page. The Worker skips previously accepted packets. Background delivery still depends on iOS scheduling.

[Cloudflare counts rows scanned and rows written, including index writes](https://developers.cloudflare.com/d1/platform/pricing/). The free account includes 5 million rows read and 100,000 rows written per UTC day. Each free database has a [500 MB size limit](https://developers.cloudflare.com/d1/platform/limits/). At the daily limit, the Worker returns HTTP 503 with `D1_DAILY_LIMIT` and a `Retry-After` header for midnight UTC. The web page pauses automatic refresh until then. Open the app after the reset to retry immediately. The local D1 suite checks row counts, simultaneous uploads, interruption and exact replay.

#### Measured row costs

Run `npm run test:budget` in `cloudflare/`. It uses Miniflare's D1 row counters and synthetic 20-byte packets. The catch-up simulates a six-day transfer. The comparison used the upload handler at `ebb3c5f` and the same input, with the legacy indexes already initialized. The current test also checks the sync cursor. These are local measurements. Actual usage varies with other clients, upload boundaries, wear, dates and packet sizes.

| Workload | Previous writes | Current writes | Current reads |
| --- | ---: | ---: | ---: |
| 40 new packets in one block | 88 | 6 | 9 |
| Same 40 packets again | 4 | 0 | 11 |
| 59,045 new packets in batches of 320 | 122,644 | 1,311 | 1,982 |
| Same backlog in batches of 277 with a different time zone | 4,051 | 0 | 3,014 |
| 59,045 new packets from a client sending 40 at a time | — | 7,683 | 14,870 |
| 14,400 packets in 48 syncs, each with a retry, phone refresh, widget refresh and unchanged poll | — | 289 | 3,740 |

The 59,045-packet run used 312 blocks. Local database growth fell from 15.35 MB to 1.79 MB. The first real phone sync after deployment stored 848 distinct packets in five blocks. Cloudflare reported 22 rows written and 143 rows read in that minute, including the dashboard refresh. Both logs remained available.

#### Check production usage

- For the daily quota, use [D1 row metrics](https://developers.cloudflare.com/d1/observability/metrics-analytics/) from midnight UTC and include every database in the account. The rolling 24 hours in `wrangler d1 info` may include the previous quota day.
- To locate expensive statements, run `npx wrangler d1 insights DB --time-period 1h --sort-by writes` in `cloudflare/`. Query Insights uses sampled statements. Check database totals for the actual billing window.
- Compare the combined cursor count with the sum of the dates returned by `list_available_dates`. For new uploads, `sum(packet_count)`, `max(position + packet_count)` and the sum of daily counts in `ring_pack_days` should agree for the same ring. Avoid scanning the raw log for routine checks.

#### Daily summaries and mobile performance

A full day can contain more than ten thousand packets. Repeated decoding during the first eight-day comparison triggered [Cloudflare error 1102](https://developers.cloudflare.com/workers/platform/limits/#cpu-time). Repeated state queries now use `decoded_days`. The cache revision includes the decoder version, time bounds, hardware clock, profile, activities, sleep calibration and the event counts for the selected and neighboring dates. A late packet invalidates the relevant days. Today’s revision also rolls every 15 minutes to refresh time-dependent estimates. Bump the version in `cacheRevision` whenever the decoder output or thresholds change. The cache is optional. A failed cache write leaves the event log untouched. API responses still use private no-store headers.

The dashboard and compact MCP reports share the same cached day when their time bounds and inputs match. Detailed MCP timelines still decode every reading. The Worker groups events by occurrence time in the requested local day. This matters after travel when a packet’s stored date can differ from the requested date. The phone sends the selected day’s offset at midnight and duration separately from the current offset. The raw hardware tick and Health sync identifier stay the same when the date grouping changes. A six-hour lookback supplies overnight packets. Previous dates in the original event index still reflect the upload time zone.

| Request | Result |
| --- | --- |
| `view=phone` | Full-day five-minute chart buckets. Pulse uses beat-weighted sums and counts. The phone combines them for ten- and fifteen-minute charts. |
| `view=trends` | Daily estimates and tag labels without journal notes or dashboard chart arrays. |
| `health=1` with either mobile view | The first eligible pulse at least five minutes after the prior one, individual step estimates and sleep stages. No HealthKit data is sent to the Worker. |
| `view=widget` | Today’s summary. The same `knownDay` and `since` sync timestamp can return HTTP 204 with one status lookup. Midnight invalidates this shortcut. |
| Default dashboard and `view=health` | The existing response formats, including the complete pulse list for legacy Health clients. |

The eight-day read-only comparison checked the full and compact responses through the native Swift exporter. Replaying the plans into already-covered intervals produced no new candidates. The phone responses with Health enabled totaled roughly 729 KB, compared with 3.82 MB for the older Health responses, before compression. These measurements depend on wear and packet volume. They are separate from on-device read-back of HealthKit records.

#### Earlier read-limit incident

The phone could still read the ring while the Worker rejected both uploads and state requests. The old app displayed `NSURLErrorDomain -1011` for any unsuccessful HTTP response. An authenticated request exposed the D1 daily read limit. [D1 Query Insights](https://developers.cloudflare.com/d1/observability/metrics-analytics/) showed that counting every stored record after each upload was the largest cost. Looking up available dates and reloading timelines every 20 seconds also scanned history repeatedly.

The first optimization built the legacy indexes from newly inserted database IDs. Ring timestamps can arrive out of order, so the indexed position follows insertion order. The SQLite query uses the integer primary key range directly. Measuring `meta.rows_read` caught a query plan that still scanned history when grouping through a secondary index.

| Operation | Measured result |
| --- | --- |
| Synthetic history of 8,403 events | The metadata, date and event queries originally scanned 8,403, 16,806 and 16,806 rows. With the current decoded cache ready, a repeat request scanned 12. The initial request including index setup cost 50,454 reads in the local test. |
| Live verification after recovery | The running total and unchanged-dashboard check each read one row. Reading the 19 cached pages covered 8,603 events for the selected day. |

The first successful retry delivered 438 queued records. The next sync added 1,165 more. The resulting 10,006 events agreed with the sum of daily counts, and the cached latest timestamp matched the original log. The test covered replay through a real outage. Future costs depend on record volume and how often clients request history.

### Background refresh

Open Oura Local once after installation. In Ring Settings, the Background sync section shows the latest schedule request and the actual outcome separately. After at least one minute in the background, bringing the app to the foreground also requests a sync. Pull down for an immediate refresh.

The app asks iOS for a refresh no sooner than 30 minutes after backgrounding. [Apple controls the timing](https://developer.apple.com/documentation/backgroundtasks/bgtaskrequest/earliestbegindate). After a successful foreground authentication, a background task can reconnect to that CoreBluetooth identifier directly while scanning for the ring. It still authenticates with the ring on each session. If no fresh advertisement arrives, the charger flag is the last known state. A long background download can upload a partial batch, and the next connection resumes at the last uploaded tick. The Worker ignores duplicates. On the test iPhone, the first scan-only background run ended incomplete. With the cached peripheral path installed, iOS later recorded a completed scheduled sync and D1 accepted new data at the same time. Future refresh intervals remain under iOS control.

### Read-only sensor status

On firmware 2.2.14 a paired iPhone can select **Ring Settings → Ring sensor modes → Read modes on next sync**, then refresh. The optional check runs after history transfer. It reads the feature mode and three additional status bytes for known sensor IDs using the [community feature-status format](https://github.com/TheBoroer/noopapp-noop/blob/main/docs/OURA_PROTOCOL.md). No mode writes are sent. The result stays on the device. An off response alone cannot distinguish an unavailable feature from a disabled feature. On this ring the seven requests all returned matching eight-byte replies. Daytime and resting heart rate reported automatic mode. Blood oxygen, exercise heart rate, the step counter, the CVA optical sampler and ambient light returned zeros. Those replies alone do not prove that the hardware implements each sensor.

The overnight capture contained no recognized oxygen or respiratory packets. Oxygen stays blank without oxygen readings. The breathing estimate is labeled separately. [Oura's oxygen documentation](https://support.ouraring.com/hc/en-us/articles/7328398760851-Blood-Oxygen-Sensing-SpO2) describes the official app and membership requirements. This integration uses its own BLE client and cannot promise the same sensor configuration.

## Tests with the original iPhone pairing

The following scanner-only modes can run without enrollment. Stop other clients before testing.

| Test | Result |
| --- | --- |
| Standard heart rate, first 45-second decode | 11 packets, all marked poor or absent skin contact |
| Standard heart rate, 120-second repeat after adjusting fit | 118 decoded, 106 with contact, 12 marked poor or absent contact, no RR intervals |
| Proprietary version | Decoded using the Ring 4 format |
| Proprietary battery | Authentication required |
| Stored biometric events | Untested |

For live BPM, start on the charger and use [the local stream](#local-bpm-stream). For this ring, filter for `contact == true` and positive BPM. The Bluetooth contact flag describes sensor contact, not the accuracy of a measurement. No individual readings are included here.

## Observations from one iPhone-paired Ring 5

With iPhone Bluetooth enabled, an 18-second scan saw no Oura advertisements. With it off, advertisements were intermittent. The same six-byte manufacturer data changed with a charger cycle. The per-device byte is redacted as `xx`.

| Condition | Manufacturer data |
| --- | --- |
| Worn | `b2 02 04 70 xx 01` |
| On powered charger | `b2 02 04 76 xx 01` |
| Worn again | `b2 02 04 70 xx 01` |
| Next charger session | `b2 02 04 72 xx 01` |
| Lifted off charger | `b2 02 04 70 xx 01` |
| Reseated on charger | `b2 02 04 76 xx 01` |

The third byte was still `04`. Bit `0x02` tracked charger contact in both cycles, consistent with the Ring 4 parser. Both values of bit `0x04` occurred on the charger. Its meaning on Ring 5 remains unconfirmed. The fifth byte stayed constant during this test. It is too short to guarantee unique identification.

On the charger, CoreBluetooth reported two services. The short Oura prefixes below share the suffix `-A541-11E4-B6A0-0002A5D5C51B`.

| Service | Characteristic | Properties |
| --- | --- | --- |
| Heart Rate `180D` | Measurement `2A37` | notify |
| Heart Rate `180D` | Body Sensor Location `2A38` | read |
| Oura `98ED0001` | `98ED0002` | write, write without response |
| Oura `98ED0001` | `98ED0003` | read, notify |
| Oura `98ED0001` | `98ED0004` | read, write, write without response, notify, indicate |
| Oura `98ED0001` | `98ED0005`, `98ED0006` | write without response, notify |

Discovery alone does not establish which operations are permitted or whether the Ring 4 payloads are compatible. See the [Bluetooth Heart Rate Service specification](https://www.bluetooth.com/wp-content/uploads/Files/Specification/HTML/HRS_v1.0/out/en/index-en.html) for the standard characteristics.

The proprietary test completed over a fresh Mac connection with iPhone Bluetooth off. The Ring 4 version request returned a 20-byte response that decoded using the existing field offsets. The following battery request returned the repo's `authentication_required` response. No event history was requested. This establishes a device authentication requirement for the battery query. It says nothing about whether a paid plan is required.

| Version field | Reported value |
| --- | --- |
| Device protocol API | `2.1.0` |
| Firmware | `2.2.14` |
| Bootloader | `1.0.1` |
| Bluetooth stack | `9.3.41` |

Two connection attempts initiated while the ring was worn timed out after matching the advertisement. Neither reached service discovery. Three further attempts on the charger with flags `72` timed out. The next attempt with flags `76` succeeded after reseating. Signal strength and timing varied, so these results do not establish a connection requirement.

Starting the same test on the charger succeeded. The ring returned `03` for Body Sensor Location ([finger, GATT Specification Supplement §3.38](https://btprodspecificationrefs.blob.core.windows.net/gatt-specification-supplement/GATT_Specification_Supplement.pdf#page=49)). CoreBluetooth confirmed notifications were enabled for `2A37`. The location is static metadata and cannot establish whether the ring is being worn.

A 60-second trial and a 420-second trial that began on the charger yielded zero measurements. The latter was spent almost entirely on the charger. In a separate run timed from confirmed wear, notifications began about 12 seconds into the window. The Mac counted 436 notifications over 448 seconds by receipt timestamps, roughly one per second after startup. The original 420-second timer fired late. The scanner now excludes packets received after the wall-clock cutoff. Use the manual start option below to distinguish time spent waiting on the charger from time on the finger.

## Repeat the test

Build from the repository root with Swift and use `jq` to filter the scanner's JSON lines. The embedded plist supplies the macOS Bluetooth usage description.

```sh
mkdir -p .build
swiftc scanner.swift -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist \
  -Xlinker Bluetooth.plist -o .build/ble-scanner
.build/ble-scanner --duration 90 | jq --unbuffered -c '
  select(.type == "state" or .companyId == "0x02B2") |
  {message, timestamp, rssi, connectable, manufacturerDataHex, serviceUUIDs}'
```

Temporarily turn off Bluetooth in iPhone Settings. Compare worn, charging, then worn again near the Mac. Keep other rings out of range. Only proceed if the changes identify your ring unambiguously. Keep the full manufacturer data and scanner output private.

Use the **current** 12 hex digits from `manufacturerDataHex` for each test. If you move the ring, check for a changed frame first.

```sh
read -r frame
.build/ble-scanner --inspect "$frame"
```

The scanner waits for a fresh connectable advertisement matching both the full frame and Oura service. It lists services and characteristic properties, then disconnects without subscribing or reading values.

To check standard heart rate notifications, start on the charger with the charging frame. With `--wait`, wait for `heart_rate_ready`, put the ring on your finger, then press Return. Stay near the Mac with your hand still.

```sh
read -r frame
.build/ble-scanner --heart-rate "$frame" 420 --wait
```

This reads sensor location if available and requests notifications only for `180D/2A37`. The timed window starts at `heart_rate_start`. Without `--wait`, timing begins as soon as CoreBluetooth confirms the subscription. With `--wait`, the scanner resets the packet count when you press Return. The scanner reports packet sizes and a count without printing heart rate values. A connection failure or subscription error is an incomplete test. A completed window with zero packets only establishes silence during that window.

This live stream does not establish access to the ring’s [periodic daytime measurements](https://support.ouraring.com/hc/articles/4410656562579-Heart-Rate-Graph) stored in history. The optional duration accepts 1–3600 seconds and defaults to 60. Specify a duration to use `--wait`.

### Local BPM stream

For decoded JSON lines on stdout, use the same charger-to-finger procedure with `--bpm`. Keep the terminal output private. This command does not save or upload the samples.

```sh
.build/ble-scanner --bpm "$frame" 45 --wait
```

To display only positive readings with confirmed contact while keeping prompts visible, use this command in place of the previous one.

```sh
.build/ble-scanner --bpm "$frame" 120 --wait | jq --unbuffered -c '
  select(.type != "heart_rate" or (.contact == true and .bpm > 0))'
```

Each `heart_rate` record includes `bpm` and the Mac receipt `timestamp` in Unix milliseconds. Optional fields are `contact`, `energyKJ`, and `rrTicks` (beat intervals in 1/1024 s). Missing fields are omitted. A two-byte measurement cannot carry beat intervals. Do not interpret notification spacing as beat intervals or derive HRV from it. The summary counts incoming notifications, including malformed records that produce an error instead of a reading.

### Oura version and battery

Use the current frame from your own ring. Run this separately from the heart rate test.

```sh
read -r frame
.build/ble-scanner --info "$frame"
```

This mode subscribes to `98ED0003`, then writes the repo's version query to `98ED0002` with a GATT response requested. It waits for a matching 20-byte version reply before sending the battery query. A successful GATT write alone does not count as a reply. The scanner omits the hardware address and raw response data. It stops on an unrecognized response, error, eight-second reply timeout, or authentication requirement. An `authentication_required` result is a completed protocol check with no data returned for that query.

All targeted modes disable bridge commands. The optional `--wait` prompt accepts only a blank line. Only `--info` sends proprietary requests. None provisions keys, starts authentication, requests event history, or uploads data. Decline unexpected pairing prompts. Re-enable iPhone Bluetooth after the tests. Leave the official app unpaired if using the Mac or companion as the enrolled client.

### Offline checks

These tests use synthetic replies and run without starting Bluetooth. The Worker suite needs its npm dependencies installed.

```sh
cat scanner.swift tests/InfoQueryTests.swift | swift -D PROBE_TESTS -
cat ios/CrackedOura/Dependencies/RingFeatureReport.swift tests/RingFeatureTests.swift | swift -
cat ios/CrackedOura/Dependencies/ContactPulse.swift tests/ContactPulseTests.swift | swift -
cat ios/Shared/Models/OuraModels.swift ios/CrackedOura/Dependencies/SyncOutbox.swift tests/SyncOutboxTests.swift | swift -swift-version 6 -
cat ios/Shared/Models/OuraModels.swift ios/CrackedOura/Dependencies/HealthPlan.swift tests/HealthPlanTests.swift | swift -swift-version 6 -
node --test tests/session.mjs
(cd cloudflare && npm test)
(cd cloudflare && npm run test:budget)
# On a Mac with Swift, verify synthetic Worker responses in the native models
(cd cloudflare && npm run test:ios)
```
