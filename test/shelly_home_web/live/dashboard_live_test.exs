defmodule ShellyHomeWeb.DashboardLiveTest do
  use ShellyHomeWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias ShellyHome.Shelly.Device

  defp snapshot(devices) do
    %{
      devices: devices,
      scanning?: false,
      refreshing?: false,
      last_scan: DateTime.utc_now(),
      last_refresh: DateTime.utc_now()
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

  test "running an action on a rejected gen1 device reports the failure", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")
    gen1 = device("192.168.1.90", "Old", %{supported?: false, gen: 1})
    send(view.pid, {:devices, snapshot([gen1])})

    # selection is only possible via the event, since the checkbox is disabled in the UI
    render_click(view, "toggle", %{"ip" => "192.168.1.90"})
    render_click(view, "run", %{"action" => "ble_off"})

    assert render_async(view) =~ "unsupported device (Gen1)"
    assert has_element?(view, "#device-192-168-1-90 .text-error", "unsupported")
  end
end
