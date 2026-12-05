# Shelly Home

A small, fast dashboard for every Shelly device on your home network. It
finds the devices itself, shows the settings that matter side by side and
changes them on many devices at once: Bluetooth, access point, auto-update,
eco mode, relays, firmware and reboots.

Built with Elixir and Phoenix LiveView. No cloud, no database, no account:
the app talks to the devices directly over your LAN and keeps the inventory
in memory.

![Dashboard](docs/dashboard.png)

![Batch actions](docs/batch-actions.png)

## Contents

- [Highlights](#highlights)
- [Quick start](#quick-start)
- [Using the dashboard](#using-the-dashboard)
- [Configuration](#configuration)
- [How it talks to Shelly devices](#how-it-talks-to-shelly-devices)
- [Architecture](#architecture)
- [The macOS app](#the-macos-app)
- [Running it somewhere else](#running-it-somewhere-else)
- [Development](#development)
- [Troubleshooting](#troubleshooting)
- [Limits and ideas](#limits-and-ideas)

## Highlights

- **Discovery without setup.** One scan probes the subnet and lists every
  Shelly, Gen1 to Gen4. The subnet can be changed in the UI and is remembered.
- **Everything at a glance.** Name, model, IP, firmware and pending updates,
  relay/light/cover state, Bluetooth, Wi-Fi AP, auto-update, eco mode,
  Matter, signal strength, uptime and free memory for all devices in one
  table.
- **Batch actions.** Select any number of devices and switch Bluetooth, AP,
  auto-update, eco mode or relays on or off, install stable or beta firmware,
  or reboot. Changes that need a restart reboot the device automatically.
- **One-click groups.** The four stat cards select the devices they count:
  "update everything that has an update" is a click on *Updates* and a click
  on *Update stable*.
- **Live.** Devices are re-polled every 30 seconds and after every action.
  Results show under each device until the device has confirmed them.
- **Sort and filter.** Click a header to sort, type to filter.
- **A real app for friends.** A double-clickable macOS app with the runtime
  bundled, no Elixir required.

## Quick start

### Run from source

Requirements: Elixir 1.17+ with Erlang/OTP 27+ (`brew install elixir`) and
Shelly devices on the same network that do not require a password.

```bash
mix setup
mix phx.server
```

Open <http://localhost:4000>. The app scans `192.168.1.0/24` on start; change
the subnet in the field next to *Scan network* if yours differs (see
[Configuration](#configuration) to change the default).

### Run the macOS app

Download or build `Shelly Home.app` (see [The macOS app](#the-macos-app)),
double-click it, and the dashboard opens in your browser. Quit it with the
*Quit* button in the header.

## Using the dashboard

### Scanning

*Scan network* probes every host of the subnet in the field next to it with
`GET /shelly`, 64 hosts at a time with a 2.5 s timeout, so a /24 takes about
ten seconds. The field accepts CIDR notation and shorthand:

| You type          | Scanned          |
|-------------------|------------------|
| `192.168.2.0/24`  | `192.168.2.0/24` |
| `192.168.2.x`     | `192.168.2.0/24` |
| `192.168.2`       | `192.168.2.0/24` |
| `192.168.2.37`    | `192.168.2.0/24` |
| `10.0.0.0/22`     | `10.0.0.0/22`    |

Prefixes from /20 to /30 are allowed; larger networks would take too long.
A subnet that differs from the default is remembered for the next start
(see [Preferences](#preferences)); the small ✕ in the field restores the
default. Switching subnets drops the devices found on the previous one.

*Refresh* re-polls the known devices without scanning. This also happens
every 30 seconds on its own.

### Reading the table

| Column       | What it shows                                                                                         |
|--------------|-------------------------------------------------------------------------------------------------------|
| Device       | Name from the device config, model/app and the device id. Chips: *offline* (hover for the reason and when it last answered), *Gen1 · read-only*, *restart pending* (the device asks for a reboot to apply a config change). |
| IP           | Link to the device's own web UI.                                                                       |
| Firmware     | Running version. An amber chip shows an available stable update, a grey β chip an available beta.    |
| Outputs      | One pill per switch, light or cover component with its name and state.                                |
| Bluetooth    | `ble.enable` on firmware before 2.0, `ble.rpc.enable` from 2.0 on.                                     |
| AP           | Whether the device's own Wi-Fi access point is enabled.                                                |
| Auto-update  | Whether a schedule job installs firmware automatically; hover for the channel.                        |
| Eco          | Eco mode.                                                                                             |
| Matter       | Whether Matter is enabled; hover for the number of fabrics.                                           |
| Status       | Wi-Fi RSSI as bars and dBm, uptime, and free RAM with its lowest value since boot (`sys.ram_free`, `sys.ram_min_free`); hover the RAM line for the total. |

Devices that stop answering stay in the list, greyed out, with their last
known data; hover the *offline* chip for the error and when the device last
answered. A rescan that no longer finds a device marks it offline too.

Once a device has been offline for 24 hours, the next *Scan network* removes
it if it doesn't find it again; the chip's hover text says so. The scan at
app start never removes anything, and neither does a scan that finds no
device at all (then the network is the likelier problem). A device that
comes back later is simply discovered again.

When no device answers at all, a red banner above the cards says so, with
the last error and what to check. "host unreachable" or a scan that fails
within milliseconds almost always means macOS does not let the app use the
local network (see [Troubleshooting](#troubleshooting)). While nothing is
known yet, the app rescans every 30 seconds, so allowing the permission is
enough; the banner disappears as soon as a device answers.

### Selecting devices

- Click a row or its checkbox to select it; the checkbox in the header
  selects every visible device.
- Click a **stat card** to select exactly the devices it counts: *Discovered*
  (all), *Online*, *Updates* (a stable update is available) or *Restart
  pending*. The active card gets a ring; clicking it again clears the
  selection. A text filter is cleared so all selected rows are visible.
  *Updates* and *Restart pending* only count devices that are online right
  now: what an offline device reported last may be out of date.
- Gen1 devices cannot be selected: their API is different and v1 only reads
  them.

As soon as something is selected, the action bar appears at the bottom.

### Batch actions

Actions run on all selected devices in parallel (eight at a time).

| Action                 | What happens on the device                                                                                   | Asks first |
|------------------------|--------------------------------------------------------------------------------------------------------------|:----------:|
| Bluetooth on / off     | `BLE.SetConfig`; sets `enable` and `rpc.enable` on old firmware, `rpc.enable` on 2.0+                          |            |
| AP on / off            | `WiFi.SetConfig` with `ap.enable`                                                                              |            |
| Auto-update on / off   | *on* creates the schedule job the Shelly web UI uses (daily at 00:00, stable channel); *off* deletes every job that calls `Shelly.Update` | |
| Eco on / off           | `Sys.SetConfig` with `device.eco_mode`                                                                         | yes        |
| Relays on / off        | `Switch.Set` / `Light.Set` for every switch and light component; covers are skipped                             |            |
| Update stable / beta   | `Shelly.Update` for that channel, only where such an update is available                                       | yes        |
| Reboot                 | `Shelly.Reboot`                                                                                                | yes        |

Whenever a config change answers with `restart_required`, the device is
rebooted right away, so the change is in effect when it comes back.

### Result badges

After an action every targeted device shows what happened right under its
name:

- **Green check** – done. The badge clears itself at the first poll, at
  least ten seconds later, that shows the device online again (the delay
  keeps a device that is about to reboot from counting as done).
- **Amber spinner** – a firmware update is in progress. The badge stays until
  the device is online *and* reports the version it was asked to install.
- **Red mark** – the action failed, with the reason. Errors stay until you
  dismiss them with the ✕ or run the next action.

A flash message summarises the batch, and the targeted devices are re-polled
two seconds after the action.

### Sorting and filtering

Every column header sorts; the first click sorts ascending, the second
flips. IPs sort numerically, firmware by version (a beta sorts before the
release it precedes), outputs by how many are on, flags in the order
unknown → off → on, status by signal (dBm). The filter box matches name, IP, model,
app, device id and firmware.

## Configuration

### Application config

`config/config.exs`, key `ShellyHome.Devices`:

| Key                | Default            | Meaning                                                                 |
|--------------------|--------------------|-------------------------------------------------------------------------|
| `subnet`           | `"192.168.1.0/24"` | Default subnet to scan. A subnet chosen in the UI overrides it and is remembered. |
| `refresh_interval` | `30_000`           | Milliseconds between polls of the known devices; `:infinity` disables them. |
| `auto_scan`        | `true`             | Scan when the app starts.                                               |
| `rpc_timeout`      | `4_000`            | HTTP timeout per request to a device.                                   |
| `scan_timeout`     | `2_500`            | HTTP timeout for the discovery probe.                                   |
| `forget_after_ms`  | `86_400_000` (24 h) | How long a device must be offline before *Scan network* removes it; `:infinity` keeps it until the app restarts. |
| `unreachable_scan_ms` | `1_500`         | A scan of 14+ hosts that finds nothing faster than this counts as "network blocked". |

`ShellyHome.Preferences` has one key, `store`: `:auto` (default), `:none`,
`{:defaults, domain}` or `{:file, path}`; see [Preferences](#preferences).

### Environment variables

| Variable                   | Used when        | Meaning                                                                                  |
|----------------------------|------------------|------------------------------------------------------------------------------------------|
| `SHELLY_SUBNET`            | always           | Overrides the default subnet, e.g. `SHELLY_SUBNET=192.168.2.0/24 mix phx.server`.        |
| `SHELLY_HOME_APP`          | always           | `1` switches on desktop mode (what the macOS app uses), see [The macOS app](#the-macos-app). |
| `SHELLY_HOME_PORT`         | desktop mode     | Preferred port, default `4040`. If something else uses it, any free port is taken.       |
| `SHELLY_HOME_OPEN_BROWSER` | desktop mode     | `0` keeps the browser closed on start.                                                   |
| `PHX_SERVER`               | releases         | Any value starts the HTTP server (desktop mode implies it).                              |
| `SECRET_KEY_BASE`          | `prod`           | Required outside desktop mode; generate one with `mix phx.gen.secret`.                   |
| `PHX_HOST`, `PORT`         | `prod`           | Public host name and port of a server deployment (defaults `example.com`, `4000`).       |

### Preferences

Settings changed in the UI survive restarts. On macOS they are stored with
the system's `defaults` mechanism:

```bash
defaults read de.jonathanlang.shelly-home          # show everything
defaults delete de.jonathanlang.shelly-home        # forget everything
```

The file is `~/Library/Preferences/de.jonathanlang.shelly-home.plist`. On
other systems the same keys live in `~/.config/shelly-home/preferences.json`.
Tests never touch either. Keys so far:

| Key      | Written when                                                    |
|----------|-----------------------------------------------------------------|
| `subnet` | A scan uses a subnet other than the default (removed when you return to the default). |

### Ports and binding

- `mix phx.server` binds to `127.0.0.1:4000`. To reach it from other devices
  in your LAN, change `ip:` in `config/dev.exs` to `{0, 0, 0, 0}`.
- The macOS app binds to `127.0.0.1:4040` (or a free port) and is only
  reachable from that Mac.
- A production release binds to all interfaces on `PORT`.

The dashboard has no login. Shelly devices accept commands from anyone on
the network, and so does this app, so keep it on your own machine or LAN.

## How it talks to Shelly devices

Discovery is a plain `GET /shelly` on every host; the answer says which
generation a device is. Gen2+ devices (Plus, Pro, Mini, Gen3, Gen4) are then
polled with three RPC calls over `POST /rpc`: `Shelly.GetConfig`,
`Shelly.GetStatus` and `Schedule.List`. Polling runs 16 devices at a time.

| Setting      | Read from                                              | Written with                              |
|--------------|--------------------------------------------------------|-------------------------------------------|
| Bluetooth    | `ble.enable` (before 2.0) or `ble.rpc.enable` (2.0+)   | `BLE.SetConfig`                           |
| Access point | `wifi.ap.enable`                                       | `WiFi.SetConfig`                          |
| Auto-update  | a `Schedule.List` job that calls `Shelly.Update`       | `Schedule.Create` / `Schedule.Delete`     |
| Eco mode     | `sys.device.eco_mode`                                  | `Sys.SetConfig`, then `Shelly.Reboot`     |
| Matter       | `matter.enable`, `Matter.GetStatus`                    | read-only                                 |
| Outputs      | `switch:N`, `light:N`, `cover:N` in the status         | `Switch.Set` / `Light.Set`                |
| Firmware     | `sys.available_updates`                                | `Shelly.Update`                           |
| Restart flag | `sys.restart_required`                                 | `Shelly.Reboot`                           |

Two details are easy to get wrong and worth knowing:

- Shelly's own web UI implements *auto update* as a schedule job with the
  timespec `0 0 0 * * 0,1,2,3,4,5,6` that calls `Shelly.Update`. There is
  no separate flag. This app reads and writes exactly that job.
- Firmware 2.0 removed the global `ble.enable` flag; only `ble.rpc.enable`
  remains. The app reads whichever exists and writes both on old firmware.

Gen1 devices answer `/shelly` with `type` and `fw` instead of `gen`; they are
listed with model and firmware and cannot be changed.

## Architecture

```
 browser ──LiveView──▶ DashboardLive ──subscribe──▶ Phoenix.PubSub "devices"
                            │                              ▲
                            │ scan / refresh / actions     │ snapshots
                            ▼                              │
                       ShellyHome.Devices (GenServer, in-memory inventory)
                            │
              ┌─────────────┼─────────────────┐
              ▼             ▼                 ▼
        Scanner        Shelly.Client     Shelly.Actions
      (GET /shelly)   (POST /rpc, Req)   (batch commands)
              └─────────────┴─────────────────┘
                            ▼
                     Shelly devices on the LAN
```

| Module                            | Responsibility                                                                 |
|-----------------------------------|--------------------------------------------------------------------------------|
| `ShellyHome.Scanner`              | Expands a subnet, probes hosts, normalises subnet input.                       |
| `ShellyHome.Shelly.Client`        | Thin HTTP client: `/shelly` and JSON-RPC over `/rpc`.                          |
| `ShellyHome.Shelly.Device`        | The device struct and how config/status/schedules map onto it; sort keys.      |
| `ShellyHome.Shelly.Actions`       | The batch actions and the auto-reboot rule.                                    |
| `ShellyHome.Devices`              | Owns the inventory: scans, periodic refresh, subnet override, broadcasts.      |
| `ShellyHome.Preferences`          | Persistent settings via `defaults` (macOS) or a JSON file.                     |
| `ShellyHome.Desktop`              | Desktop mode: port choice, single instance, browser, quit.                     |
| `ShellyHomeWeb.DashboardLive`     | The page: selection, filter, sorting, running batches.                         |
| `ShellyHomeWeb.ActionResults`     | Result badges and the rules for clearing them.                                 |
| `ShellyHomeWeb.HealthController`  | `GET /api/health`: app, version, build, OS pid and network status (`ok`, `unreachable`, `unknown`). |
| `ShellyHome.Desktop.LauncherWatch` | Stops the server when the app's launcher process disappears.                  |
| `ShellyHomeWeb.DesktopController` | `POST /quit` for the app's Quit button.                                        |

There is no database. The inventory is rebuilt by scanning, so a restart
costs one scan and nothing else.

## The macOS app

The app is the same server packaged with the Erlang runtime as a single
binary ([Burrito](https://github.com/burrito-elixir/burrito)) inside a
minimal `.app` bundle. The bundle's main executable is a small native
launcher (`rel/macos/launcher.c`) that starts that binary and stays alive
while it runs; macOS attributes the server's network access to it. Desktop
mode changes a few things:

- It listens on `localhost` only, on port 4040 or the next free one.
- It opens the dashboard in the default browser on start.
- The header gets a *Quit* button (top right, next to the theme switch) that
  stops the app.
- Activity Monitor shows three processes: *Shelly Home*, the launcher,
  *shelly_home*, Burrito's wrapper, and *beam.smp*, the server. Quitting
  *Shelly Home* stops all three within a few seconds. If the launcher is
  force-quit, the server notices within two seconds and shuts down by
  itself, which takes up to ten more seconds while open browser
  connections are closed.
- While the app runs, macOS does not start it a second time: double-clicking
  it does nothing visible. Use the open tab or `http://localhost:4040`.
- If a start does find a server on the port (one started from a terminal, or
  left behind by version 0.1.0), it asks it through `/api/health`. A server
  that reaches devices is reused: the browser opens and the new start exits.
  A server that reaches none is stopped and replaced.
- A fresh secret key is generated per start; nothing is shared over the
  network anyway.
- Logs go to `~/Library/Logs/Shelly Home/shelly-home.log` (three files of
  2 MB, rotated): scans, devices going offline or coming back, firmware
  changes, network status changes and every batch action with each failure.

### Building

Needs Elixir, `xz`, and Zig in exactly the version Burrito asks for
(currently 0.16.0). When Homebrew's `zig` has moved on, install the
versioned keg next to it (`brew install zig@0.16`); the build script picks
it up by itself. The bundled runtime is Burrito's universal
macOS build of OTP 29.0.5; the build script downloads it once into `.otp/`
and compiles the release with that very runtime, so bytecode and runtime
always match. (Homebrew's Erlang links OpenSSL dynamically and would not run
on another Mac, which is why the local install is not used.)

```bash
rel/macos/build.sh              # Apple Silicon → dist/Shelly-Home-macos_arm.zip
rel/macos/build.sh macos_intel  # Intel Macs   → dist/Shelly-Home-macos_intel.zip
```

Every build gets a unique release version such as `0.1.1-build.20261026002215`.
Burrito unpacks a binary only once per release version and removes the
payloads of lower versions, so a stamp per build makes sure the new code is
the one that runs and old runtimes are cleaned up. The footer of the page
shows the running build, e.g. `v0.1.1 · build 2026-10-26 00:22` (hover for
the full version); `mix phx.server` shows `development` instead.

The script builds the assets, runs `mix release` with Burrito, compiles the
launcher, assembles `dist/Shelly Home.app` (launcher, Burrito binary,
`Info.plist`, icon rendered from the favicon), signs it and zips it.
Relevant files: `rel/macos/build.sh`, `rel/macos/launcher.c`,
`rel/macos/signing-setup.sh`, `rel/macos/Info.plist`, `rel/vm.args.eex`,
`mix.exs` (`releases/0` with the OTP version).

### Signing

macOS remembers the *Local Network* permission per code signature, and it
uses the main executable's Mach-O UUID along with it. An ad-hoc signature
changes with every build, so every build would ask again. Instead, the app
is signed with a self-signed identity that stays the same, and the launcher
is compiled reproducibly, so its UUID stays the same too. A rebuilt app then
keeps the permission on every Mac that already allowed it.

Set the identity up once per build machine:

```bash
rel/macos/signing-setup.sh
```

It creates the certificate *Shelly Home (self-signed)* in its own keychain
under `~/Library/Application Support/Shelly Home Build/`, together with a
generated keychain password that `build.sh` uses. The login keychain and
the system's trust settings stay untouched; the certificate is not marked
as trusted and does not need to be. Back that directory up: a new identity
means one more permission prompt on every Mac that uses the app. Without
it, `build.sh` falls back to an ad-hoc signature.

The identity is not issued by Apple, so it does not help with Gatekeeper:
on another Mac the first start still needs *Open Anyway* once. A paid Apple
Developer ID plus notarisation would remove that step.

### Installing on another Mac

The app is self-signed, not notarised, so macOS is suspicious of it once:

1. Unzip and move *Shelly Home.app* to *Applications*.
2. Double-click. macOS refuses to open it. Go to *System Settings → Privacy &
   Security*, scroll down and click *Open Anyway*. Older macOS versions
   accept a right-click → *Open* instead.
3. On the first scan macOS asks whether the app may find devices on the
   local network. Allow it, otherwise no Shelly is found.

After that it is a normal app. The dashboard runs in the default browser.
Later versions signed with the same identity keep the Local Network
permission: replace the app in *Applications* and start it.

### What it leaves on disk

| Path                                                             | Contents                                   |
|------------------------------------------------------------------|--------------------------------------------|
| `~/Library/Application Support/.burrito/shelly_home_erts-*`      | The unpacked runtime (about 50 MB), created on first start. |
| `~/Library/Preferences/de.jonathanlang.shelly-home.plist`        | Preferences.                               |
| `~/Library/Logs/Shelly Home/`                                    | Logs.                                      |

To uninstall, quit the app, delete the app bundle and the preferences and
logs, and let the binary remove its runtime:

```bash
"Shelly Home.app/Contents/MacOS/shelly_home" maintenance uninstall
```

### Running the bare binary

The binary inside the bundle works from a terminal as well, which is handy
for debugging:

```bash
SHELLY_HOME_APP=1 "Shelly Home.app/Contents/MacOS/shelly_home" --no-halt
```

`--no-halt` matters: Burrito starts the VM through Elixir's command-line
runner, which stops the VM right after boot unless told otherwise (the
app's launcher passes it for you). Started from a terminal, the binary gets
the terminal's network access and needs no permission of its own.

## Running it somewhere else

The server that runs this app must be in the same network as the devices,
because the *server* talks to them, not the browser. A hosted web server
elsewhere cannot reach `192.168.x.x`. Good homes for a permanent instance
are a NAS, a Raspberry Pi or any always-on machine at home; reach it from
outside through a VPN such as Tailscale rather than by exposing it, since
there is no login.

For such a deployment build a normal release and set the usual Phoenix
variables:

```bash
MIX_ENV=prod mix assets.deploy
MIX_ENV=prod mix release
SECRET_KEY_BASE=$(mix phx.gen.secret) PHX_SERVER=true PHX_HOST=nas.local PORT=4000 \
  _build/prod/rel/shelly_home/bin/shelly_home start
```

## Website

`site/` holds a single-page website that explains the app, with an interactive
demo on made-up devices. `site/page.html` is the source. The build inlines the
D-DIN fonts and icons and fills in version and download size:

```bash
python3 site/build.py
```

Upload `site/public/` to any web server: `index.html` plus `downloads/` with
the current zip from `dist/`. The page loads nothing from other servers. While
the zip is missing, its download buttons say "Download coming soon".

## Development

```bash
mix test        # 74 tests, none of them touch the network
mix precommit   # compile with warnings as errors, format, test
```

Tests replace the scanner with `ShellyHome.FakeScanner` and use no
preferences store, so they can run anywhere. LiveView tests push device
snapshots into the page instead of scanning.

Project layout:

```
lib/shelly_home/          domain: scanner, devices, client, actions, preferences, desktop
lib/shelly_home_web/      Phoenix: dashboard LiveView, layouts, controllers, action results
assets/                   Tailwind CSS, JavaScript, favicon generator
rel/                      release and macOS packaging files
config/                   compile-time and runtime configuration
test/                     ExUnit tests and test support (fake scanner)
docs/                     screenshots
```

Useful things to know:

- **Adding an action**: add it to the list in `ShellyHome.Shelly.Actions`
  with a label, implement a `run/2` clause, and add a button to the action
  bar in `DashboardLive`. Put it in `confirm?/1` if it should ask first.
- **Icons**: `priv/static/images/favicon.svg` is the source. `python3
  assets/favicon/generate_rasters.py` renders `favicon.ico` and the Apple
  touch icon; `--icns` produces the app icon. It has no dependencies because
  the usual tools are missing on a fresh Mac and Quick Look paints
  transparent corners white.
- **Tailwind**: the project pins Tailwind 4.2.1 on purpose. The 4.3.0
  standalone binary is killed by macOS on Apple Silicon (invalid signature),
  and because 4.2.x cannot resolve plugins via `NODE_PATH`, `app.css` imports
  daisyUI with relative `../../deps` paths.

## Troubleshooting

**Red banner: "can't reach any device".** On macOS 15 or newer the app needs
the *Local Network* permission: *System Settings → Privacy & Security →
Local Network*, switch *Shelly Home* on. Without it every connection fails
instantly with "host unreachable" and a scan "finishes" in a few
milliseconds. The app retries on its own every 30 seconds; if the banner
stays, click *Quit* and start the app again. Builds signed with the Shelly
Home identity keep the permission across updates; ad-hoc builds ask again
every time (see [Signing](#signing)).

**No devices found.** Check that the subnet in the field is the one your
devices are in (`ifconfig` shows yours). Devices with a password set are
shown as offline; v1 does not send credentials.

**The macOS app refuses to open.** See [Installing on another
Mac](#installing-on-another-mac).

**Double-clicking the app does nothing.** It runs already; macOS only
activates a running app, and this one has no window. Open
`http://localhost:4040`, or check the log in `~/Library/Logs/Shelly Home/`.

**Quitting in Activity Monitor.** Quit *Shelly Home*; the server *beam.smp*
follows within two seconds. Version 0.1.0 did not do that: its server kept
running on its own, lost network access and was reused by every new start.
If you still have one of those, quit *beam.smp* in Activity Monitor.

**Port 4040 is taken.** The app picks another free port and prints it to the
log; the browser opens the right one.

**An update badge never clears.** The device came back with its old version.
Open its web UI (the IP is a link) to see what happened, then dismiss the
badge with ✕.

**A device shows "restart pending".** A config change is waiting for a
reboot. Select the device and use *Reboot*.

**Everything is greyed out after a scan.** Devices that did not answer the
last scan stay listed as offline with their last known data. Scan again once
they are back.

**A device I unplugged for good is still listed.** It stays as offline until
it has been silent for 24 hours; after that, *Scan network* removes it.
Quitting and restarting the app also clears it right away.

## Limits and ideas

Not supported in this version: Gen1 write actions, changing Matter, devices
that require a password, mDNS discovery, HTTPS and any kind of login. Ideas
for later: per-device detail pages, editing names, notifications when
updates appear, and a Linux build of the packaged app.
