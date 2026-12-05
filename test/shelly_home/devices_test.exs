defmodule ShellyHome.DevicesTest do
  use ExUnit.Case, async: true

  alias ShellyHome.Devices

  setup do
    name = :"devices_#{System.unique_integer([:positive])}"

    start_supervised!(
      {Devices,
       name: name,
       auto_scan: false,
       refresh_interval: :infinity,
       scanner: ShellyHome.FakeScanner,
       subnet: "192.168.1.x"}
    )

    %{server: name}
  end

  test "normalizes the configured subnet", %{server: server} do
    assert %{subnet: "192.168.1.0/24", default_subnet: "192.168.1.0/24"} =
             Devices.snapshot(server)
  end

  test "a scan with a new subnet keeps it for later scans", %{server: server} do
    Devices.subscribe()

    assert {:ok, "10.0.5.0/24"} = Devices.scan(server, subnet: "10.0.5.x")
    assert_receive {:devices, %{scanning?: false, subnet: "10.0.5.0/24"}}

    assert %{subnet: "10.0.5.0/24", default_subnet: "192.168.1.0/24"} =
             Devices.snapshot(server)

    # a plain scan reuses the overridden subnet
    assert {:ok, "10.0.5.0/24"} = Devices.scan(server, [])
    assert_receive {:devices, %{scanning?: false, subnet: "10.0.5.0/24"}}
  end

  describe "with a preferences store" do
    @describetag :tmp_dir

    setup %{tmp_dir: dir} do
      %{store: {:file, Path.join(dir, "preferences.json")}}
    end

    defp start(store, extra \\ []) do
      name = :"devices_#{System.unique_integer([:positive])}"

      start_supervised!(
        {Devices,
         [
           name: name,
           auto_scan: false,
           refresh_interval: :infinity,
           scanner: ShellyHome.FakeScanner,
           subnet: "192.168.1.0/24",
           preferences_store: store
         ] ++ extra},
        id: name
      )

      name
    end

    test "a saved subnet wins over the config default", %{store: store} do
      ShellyHome.Preferences.put("subnet", "10.0.5.x", store)
      server = start(store)

      assert %{subnet: "10.0.5.0/24", default_subnet: "192.168.1.0/24"} =
               Devices.snapshot(server)
    end

    test "an unusable saved subnet falls back to the default", %{store: store} do
      ShellyHome.Preferences.put("subnet", "garbage", store)

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          assert %{subnet: "192.168.1.0/24"} = Devices.snapshot(start(store))
        end)

      assert log =~ "ignoring saved subnet"
    end

    test "switching subnets is remembered, going back to the default forgets it", %{
      store: store
    } do
      Devices.subscribe()
      server = start(store)

      assert {:ok, "10.0.5.0/24"} = Devices.scan(server, subnet: "10.0.5.x")
      assert_receive {:devices, %{scanning?: false, subnet: "10.0.5.0/24"}}
      assert ShellyHome.Preferences.get("subnet", store) == "10.0.5.0/24"

      assert {:ok, "192.168.1.0/24"} = Devices.scan(server, subnet: "192.168.1.x")
      assert_receive {:devices, %{scanning?: false, subnet: "192.168.1.0/24"}}
      assert ShellyHome.Preferences.get("subnet", store) == nil
    end
  end

  describe "network status" do
    alias ShellyHome.Shelly.Device

    defp dev(online?, error \\ nil), do: %Device{ip: "10.0.0.1", online: online?, error: error}

    test "classify_poll/1: fine while one device answers" do
      assert Devices.classify_poll([]) == {:unknown, nil}
      assert Devices.classify_poll([dev(true), dev(false, "timeout")]) == {:ok, nil}

      assert Devices.classify_poll([
               dev(false, "host unreachable"),
               dev(false, "host unreachable"),
               dev(false, "timeout")
             ]) == {:unreachable, "host unreachable"}
    end

    test "classify_scan/5: a big subnet that fails instantly is blocked" do
      blocked = {:unreachable, Devices.fast_scan_error()}
      assert Devices.classify_scan(0, 90, 254, 1_500, []) == blocked
      # a real scan has to wait for timeouts
      assert Devices.classify_scan(0, 9_800, 254, 1_500, []) == {:unknown, nil}
      # tiny subnets can legitimately answer fast
      assert Devices.classify_scan(0, 90, 2, 1_500, []) == {:unknown, nil}
      assert Devices.classify_scan(3, 90, 254, 1_500, [dev(true)]) == {:ok, nil}
    end

    test "a scan that fails instantly marks the network unreachable" do
      name = :"devices_#{System.unique_integer([:positive])}"
      Devices.subscribe()

      start_supervised!(
        {Devices,
         name: name,
         auto_scan: false,
         refresh_interval: :infinity,
         scanner: ShellyHome.FakeScanner,
         subnet: "192.168.1.0/24",
         unreachable_scan_ms: 60_000},
        id: name
      )

      assert %{network: :unknown} = Devices.snapshot(name)

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          Devices.scan(name, [])
          assert_receive {:devices, %{scanning?: false, network: :unreachable} = snap}
          assert snap.network_error == Devices.fast_scan_error()
        end)

      assert log =~ "no Shelly device reachable"

      # with nothing to poll, the next tick scans again
      send(Process.whereis(name), :tick)
      assert_receive {:devices, %{scanning?: true}}
      assert_receive {:devices, %{scanning?: false, network: :unreachable}}
    end
  end

  describe "forgetting devices that are gone" do
    alias ShellyHome.Shelly.Device

    @day 24 * 60 * 60 * 1000

    defp ago_ms(ms), do: DateTime.add(DateTime.utc_now(), -ms, :millisecond)

    defp offline(ip, seen_ago_ms),
      do: %Device{ip: ip, gen: 3, supported?: true, online: false, last_seen: ago_ms(seen_ago_ms)}

    # a server whose scans find the plug at .10 and that already knows a
    # device gone for two days (.20) and one gone for an hour (.30)
    defp start_with_history(scanner \\ ShellyHome.OneDeviceScanner) do
      name = :"devices_#{System.unique_integer([:positive])}"

      start_supervised!(
        {Devices,
         name: name,
         auto_scan: false,
         refresh_interval: :infinity,
         scanner: scanner,
         load_details: & &1,
         subnet: "192.168.1.0/24",
         unreachable_scan_ms: 0,
         forget_after_ms: @day},
        id: name
      )

      :sys.replace_state(name, fn state ->
        devices = %{
          "192.168.1.20" => offline("192.168.1.20", 2 * @day),
          "192.168.1.30" => offline("192.168.1.30", 60 * 60 * 1000)
        }

        %{state | devices: devices}
      end)

      Devices.subscribe()
      name
    end

    defp ips(snapshot), do: snapshot.devices |> Enum.map(& &1.ip) |> Enum.sort()

    test "a manual scan drops devices offline for longer than the window" do
      server = start_with_history()

      assert {:ok, _} = Devices.scan(server, [])
      assert_receive {:devices, %{scanning?: false} = snap}
      assert ips(snap) == ["192.168.1.10", "192.168.1.30"]

      # the one gone for an hour stays, flagged offline
      assert %Device{online: false, error: "not found in last scan"} =
               Devices.get(server, "192.168.1.30")
    end

    test "the automatic scan keeps them" do
      server = start_with_history()

      send(server, :scan)
      assert_receive {:devices, %{scanning?: false} = snap}
      assert ips(snap) == ["192.168.1.10", "192.168.1.20", "192.168.1.30"]
    end

    test "a manual scan that finds nothing keeps them" do
      server = start_with_history(ShellyHome.FakeScanner)

      ExUnit.CaptureLog.capture_log(fn ->
        assert {:ok, _} = Devices.scan(server, [])
        assert_receive {:devices, %{scanning?: false} = snap}
        assert ips(snap) == ["192.168.1.20", "192.168.1.30"]
      end)
    end

    test "a manual scan asked for during the automatic one still forgets" do
      server = start_with_history()

      :ok = :sys.suspend(server)
      send(server, :scan)
      reply = Task.async(fn -> Devices.scan(server, []) end)
      :ok = :sys.resume(server)
      assert {:ok, _} = Task.await(reply)

      assert_receive {:devices, %{scanning?: false} = snap}
      assert ips(snap) == ["192.168.1.10", "192.168.1.30"]

      # one scan only: the manual request joined the running one
      assert_received {:devices, %{scanning?: true}}
      refute_received {:devices, %{scanning?: true}}
    end

    test "the snapshot carries the window" do
      assert %{forget_after_ms: @day} = Devices.snapshot(start_with_history())
    end

    test "forgettable?/3" do
      now = DateTime.utc_now()
      gone = offline("10.0.0.1", 2 * @day)

      assert Devices.forgettable?(gone, @day, now)
      refute Devices.forgettable?(offline("10.0.0.1", @day - 60_000), @day, now)
      refute Devices.forgettable?(%{gone | online: true}, @day, now)
      refute Devices.forgettable?(gone, :infinity, now)
      assert Devices.forgettable?(%{gone | last_seen: nil}, @day, now)
    end
  end

  test "rejects an invalid subnet without scanning", %{server: server} do
    assert {:error, message} = Devices.scan(server, subnet: "300.1.1.x")
    assert message =~ "not a valid IPv4 address"
    assert %{subnet: "192.168.1.0/24", scanning?: false} = Devices.snapshot(server)
  end
end
