# Shelly Home

A small local dashboard for all Shelly relays (Gen2+) on your home network.
It scans a subnet, lists every device with name, IP, firmware and the settings
you care about, and lets you change those settings on many devices at once.

Built with Elixir, Phoenix LiveView and Tailwind. No database: the device
inventory lives in memory and is rebuilt by scanning.

## Features

- **Discovery**: probes every host of the configured subnet with `GET /shelly`.
- **Overview** per device: name, model, IP, firmware, available updates,
  relay/light/cover state, Bluetooth, Wi-Fi access point, auto-update,
  eco mode, Matter, signal strength and uptime.
- **Batch actions** on selected devices: Bluetooth on/off, AP on/off,
  auto-update on/off, eco mode on/off, relays on/off, install stable/beta
  firmware, reboot. Config changes that report `restart_required` reboot the
  device automatically.
- **One-click groups**: the stat cards (discovered, online, updates, restart
  pending) select exactly the devices they count, so "update everything that
  has an update" is a click on the card followed by *Update stable* in the
  action bar. Clicking the card again clears the selection.
- **Sortable columns**: click a header to sort by name, IP, firmware version,
  outputs, any of the setting flags or signal strength; click again to flip.
- **Live**: known devices are re-polled every 30 s; the page updates in place.
- Gen1 devices are listed read-only.

## Requirements

- Elixir 1.17+ / Erlang OTP 27+ (`brew install elixir`)
- Shelly devices without authentication on the same network

## Running

```bash
mix setup
mix phx.server
```

Then open <http://localhost:4000>.

Configuration lives in `config/config.exs` under `ShellyHome.Devices`
(subnet, refresh interval, timeouts). The default subnet is `192.168.1.0/24`.
It can be changed for the running session from the dashboard (the field next
to *Scan network*, shorthand like `192.168.2.x` works) and reverts to the
default on restart. To change the default without editing the config:

```bash
SHELLY_SUBNET=192.168.2.0/24 mix phx.server
```

## How settings map to the Shelly RPC API

| Setting      | Read from                                  | Written with                                        |
|--------------|--------------------------------------------|-----------------------------------------------------|
| Bluetooth    | `ble.enable` (< 2.0) / `ble.rpc.enable`    | `BLE.SetConfig`                                     |
| Access point | `wifi.ap.enable`                           | `WiFi.SetConfig`                                    |
| Auto-update  | `Schedule.List` job calling `Shelly.Update` | `Schedule.Create` / `Schedule.Delete`               |
| Eco mode     | `sys.device.eco_mode`                      | `Sys.SetConfig` + `Shelly.Reboot`                   |
| Matter       | `matter.enable`, `Matter.GetStatus`        | read-only in v1                                     |
| Relays       | `switch:N.output`, `light:N.output`        | `Switch.Set` / `Light.Set`                          |
| Firmware     | `sys.available_updates`                    | `Shelly.Update`                                     |

## macOS app

For people without Elixir there is a double-clickable app. It bundles the
Erlang runtime, serves the dashboard on `http://localhost:4040` (or the next
free port), opens it in the default browser and adds a *Quit* button to the
header. Settings such as the scan subnet are kept in
`~/Library/Preferences/de.jonathanlang.shelly-home.plist` (`defaults read
de.jonathanlang.shelly-home`), logs in `~/Library/Logs/Shelly Home/`.

Build it with Zig installed (`brew install zig`, the version Burrito asks for):

```bash
rel/macos/build.sh              # Apple Silicon → dist/Shelly-Home-macos_arm.zip
rel/macos/build.sh macos_intel  # Intel Macs
```

The first run downloads the packaged OTP into `.otp/`. The result is
ad-hoc signed only, so on the receiving Mac:

1. Unzip and move *Shelly Home.app* to *Applications*.
2. First launch: macOS refuses it. Open *System Settings → Privacy &
   Security*, scroll down and click *Open Anyway* (on older macOS a
   right-click → *Open* on the app does the same).
3. Allow *Local Network* access when asked, otherwise no Shelly is found.

A second double-click while the app runs just opens the dashboard again.
The bare binary inside the bundle can be run from a terminal too:
`SHELLY_HOME_APP=1 "Shelly Home.app/Contents/MacOS/shelly_home" --no-halt`.

## Development

```bash
mix test
mix precommit   # compile with warnings as errors, format, test
```
