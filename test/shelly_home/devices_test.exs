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

  test "rejects an invalid subnet without scanning", %{server: server} do
    assert {:error, message} = Devices.scan(server, subnet: "300.1.1.x")
    assert message =~ "not a valid IPv4 address"
    assert %{subnet: "192.168.1.0/24", scanning?: false} = Devices.snapshot(server)
  end
end
