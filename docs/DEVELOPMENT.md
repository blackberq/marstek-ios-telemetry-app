# Venus — developer guide

This guide covers building, the protocol, architecture and tooling. For what the app does and how to use it, see the [README](../README.md).

## Building

### Requirements

- Xcode 15 or newer (tested with Xcode 27.2 and the iOS 27.2 Simulator)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`
- An iPhone running iOS 17 or later, with your free Apple ID added in Xcode › Settings › Accounts

### Generate the project

```bash
xcodegen generate
open MarstekMonitor.xcodeproj
```

The `.xcodeproj` is generated from `project.yml` and is git-ignored. Run `xcodegen generate` again after you pull changes or add files.

### Set your team and bundle ID (one place)

Edit **`Config.xcconfig`**, or create a git-ignored **`Config.local.xcconfig`** with the same keys; values in the local file take precedence.

```
DEVELOPMENT_TEAM = ABCDE12345            // your Personal Team ID
BUNDLE_ID_PREFIX = com.yourname.marstek  // must be globally unique
```

To find your Team ID, select the `MarstekMonitor` target and pick your "(Personal Team)" under **Signing & Capabilities**. Xcode then shows the ID in the build settings under `DEVELOPMENT_TEAM`.

From these values the project derives:

| Item | Value |
|---|---|
| App ID | `$(BUNDLE_ID_PREFIX).venus` |
| Widget ID | `$(BUNDLE_ID_PREFIX).venus.widget` |
| App Group | `group.$(BUNDLE_ID_PREFIX).venus` |

### Run on your iPhone with a free Apple ID

1. Connect the iPhone and turn on **Developer Mode** (Settings › Privacy & Security › Developer Mode).
2. In Xcode, select the **MarstekMonitor** scheme and your iPhone, then press **Run**.
3. On the iPhone, trust your developer profile: Settings › General › VPN & Device Management.
4. When iOS asks to **find devices on your local network**, tap **Allow**.
5. In the app, open **Settings**, enter the battery's IP address, tap **Test connection**, then **Save**.
6. Add widgets: long-press the Home Screen, tap **+** and search for **Venus**. Lock Screen widgets are added from the Lock Screen's customize mode.

#### Free account limits

- **The app expires after 7 days.** Run it from Xcode again to renew, or let [SideStore](https://sidestore.io) or [AltStore](https://altstore.io) re-sign it automatically.
- **Max 3 sideloaded apps** on a device at a time, and **max 10 App IDs per 7 days**. This project uses 2 App IDs.
- **Entitlements a free account can't use:** push notifications, iCloud, background modes that need Apple's approval, and multicast or broadcast networking. Because of the last one, there's no discovery: you enter the battery's IP address manually.

#### App Group and fallback

The app and the widget share settings, the latest reading, the history file and the diagnostics log through the App Group. Check it in **Settings › Widgets › Data sharing**, or under **Diagnostics › App Group**.

If the App Group can't be provisioned, the app keeps working but the widget can't see your settings. All storage goes through protocols (`SharedStore`, `HistoryStoring`), so the fallback only touches the widget:

1. In `Widget/Widgets.swift`, switch the widgets to `AppIntentConfiguration`, with `host` and `port` parameters.
2. In `Widget/WidgetProvider.swift`, build `ConnectionSettings` from the intent and give `WidgetTimelineLoader` a store that holds them, for example `InMemorySharedStore(settings:)`.
3. Remove the `application-groups` entitlement from `project.yml`.


## How it works

### Protocol and polling

Built against Marstek Device Open API Rev 3.1.2, with [ha-marstek-local-api](https://github.com/jaapp/ha-marstek-local-api) and [hacs_marstek_venus_e](https://github.com/yuyuki/hacs_marstek_venus_e) as references. Requests are unicast UDP to `<ip>:<port>`, and the device replies to the sender's port.

Slow-changing data is polled less often to spare the fragile API:

| Method | params | App | Widget | Data |
|---|---|---|---|---|
| `ES.GetStatus` | `{"id":0}` | every 10 s | each refresh | SOC, battery power, grid-port and off-grid power, lifetime energy counters |
| `Bat.GetStatus` | `{"id":0}` | every 10 s | each refresh | SOC, temperature, capacity, charge permissions, voltage and current (when the firmware reports them) |
| `ES.GetMode` | `{"id":0}` | every 30 s | only as fallback | Operating mode; CT values in Auto/AI mode |
| `EM.GetStatus` | `{"id":0}` | every 30 s | only if a CT was seen | CT meter: phases, net power, import/export |
| `Wifi.GetStatus` | `{"id":0}` | every 5 min | — | Wi‑Fi network and signal strength |
| `Marstek.GetDevice` | `{"ble_mac":"0"}` | every 10 min | only if not cached | Model and firmware, which determine how values are scaled |

**Reliability:**
- Requests are strictly sequential **per device**: every client in the process that talks to the same host (poller, connection test, throw-away clients) shares one gate with a minimum gap. Widget kinds share one in-flight refresh.
- Each request has a 5 s timeout (4 s in the widget) and at most one retry, with at least 400 ms between requests.
- Responses are matched by `id`; stray packets are ignored and logged.
- A method that returns *Method not found* (`-32601`) is never queried again.
- Timeouts on optional methods never discard data that was already read.
- Every snapshot carries its source (`host:port`); the shared cache never hands one battery's data to another, and a refresh cancelled by a settings change never writes to the cache.
- Values from slower tiers are carried over only until 15 minutes after they were actually read.
- Foreground lifecycle: the app polls every 10 s while active and refreshes right away when it returns. A request in flight when the app goes to the background is abandoned (iOS suspends the app and its sockets mid-request). After failures the next refreshes come after 3 s and 5 s, then every 10 s again. A pending UDP send is cancellable, so a timeout always ends an attempt and never blocks the per-device gate.

**Decoding and scaling.** Decoding is defensive: every field is optional, numbers may arrive as strings, and unknown keys are ignored. Raw values are scaled per hardware generation (v2 = `VenusE`, v3 = `VenusE 3.0`) and firmware, using the table from ha-marstek-local-api, followed by plausibility checks. Battery temperature: the unit (°C or tenths) differs even within a generation (Venus E 3.0 fw 148 sends °C where the table says tenths); *Automatic* prefers a typical pack temperature (5–50 °C), and **Settings › Advanced › Temperature unit** overrides it (needed for a pack below 5 °C on a firmware that sends tenths). Energy-counter units differ between firmwares; if lifetime energy looks 10× or 100× off, override the unit in **Settings › Advanced**. Battery voltage and current (undocumented) are read from `bat_voltage`/`bat_current` or their variants (`bat_volt`, `bat_cur`, …); the voltage unit (V, dV, cV or mV) is chosen so the pack voltage is plausible (10–100 V). The current normally shares it; a reported `bat_power` that V × A only matches in another unit overrides that, and when the shared unit gives an implausible current, the unit matching the AC-port power wins (firmwares mix units, e.g. cV with mA). Values the firmware doesn't report are hidden, not shown as "—".

**Signs.** `bat_power > 0` means charging, `ongrid_power > 0` means power drawn from the grid, and CT `total_power > 0` means importing. Both power signs can be flipped in **Settings › Advanced**.

**Published outage schedules.** `ScheduleProvider.kyiv` (YASNO region 25, DSO 902: DTEK Kyiv Electric Networks, groups 1.1–60.1) is fetched with a plain GET of `https://app.yasno.ua/api/blackout-service/public/shutdowns/regions/25/dsos/902/planned-outages` (public, unauthenticated, undocumented; see fastiuk/ukraine-energy-monitor). `YasnoScheduleParser` reads each group's `today`/`tomorrow` (`date` = Kyiv midnight, `status` ScheduleApplies / NoOutages / EmergencyShutdowns / WaitingForSchedule, `slots` in minutes after midnight, `Definite` vs possible) into `PublishedOutages` (Kyiv wall-clock intervals, merged across midnight). `OutageScheduleRepository` fetches it at most every 30 min while the app is active (5 min back-off after a failure), caches it in the App Group (`PublishedOutageCaching`) and keeps the last good copy; the widget fetches only when the shared copy is older than an hour. `OutageSchedule.source` is `.manual` or `.published(provider, group)`; another group's cached data is never used. The download runs in its own task (a caller going away neither cancels it nor counts as a failure; a request for the same group joins it), and an answer for a group that is no longer selected is dropped. Emergency days (`EmergencyShutdowns`) have no intervals; the app and the widget show them as such. The widget fetches the schedule alongside the battery read, not before it. Debug: `-MarstekOutage kyiv:1.1`.

**Outage planning.** `OutagePlanner` (MarstekKit) takes the daily `OutageSchedule` from the settings and the `RuntimeEstimate`, picks the outage in progress or the next one within 24 h (windows may cross midnight) and returns when the battery reaches the reserve, *lasts (spare)* / *runs short (by, reduce load by)* / *unknown*. The estimate is anchored at the reading's timestamp, so later timeline entries and stale data never push the empty time later. A battery that is discharging drains from the reading; otherwise from the outage start. Windows are wall-clock times, so they stay put on days when the clocks change. A window that can't be decoded is dropped without losing the others. The advice is the load above `energy left now ÷ hours until the power is back`, rounded up to 10 W. Widget timelines get extra entries at the outage start and end.

**Battery power fallbacks.** When `bat_power` is missing (seen on Venus E 3.0 firmware), the battery power is estimated from `bat_voltage × bat_current`; when those are missing too (and `bat_power` is absent, not merely implausible), from the AC ports: grid port − off-grid load + PV. Estimated values are marked in Telemetry and Diagnostics.

### History and statistics

- Readings are stored in `history.json` in the App Group. (A leftover `history-demo.json` from the former demo mode is deleted.)
- Points are kept at one per minute for 48 hours, then averaged (weighted by how many readings each point represents) into 15-minute buckets, and kept for 35 days. Compaction runs at most once an hour; its time is stored in the file so the app and the widget share it.
- Recording happens while the app is open and whenever a widget refreshes. Expect gaps when neither is running.
- Daily energy comes from the battery's **cumulative counters**. These survive gaps and counter resets are ignored. A delta across a long gap (e.g. the phone was away for days) is spread over the gap's days in proportion to time and marked estimated. When counters are missing, energy is estimated from power over short intervals and marked "estimated".
- **Battery share** = energy discharged ÷ (energy discharged + energy imported at the meter). It needs a CT meter.
- **Cycles** = energy discharged ÷ rated capacity.
- **Efficiency** = lifetime energy discharged ÷ lifetime energy charged.

### Runtime estimate

`RuntimeEstimator` (MarstekKit) answers "how long does the battery last at the current consumption":

- **Energy** = rated capacity × (SOC − discharge reserve). The reserve is set in Settings › Advanced; Marstek's default is 12 %.
- **Load**, in order of preference:
  1. the current discharge power;
  2. the home's net load from the CT meter (meter import − battery port draw), as if the battery covered it;
  3. the average discharge power of the last 24 hours.
- The load is capped at the battery's 2.5 kW output, and the result at 7 days.
- When the SOC is already at the reserve, the app shows *Reserve reached*.

The estimate appears in four places:
- the Overview hero card;
- Telemetry › Autonomy (with the load used and where it came from);
- the medium **Battery** widget and the large **Overview** widget;
- the **Battery health** widget and the Lock Screen rectangular widget.

### Widgets

| Widget | Sizes | Shows |
|---|---|---|
| **Battery** | small, medium, Lock Screen circular / rectangular / inline | SOC ring, power and direction, grid port, time estimate |
| **Power flow** | small, medium | Grid ⇄ Home ⇄ Battery with directions |
| **Energy today** | small, medium, Lock Screen rectangular | Energy charged and discharged today, energy from the grid, battery share |
| **Battery health** | small, medium | Voltage, current, temperature, Wi‑Fi signal, cycles, efficiency |
| **Overview** | medium, large | SOC chart for the last 24 hours, key metrics, today's energy |

- **Refresh:** timelines use `.after(now + 15 min)`. If the app cached a reading within the last 2 minutes, the widget reuses it and doesn't query the battery.
- **Stale and empty states:** when a refresh fails, the widget shows the last reading dimmed with "Updated HH:MM". With no data at all it shows *Open app to set up* or *Not on home Wi‑Fi*.
- **Deep links:** tapping a widget opens the matching tab (`marstek://overview`, `marstek://statistics` or `marstek://telemetry`).

### Architecture

The code is split into layers. Dependencies point inwards only, and every boundary is a protocol (SOLID).

```
┌───────────────────────────── UI (SwiftUI / WidgetKit) ─────────────────────────────┐
│ App: views, AppContainer (composition root), AppRouter, WidgetCenterReloader        │
│ Widget: widget views, WidgetProvider (widget composition root)                      │
└──────────────────────────────────────┬─────────────────────────────────────────────┘
                                       ▼
┌──────────────────── MarstekFeatures (application layer, no UI) ────────────────────┐
│ SettingsRepository · HistoryRepository · BatteryMonitor                             │
│ DashboardSummary · DayStatisticsState · RangeStatisticsState (presenters)           │
│ WidgetTimelineLoader · CoalescingWidgetLoader · WidgetReloading · Clock             │
└──────────────────────────────────────┬─────────────────────────────────────────────┘
                                       ▼
┌──────────────────── MarstekKit (core: domain + data, no UI) ───────────────────────┐
│ Models: BatterySnapshot, ScalingProfile, HistoryStatistics, RuntimeEstimator        │
│ Services: MarstekService ← Live / Mock, MarstekServiceMaking ← DefaultFactory       │
│ Transport: UDPJSONRPCClient → DatagramChannel ← NWDatagramChannel                   │
│ Storage: SettingsStoring · SnapshotCaching · DeviceCaching · ExchangeLogging        │
│          (UserDefaultsSharedStore / InMemory), HistoryStoring (File / InMemory)     │
└────────────────────────────────────────────────────────────────────────────────────┘
```

How each SOLID principle shows up:
- **Single responsibility.**
  - `SettingsRepository` owns settings.
  - `HistoryRepository` owns history.
  - `BatteryMonitor` talks to the battery.
  - Presenters turn data into screen state.
  - `AppRouter` handles navigation.
  - Views only lay things out.
- **Open/closed.** Settings changes reach other components through observers, so a new subscriber doesn't touch the code that edits settings. New services, stores or transports plug in through protocols.
- **Liskov substitution.** Live and mock services (the mock backs tests and SwiftUI previews), file and in-memory stores, and the NW and scripted UDP channels are interchangeable. The tests rely on this.
- **Interface segregation.** The store is split into role protocols, and each consumer depends only on what it uses. For example, `LiveMarstekService` needs `SnapshotCaching & DeviceCaching` plus `ExchangeLogging`.
- **Dependency inversion.** The feature layer depends on `MarstekServiceMaking`, `WidgetReloading`, `Clock` and `HistoryStoring`. Concrete types are created only in `AppContainer` (app) and `WidgetDependencies` (widget).

**Tests (163):**
- MarstekKit: decoding, scaling, transport (including real UDP), services, history, statistics, runtime.
- MarstekFeatures: monitor (refresh, errors, coalescing, settings changes, connection test), repositories, presenters, widget timeline (fresh / cached / stale / unavailable / coalesced).

### Project layout

```
project.yml / Config.xcconfig      XcodeGen spec, signing values
Packages/MarstekKit/
  Sources/MarstekKit/              core: JSON, Transport, Model, Service, Store, Resources (strings)
  Sources/MarstekFeatures/         application layer: repositories, monitor, presenters, widget timeline
  Tests/MarstekKitTests/           core tests + JSON fixtures
  Tests/MarstekFeaturesTests/      application-layer tests with test doubles
App/                               SwiftUI views, AppContainer, AppRouter, splash
Widget/                            widget views, WidgetProvider (composition root)
Shared/                            theme, brand mark, charts, formatting, String Catalogs (app + widget)
Tools/
  fake_battery.py                  fake Venus E over UDP
  Renderer/                        renders icon, launch logo and widget gallery
  Localization/                    update_catalogs.py (regenerates String Catalogs, fails on missing translations)
```

## Development

```bash
# Unit tests (fast, macOS)
cd Packages/MarstekKit && swift test

# Build + tests on the simulator
xcodebuild -project MarstekMonitor.xcodeproj -scheme MarstekMonitor \
  -destination 'platform=iOS Simulator,name=iPhone 17' test
```

**Without a battery:**
- Run `python3 Tools/fake_battery.py` and point the Simulator at `127.0.0.1`. Options: `--drop 0.3` drops 30 % of requests, `--v3` imitates a Venus E 3.0.

**Scheme launch arguments (Debug builds):**

| Argument | Effect |
|---|---|
| `-MarstekHost 127.0.0.1` | Connect to this address |
| `-MarstekOutage 12:00-17:00` | Plan a daily outage period |
| `-MarstekOutage kyiv:1.1` | Follow Kyiv's published schedule for group 1.1 |
| `-MarstekNoSplash YES` | Skip the splash |
| `-MarstekTab statistics` | Open the Statistics tab |
| `-AppleLanguages (ru)` / `-AppleLanguages (uk)` | Force the language |
| `-MarstekFPS YES` | Print the frame rate and the longest main-thread frame to the console every 2 s (`-MarstekFPSWindow 0.5` for a shorter window) |
| `-MarstekAutoScroll YES` | Scroll the overview up and down continuously (to measure scrolling) |

**Performance rules** (learned from profiling; keep them when changing the UI):
- Never put `.shadow`, `.blur`, `.saturation` or group `.opacity` on a container whose content animates: the effect is re-rendered every frame. Cards draw their shadow on the background shape only (`CardModifier`), and the stale look uses `DimmedEffect`, which is a no-op when not dimmed.
- Continuous animations (`TimelineView`) redraw only the smallest moving part: the ring's gradient arc, and the flow links as dashed strokes. They stop when the overview tab is hidden (`\.liveAnimations`).
- Nothing heavy runs on the main thread: history loading and recording (sorting, encoding and writing the file) run in detached tasks; the overview's `HistoryDigest` and the statistics presenters are computed off the main thread when `HistoryRepository.version` changes, and the previous result stays on screen meanwhile. Per refresh (every 10 s) the main thread only computes the cheap snapshot-dependent part of `DashboardSummary`. History windows are found by binary search.
- The app does not reload widget timelines while it is in the foreground (that starts the widget process and competes for CPU); it reloads them when it goes to the background and after a settings change.
- The splash drops its glow and shadows before scaling the mark up.
- Check with `-MarstekFPS YES` over at least a minute (some work happens once a minute); `-MarstekFPSWindow 0.5` gives finer resolution.
- `PresenterPerformanceTests` measures the presenters on a full 35-day history.

**Localization.** Strings live in String Catalogs. After adding UI text:

```bash
xcodebuild … build        # emits the extracted keys
python3 Tools/Localization/update_catalogs.py build/DerivedData
```

The script regenerates `Shared/Localizable.xcstrings`, `Shared/InfoPlist.xcstrings` and the MarstekKit catalog. It **fails if any key lacks a Russian or Ukrainian translation**; add missing ones to its `T` table.

**Brand assets.** The icon (standard, dark and tinted) and the launch logo are rendered from the same SwiftUI `BrandMark` that the splash animates, so they always match:

```bash
Tools/Renderer/render.sh <simulator-id> [en|ru|uk]
```

This updates `App/Assets.xcassets` and writes a widget gallery to `Tools/Renderer/out/`.

**Diagnostics** (Settings › Diagnostics) shows every request and response from both the app and the widget as raw, copyable JSON, plus the decoded values and errors. It can export the whole log.
