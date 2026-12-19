<p align="center">
  <img src="docs/images/icon.png" width="112" alt="Venus app icon">
</p>

<h1 align="center">Venus</h1>

<p align="center">
  <b>A live dashboard and widgets for your Marstek Venus E home battery, on iPhone.</b><br>
  Local, private, read-only. No cloud account, no subscription.
</p>

---

## What is Venus?

Venus shows what your **Marstek Venus E** battery is doing right now and what it has been doing over the last days and weeks. It reads the data **directly from the battery over your home Wi‑Fi**, using the battery's official Local Open API.

- **Local.** Nothing passes through Marstek's cloud or any other server.
- **Read-only.** Venus never changes your battery's mode, schedule or settings. It only reads.
- **At a glance.** Home Screen and Lock Screen widgets show charge level, power, energy and remaining runtime without opening the app.

<p align="center">
  <img src="docs/images/overview-light.png" width="230" alt="Overview">
  <img src="docs/images/statistics.png" width="230" alt="Statistics">
  <img src="docs/images/telemetry.png" width="230" alt="Telemetry">
</p>

## Features

**Live status**
- State of charge on a large animated ring, with the energy left in kWh.
- Whether the battery is charging, discharging or idle, and at what power.
- **How long the battery will last at the current consumption**: "Lasts 4 h 20 min at 430 W".
- How long until it is full while charging.
- A live power-flow diagram: **Grid ⇄ Home ⇄ Battery**. The grid side needs a CT meter.

**Statistics**
- **Day** view with charts of charge level and battery power. Touch and drag on a chart to read the exact value at any time, and use the arrows to step through earlier days.
- **Week** and **Month** views with energy charged and discharged per day, daily averages and battery cycles.
- **Lifetime** totals: energy charged and discharged, equivalent full cycles and round-trip efficiency.
- With a CT meter: energy drawn from and sent to the grid, and the **battery's share** of your home's demand.

**Telemetry**
- Every value the battery reports, in one list:
  - SOC, remaining and rated capacity;
  - power, **voltage**, **current** and temperature;
  - whether charging and discharging are allowed;
  - CT meter readings for each phase;
  - lifetime counters, operating mode, firmware, and Wi‑Fi network and signal strength.

**Widgets**
- Five widget kinds with different sets of data, for the Home Screen and the Lock Screen (see [Widgets](#widgets)).

**And also**
- Light and dark mode, and English, Russian and Ukrainian.
- **Diagnostics** that show every request and response, which helps when something doesn't work.

## What you need

- A **Marstek Venus E** battery (Venus C/D are likely to work too) connected to your home Wi‑Fi or Ethernet.
- An **iPhone with iOS 17** or later on the same home network.
- A Mac with **Xcode** to install the app. A free Apple ID is enough; see [Installing the app](#2-install-the-app).

## Getting started

### 1. Prepare the battery

1. **Turn on Open API.** In the Marstek app, open your battery's settings and enable **Open API** (sometimes called Local API). Leave the port at **30000** unless you have a reason to change it.
   If your Marstek app doesn't offer this option, you can enable it over Bluetooth with the [Venus monitor tool](https://rweijnen.github.io/marstek-venus-monitor/latest/).
2. **Give the battery a fixed IP address.** In your router, create a *DHCP reservation* so the battery always gets the same address, for example `192.168.1.50`. Write it down.
3. **Pause other local integrations while testing.** The battery handles only one local client reliably. If you also use Home Assistant or Homey with the local API, pause them if readings become unreliable.

### 2. Install the app

Venus is installed from source with Xcode. The short version:

1. On the Mac: `brew install xcodegen`, then run `xcodegen generate` in the project folder and open `MarstekMonitor.xcodeproj`.
2. Enter your Apple ID team and a unique bundle ID prefix in `Config.xcconfig`.
3. Connect your iPhone, select it in Xcode and press **Run**.
4. On the iPhone, allow the developer profile under Settings › General › VPN & Device Management.

Step-by-step instructions are in the [developer guide](docs/DEVELOPMENT.md#building).

> **Free Apple ID:** apps signed with a free account stop opening after **7 days**. Connect the iPhone and press Run in Xcode again to renew, or use [SideStore](https://sidestore.io) or [AltStore](https://altstore.io) to renew automatically. A free account allows up to 3 such apps on a device.

### 3. Connect to your battery

1. Open **Venus**. When iOS asks to *find devices on your local network*, tap **Allow**. Venus can't reach the battery without this.
2. Go to **Settings** and enter the battery's **IP address**. Change the **UDP port** only if you changed it in the Marstek app.
3. Tap **Test connection**. You should see *Connected to Venus E* with the firmware version.
4. Tap **Save**. The **Overview** tab fills with live data within a few seconds.

### 4. Add widgets

- **Home Screen:** touch and hold an empty spot, tap **Edit › Add Widget**, search for **Venus** and pick a widget and size.
- **Lock Screen:** touch and hold the Lock Screen, tap **Customize › Lock Screen**, tap the widget area and add **Venus**.

## Using the app

### Overview
The main screen.

- **The ring** shows the state of charge. Its colour changes from green to amber to red as the battery empties. While the battery charges, the ring shimmers.
- **Status line:** *Charging · 820 W*, *Discharging · 430 W* or *Idle*.
- **Three facts under the ring** answer "what happens next":
  - discharging: **Runs out at 21:00**, **Lasts ≈ 1 h 22 min**, **Load 940 W** (and where that figure comes from);
  - charging: **Full at**, **Time to full**, **Charging power**;
  - idle: energy **usable now** above the reserve, the **reserve**, the **state**.
- **Power outage** (when you've set a schedule): whether the battery lasts until the power is back, see [Power outages](#power-outages).
- **Power flow** shows the direction of energy with moving dots:
  - between the **grid** and your **home** (needs a CT meter);
  - between your **home** and the **battery**.
- **Today** shows energy charged and discharged since midnight and a 24-hour charge chart. Tap it to open Statistics.
- **Battery** card: voltage, current, temperature (with *Normal* / *Hot* / *Cold*), grid-port power, mode, cycles, efficiency and Wi‑Fi signal — only what your battery reports. Tap it to open Telemetry.

Pull down to refresh. While the app is open it refreshes every 10 seconds by itself, and right away when you come back to it. A **Live** or **Offline** badge in the top-right corner shows the connection state.

### Statistics
- **Day:** charts of charge level and battery power for one day, the day's energy, and highlights such as SOC range, peak power and temperature range. Use the ‹ › arrows to move between days, and touch a chart to read exact values.
- **Week / Month:** bars of energy charged (green) and discharged (orange) per day, period totals, daily averages, and battery cycles. Touch a bar to see that day's numbers.
- **Lifetime:** totals since the battery was installed, according to its own counters.

### Telemetry
A list of all live values, grouped like the iOS Settings app:

- **Autonomy:** how long the battery lasts at the current load, and the time to full while charging.
- **Battery:** charge, energy, power, voltage, current, temperature, permissions, cycles, efficiency.
- **Grid port:** AC power, the backup (off-grid) socket, and lifetime energy in and out.
- **Energy meter** (with a CT clamp): power at your home's grid connection, phases A/B/C, and imported and exported energy.
- **Device:** model, firmware, operating mode, Wi‑Fi network and signal, IP address.

### Settings

| Setting | What it does |
|---|---|
| **IP address / UDP port** | Where your battery is on the network. |
| **Test connection** | Checks the address without saving it. It only reads; nothing on the battery changes. |
| **Invert battery / grid power sign** | Turn on if charging shows as discharging, or the grid arrows point the wrong way. Firmwares differ. |
| **Energy counter unit** | Leave on *Automatic*. Change it only if lifetime energy looks 10× or 100× too high or too low. |
| **Temperature unit** | Leave on *Automatic*. Choose °C or 0.1 °C if the battery temperature looks 10× off (for example a cold battery shown as 45 °C). |
| **Discharge reserve** | The charge level at which your battery stops discharging (Marstek's default is 12 %). Used for the runtime estimate. |
| **Widgets** | Shows whether widgets can share data with the app, and lets you refresh them now. |
| **History** | How many data points are stored, and a button to delete them. |
| **Diagnostics** | The battery's latest raw answers field by field (*Copy raw answers* puts them on the clipboard for a report), the decoded values, and every request and response. Useful for troubleshooting. |
| **Language** | Opens iOS Settings, where you can choose the app's language. |

## Widgets

<p align="center">
  <img src="docs/images/widgets.png" width="720" alt="Venus widgets">
</p>

| Widget | Sizes | What it shows |
|---|---|---|
| **Battery** | Small, Medium, Lock Screen (round, rectangular, inline) | Charge level, power and direction, grid-port power, voltage and current, *Full in…* or *Lasts…* |
| **Power flow** | Small, Medium | Grid ⇄ Home ⇄ Battery with directions and power, runtime |
| **Energy today** | Small, Medium, Lock Screen | Energy charged and discharged today, energy from the grid, battery share |
| **Battery health** | Small, Medium | Voltage, current, temperature, Wi‑Fi signal, cycles, runtime |
| **Overview** | Medium, Large | 24-hour charge chart, key values, runtime at the current load (with the load it assumes), the outage verdict, today's energy |
| **Power outage** | Small, Medium, Lock Screen (rectangular) | When the battery runs out, whether it lasts until the power is back (*Short by 36 min* / *Spare 1 h*), a bar of the outage, and how much to reduce the load |

Tapping a widget opens the matching screen in the app.

**About refreshing:** iOS decides when widgets refresh, usually about every 15 minutes. Widgets can only read the battery when the iPhone is on your home Wi‑Fi. When a refresh fails, the widget keeps showing the last reading, dimmed and marked *Updated HH:MM*, so you can tell how old it is.

## Power outages

Turn on **Settings › Power outages › Plan for outages**, then choose the schedule:

- **Kyiv · YASNO (DTEK)** and your **group** (1.1 … 60.1; find yours on yasno.ua by address). Venus loads the published schedule of DTEK Kyiv Electric Networks for today and, once announced, tomorrow — from YASNO's public data, at most every 30 minutes while the app is open (the widget refreshes it hourly at most). The last loaded schedule keeps working offline. This is unofficial use of public data; schedules are informational and may change without notice.
- **Enter manually:** the daily periods without power (for example 12:00–17:00), with an optional note such as *Group 19.1*.
 For the outage in progress, or the next one within 24 hours, Venus shows:

- **Empty at 16:24:** when the battery reaches the discharge reserve at the current consumption;
- **Short by 36 min** or **Spare 1 h 10 min**, compared with when the power is back;
- **Reduce the load by about 140 W to last until 17:00**, when it runs short.

You see this on the **Overview** in the app, in **Telemetry**, on the new **Power outage** widget, and on the Battery (Medium) and Overview (Large) widgets. Before an outage starts, a battery that is charging or idle is assumed to keep its charge until the outage; one that is discharging keeps draining from now.

## Understanding the numbers

- **Colours:** green means charging, orange means discharging, grey means idle.
- **Battery power:** the power going into the battery (charging) or out of it (discharging), measured at its AC socket. Some firmwares (such as Venus E 3.0) don't report it; Venus then estimates it from the battery's voltage and current, or from its AC ports, and marks it *estimated*.
- **Grid port:** the power exchanged between the battery and your home's wiring. *From grid* means the battery is drawing power; *To home* means it is supplying power.
- **Grid (CT meter):** the power at your home's connection to the utility grid. *Importing* means you are buying power; *Exporting* means you are feeding it in.
- **Lasts … (runtime):** the energy left above the discharge reserve, divided by the current consumption. Venus picks the consumption figure in this order:
  1. the battery's current discharge power;
  2. if it isn't discharging, your home's consumption from the CT meter;
  3. otherwise, the average discharge of the last 24 hours.

  The detail line in Telemetry and on the large Overview widget tells you which one was used. Widgets show the estimate as *≈ 4 h 20 min*, and *Not discharging* when nothing draws from the battery and no consumption is known.
- **Battery share:** the part of your home's grid-side demand that the battery covered (needs a CT meter).
- **Cycles:** total energy discharged divided by the battery's capacity, so two half-discharges count as one cycle.
- **Efficiency:** energy out divided by energy in, over the battery's lifetime.
- **"estimated":** the battery didn't report energy counters for that period, so Venus calculated the energy from power readings.

> Statistics are recorded on your iPhone **while the app is open and whenever a widget refreshes**, and kept for 35 days. Daily energy comes from the battery's own counters, so totals stay correct even with gaps. Charts can show gaps for times when neither the app nor a widget was running.

## Troubleshooting

**"Battery not responding"**
- Check the IP address and port in Settings, and make sure Open API is still enabled in the Marstek app. Firmware updates can turn it off.
- Make sure the iPhone is on the same Wi‑Fi as the battery.
- Pause Home Assistant, Homey or other tools that use the battery's local API, then try again.
- Open **Settings › Diagnostics** to see exactly what was sent and what came back.
- A value missing or wrong (for example battery current)? In **Settings › Diagnostics › Battery's raw answers**, tap **Copy raw answers** and send the text: it shows exactly which fields your firmware reports.

**"Local Network access off"**
- Go to iOS **Settings › Privacy & Security › Local Network** and turn on **Venus**.

**"Not on home Wi‑Fi"**
- The battery can only be reached from your home network. Away from home, connect to your home network with a VPN such as WireGuard or Tailscale.

**Charging shows as discharging, or the arrows point the wrong way**
- Turn on **Settings › Advanced › Invert battery power sign** or **Invert grid power sign**.

**Lifetime energy looks 10× or 100× off**
- Change **Settings › Advanced › Energy counter unit**.

**Voltage or current show "—"**
- Some firmware versions don't report these values.

**Widgets show "Open app to set up" even though the app works**
- Check **Settings › Widgets › Data sharing**. If it says *Unavailable*, your signing setup doesn't provide the shared App Group; see the [developer guide](docs/DEVELOPMENT.md#app-group-and-fallback).

**The app no longer opens after a week**
- Apps signed with a free Apple ID expire after 7 days. Reinstall it from Xcode, or use SideStore or AltStore.

## Privacy and safety

- Venus talks **only to your battery**, on your local network. It has no analytics, no accounts and no servers.
- Settings, history and diagnostics stay **on your iPhone**.
- Venus is **read-only**: it never sends commands that change the battery.
- Venus is an independent project. It is not affiliated with or endorsed by Marstek. The Local API is provided by Marstek "as is".

## Known limitations

- No automatic discovery: you enter the battery's IP address yourself.
- Works only on your home network, or over a VPN to it.
- History is recorded only while the app is open or a widget refreshes; iOS doesn't allow continuous background polling.
- The battery's API documentation leaves some details open (signs, counter units), so a few values may need the adjustments in **Settings › Advanced**.

## For developers

Building, the protocol, architecture, tests and tooling are described in the **[developer guide](docs/DEVELOPMENT.md)**.

## Credits

- [Marstek Device Open API](https://static-eu.marstekcloud.com/ems/resource/agreement/MarstekDeviceOpenApi.pdf) (Rev 3.1.2)
- Reference integrations: [ha-marstek-local-api](https://github.com/jaapp/ha-marstek-local-api) and [hacs_marstek_venus_e](https://github.com/yuyuki/hacs_marstek_venus_e)
- Bluetooth setup tool: [marstek-venus-monitor](https://rweijnen.github.io/marstek-venus-monitor/latest/)
