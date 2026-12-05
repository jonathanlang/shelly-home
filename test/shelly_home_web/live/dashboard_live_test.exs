defmodule ShellyHomeWeb.DashboardLiveTest do
  use ShellyHomeWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias ShellyHome.Shelly.Device

  defp snapshot(devices) do
    %{
      devices: devices,
      subnet: "192.168.1.0/24",
      default_subnet: "192.168.1.0/24",
      scanning?: false,
      refreshing?: false,
      last_scan: DateTime.utc_now(),
      last_refresh: DateTime.utc_now(),
      network: :ok,
      network_error: nil,
      forget_after_ms: 24 * 60 * 60 * 1000
    }
  end

  defp device(ip, name, attrs \\ %{}) do
    struct!(
      %Device{
        ip: ip,
        id: "shelly-#{ip}",
        name: name,
        model: "S4DM",
        app: "DimmerG4",
        gen: 4,
        fw_version: "2.0.0",
        supported?: true,
        online: true,
        ble: false,
        ap: false,
        eco_mode: false,
        auto_update: %{enabled: false, stage: nil, job_ids: []},
        outputs: [%{key: "light:0", type: "light", id: 0, name: nil, on: true, state: nil}]
      },
      attrs
    )
  end

  test "renders the empty state before any scan", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")

    assert has_element?(view, "#build-version", "development")

    assert has_element?(view, "#devices")
    assert has_element?(view, "#btn-scan")
    refute has_element?(view, "#action-bar")
  end

  test "renders devices pushed via PubSub and supports selection", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")

    devices = [
      device("192.168.1.10", "Kitchen"),
      device("192.168.1.11", "Hall", %{updates: %{stable: "2.0.1", beta: nil}}),
      device("192.168.1.90", "Old", %{supported?: false, gen: 1})
    ]

    send(view.pid, {:devices, snapshot(devices)})

    assert has_element?(view, "#device-192-168-1-10")
    assert has_element?(view, "#device-192-168-1-11", "2.0.1")
    refute has_element?(view, "#action-bar")

    view |> element("#device-192-168-1-10") |> render_click()
    assert has_element?(view, "#action-bar", "1 selected")

    # select all only picks supported devices
    view |> element("#select-all") |> render_click()
    assert has_element?(view, "#action-bar", "2 selected")

    view |> element("#btn-clear-selection") |> render_click()
    refute has_element?(view, "#action-bar")
  end

  test "filters devices by name or ip", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")

    send(
      view.pid,
      {:devices, snapshot([device("192.168.1.10", "Kitchen"), device("192.168.1.11", "Hall")])}
    )

    view |> element("form[phx-change=filter]") |> render_change(%{"filter" => "kitch"})

    assert has_element?(view, "#device-192-168-1-10")
    refute has_element?(view, "#device-192-168-1-11")
  end

  test "stat cards select the devices they count", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")

    # nothing to select yet: cards are plain, not buttons
    assert has_element?(view, "div#stat-updates")
    refute has_element?(view, "button#stat-updates")

    devices = [
      device("192.168.1.10", "Kitchen", %{updates: %{stable: "2.0.1", beta: nil}}),
      device("192.168.1.11", "Hall", %{updates: %{stable: "2.0.1", beta: nil}, online: false}),
      device("192.168.1.12", "Garage", %{restart_required: true}),
      device("192.168.1.90", "Old", %{
        supported?: false,
        gen: 1,
        updates: %{stable: "1.14.1", beta: nil}
      })
    ]

    send(view.pid, {:devices, snapshot(devices)})

    # a text filter must not hide selected rows
    view |> element("form[phx-change=filter]") |> render_change(%{"filter" => "garage"})
    refute has_element?(view, "#device-192-168-1-10")

    # the offline Hall's update info is stale: not counted, not selected
    assert has_element?(view, "button#stat-updates", "1")

    view |> element("button#stat-updates") |> render_click()
    assert has_element?(view, "#action-bar", "1")
    assert has_element?(view, "tr#device-192-168-1-10.is-selected")
    refute has_element?(view, "tr#device-192-168-1-11.is-selected")
    refute has_element?(view, "tr#device-192-168-1-12.is-selected")
    refute has_element?(view, "tr#device-192-168-1-90.is-selected")
    assert has_element?(view, "#filter[value='']")
    assert has_element?(view, "button#stat-updates", "click to clear")

    # switching to another card replaces the selection
    view |> element("button#stat-restart") |> render_click()
    assert has_element?(view, "#action-bar", "1")
    assert has_element?(view, "tr#device-192-168-1-12.is-selected")
    refute has_element?(view, "tr#device-192-168-1-10.is-selected")

    # clicking the active card again clears it
    view |> element("button#stat-restart") |> render_click()
    refute has_element?(view, "#action-bar")
  end

  test "a banner explains when no device can be reached", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")

    offline = [
      device("192.168.1.10", "Kitchen", %{online: false, error: "host unreachable"}),
      device("192.168.1.11", "Hall", %{
        online: false,
        error: "host unreachable",
        updates: %{stable: "2.1.0", beta: nil}
      })
    ]

    send(
      view.pid,
      {:devices, %{snapshot(offline) | network: :unreachable, network_error: "host unreachable"}}
    )

    assert has_element?(view, "#network-banner", "can't reach any device")
    assert has_element?(view, "#network-banner", "Local Network")
    assert has_element?(view, "#network-banner", "last successful poll")
    # stale update info is not offered as an action
    assert has_element?(view, "div#stat-updates")
    refute has_element?(view, "button#stat-updates")

    # other errors get the generic hint
    send(
      view.pid,
      {:devices, %{snapshot(offline) | network: :unreachable, network_error: "timeout"}}
    )

    assert has_element?(view, "#network-banner", "same network")
    refute has_element?(view, "#network-banner", "Local Network")

    # blocked before anything was found: nothing stale to warn about
    send(view.pid, {:devices, %{snapshot([]) | network: :unreachable, network_error: nil}})
    assert has_element?(view, "#network-banner", "Local Network")
    refute has_element?(view, "#network-banner", "last successful poll")

    # gone as soon as a device answers again
    send(view.pid, {:devices, snapshot([device("192.168.1.10", "Kitchen")])})
    refute has_element?(view, "#network-banner")
  end

  test "the offline chip says when a device was last seen and whether a scan drops it", %{
    conn: conn
  } do
    {:ok, view, _html} = live(conn, ~p"/")
    seen = fn hours -> DateTime.add(DateTime.utc_now(), -hours * 3600) end

    devices = [
      device("192.168.1.10", "Kitchen"),
      device("192.168.1.20", "Old dimmer", %{
        online: false,
        error: "host unreachable",
        last_seen: seen.(50)
      }),
      device("192.168.1.30", "Hall", %{online: false, error: "timeout", last_seen: seen.(3)})
    ]

    send(view.pid, {:devices, snapshot(devices)})

    assert has_element?(
             view,
             ~s|#device-192-168-1-20 [title="host unreachable · last seen 2 days ago · Scan network removes it"]|
           )

    assert has_element?(view, ~s|#device-192-168-1-30 [title="timeout · last seen 3 h ago"]|)
  end

  test "the status column shows free RAM and the low-water mark", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")

    devices = [
      device("192.168.1.10", "Kitchen", %{
        uptime: 90_000,
        ram: %{size: 341_828, free: 163_976, min_free: 114_036}
      }),
      device("192.168.1.11", "Hall", %{ram: %{size: 275_552, free: 106_592, min_free: nil}}),
      device("192.168.1.12", "Cellar")
    ]

    send(view.pid, {:devices, snapshot(devices)})

    assert has_element?(view, "th", "Status")
    refute has_element?(view, "th", "Signal")

    assert has_element?(
             view,
             ~s|#device-192-168-1-10 [title="160 of 334 KB free (48 %) · lowest since boot: 111 KB"]|,
             ~r/RAM 160 KB free\s+· low 111 KB/
           )

    assert has_element?(
             view,
             ~s|#device-192-168-1-11 [title="104 of 269 KB free (39 %)"]|,
             "RAM 104 KB free"
           )

    refute has_element?(view, "#device-192-168-1-11", "low")
    refute has_element?(view, "#device-192-168-1-12", "RAM")
  end

  test "ago/2 picks a readable unit" do
    now = ~U[2026-12-05 12:00:00Z]
    ago = &ShellyHomeWeb.DashboardLive.ago(DateTime.add(now, -&1), now)

    assert ago.(30) == "just now"
    assert ago.(5 * 60) == "5 min ago"
    assert ago.(89 * 60) == "89 min ago"
    assert ago.(3 * 3600) == "3 h ago"
    assert ago.(36 * 3600) == "2 days ago"
    assert ago.(31 * 86_400) == "31 days ago"
  end

  test "columns sort by clicking the header", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")

    devices = [
      device("192.168.1.100", "Alpha", %{fw_version: "2.0.0", rssi: -55}),
      device("192.168.1.9", "Bravo", %{fw_version: "2.0.1-beta2", rssi: -40}),
      device("192.168.1.30", "Charlie", %{fw_version: "1.7.5", rssi: -70})
    ]

    send(view.pid, {:devices, snapshot(devices)})

    # default: by name
    assert row_order(view) == ~w(192.168.1.100 192.168.1.9 192.168.1.30)
    assert has_element?(view, "th[aria-sort=ascending] #sort-name")

    # numeric ip, ascending then descending
    view |> element("#sort-ip") |> render_click()
    assert row_order(view) == ~w(192.168.1.9 192.168.1.30 192.168.1.100)
    assert has_element?(view, "th[aria-sort=ascending] #sort-ip")

    view |> element("#sort-ip") |> render_click()
    assert row_order(view) == ~w(192.168.1.100 192.168.1.30 192.168.1.9)
    assert has_element?(view, "th[aria-sort=descending] #sort-ip")

    # firmware by version, pre-release after the release it precedes
    view |> element("#sort-firmware") |> render_click()
    assert row_order(view) == ~w(192.168.1.30 192.168.1.100 192.168.1.9)

    # strongest signal first
    view |> element("#sort-signal") |> render_click()
    view |> element("#sort-signal") |> render_click()
    assert row_order(view) == ~w(192.168.1.9 192.168.1.100 192.168.1.30)
  end

  defp row_order(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("tr[id^=device-]")
    |> LazyHTML.attribute("id")
    |> Enum.map(&(&1 |> String.replace_prefix("device-", "") |> String.replace("-", ".")))
  end

  test "the scan subnet can be overridden for the session", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")
    assert has_element?(view, "#subnet[value='192.168.1.0/24']")
    refute has_element?(view, "#btn-reset-subnet")

    # invalid input shows an inline error and changes nothing
    view |> form("#scan-form", %{subnet: "nope"}) |> render_submit()
    assert has_element?(view, "#scan-form .text-error")
    assert %{subnet: "192.168.1.0/24"} = ShellyHome.Devices.snapshot()

    # valid input is normalized, applied and shown
    ShellyHome.Devices.subscribe()
    view |> form("#scan-form", %{subnet: "192.168.7.x"}) |> render_submit()
    refute has_element?(view, "#scan-form .text-error")
    assert has_element?(view, "#subnet[value='192.168.7.0/24']")
    assert has_element?(view, "#btn-reset-subnet")
    assert_receive {:devices, %{scanning?: false, subnet: "192.168.7.0/24"}}

    # reset only restores the input, the next scan applies it
    view |> element("#btn-reset-subnet") |> render_click()
    assert has_element?(view, "#subnet[value='192.168.1.0/24']")
    refute has_element?(view, "#btn-reset-subnet")

    view |> form("#scan-form", %{subnet: "192.168.1.0/24"}) |> render_submit()
    assert_receive {:devices, %{scanning?: false, subnet: "192.168.1.0/24"}}
  end

  # the failed batch is logged on purpose
  @tag capture_log: true
  test "running an action on a rejected gen1 device reports the failure", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")
    gen1 = device("192.168.1.90", "Old", %{supported?: false, gen: 1})
    send(view.pid, {:devices, snapshot([gen1])})

    # selection is only possible via the event, since the checkbox is disabled in the UI
    render_click(view, "toggle", %{"ip" => "192.168.1.90"})
    render_click(view, "run", %{"action" => "ble_off"})

    assert render_async(view) =~ "unsupported device (Gen1)"
    assert has_element?(view, "#device-192-168-1-90 .text-error", "unsupported")

    # errors survive later polls, even when the device is online...
    later = %{gen1 | last_seen: DateTime.add(DateTime.utc_now(), 120, :second)}
    send(view.pid, {:devices, snapshot([later])})
    assert has_element?(view, "#device-192-168-1-90 .text-error", "unsupported")

    # ...until dismissed
    view |> element("#dismiss-192-168-1-90") |> render_click()
    refute has_element?(view, "#device-192-168-1-90 .text-error")
  end
end
