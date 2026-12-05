defmodule ShellyHome.Shelly.DeviceTest do
  use ExUnit.Case, async: true

  alias ShellyHome.Shelly.Device

  @gen3_info %{
    "name" => "Kitchen ceiling",
    "id" => "shellydimmerg3-a1b2c3d4e5f6",
    "mac" => "A1B2C3D4E5F6",
    "model" => "S3DM-0A101WWL",
    "gen" => 3,
    "fw_id" => "20260710-101105/2.0.0-g87fbfa4",
    "ver" => "2.0.0",
    "app" => "DimmerG3",
    "auth_en" => false
  }

  @gen1_info %{
    "type" => "SHDM-2",
    "mac" => "B8D1F3A5C7E9",
    "auth" => false,
    "fw" => "20230913-114008/v1.14.0-gcb84623"
  }

  describe "from_info/2" do
    test "builds a supported gen2+ device" do
      device = Device.from_info("192.168.1.39", @gen3_info)

      assert device.supported?
      assert device.online
      assert device.name == "Kitchen ceiling"
      assert device.fw_version == "2.0.0"
      assert device.gen == 3
    end

    test "treats blank names as missing" do
      device = Device.from_info("1.2.3.4", %{@gen3_info | "name" => nil})
      assert device.name == nil
      assert Device.display_name(device) == "shellydimmerg3-a1b2c3d4e5f6"
    end

    test "builds an unsupported gen1 device" do
      device = Device.from_info("192.168.1.90", @gen1_info)

      refute device.supported?
      assert device.gen == 1
      assert device.model == "SHDM-2"
      assert device.fw_version =~ "v1.14.0"
    end
  end

  describe "apply_details/4" do
    test "reads firmware 2.0 layout (ble.rpc only, matter, light output, no auto-update)" do
      config = %{
        "ble" => %{"rpc" => %{"enable" => false}},
        "matter" => %{"enable" => false},
        "cloud" => %{"enable" => false},
        "sys" => %{"device" => %{"name" => "Kitchen ceiling", "eco_mode" => false}},
        "wifi" => %{"ap" => %{"enable" => false}},
        "light:0" => %{"name" => nil}
      }

      status = %{
        "sys" => %{
          "available_updates" => %{"beta" => %{"version" => "2.0.1-beta2"}},
          "restart_required" => true,
          "uptime" => 32_702,
          "ram_size" => 341_828,
          "ram_free" => 163_976,
          "ram_min_free" => 114_036
        },
        "matter" => %{"num_fabrics" => 0, "commissionable" => false},
        "wifi" => %{"sta_ip" => "192.168.1.39", "rssi" => -63},
        "light:0" => %{"output" => false, "brightness" => 30}
      }

      device =
        "192.168.1.39"
        |> Device.from_info(@gen3_info)
        |> Device.apply_details(config, status, %{"jobs" => [], "rev" => 0})

      assert device.ble == false
      refute device.ble_legacy?
      assert device.ap == false
      assert device.eco_mode == false
      assert device.matter == %{enabled: false, fabrics: 0, commissionable: false}
      assert device.auto_update == %{enabled: false, stage: nil, job_ids: []}
      assert device.updates == %{stable: nil, beta: "2.0.1-beta2"}
      assert device.restart_required
      assert device.rssi == -63
      assert device.ram == %{size: 341_828, free: 163_976, min_free: 114_036}
      assert [%{key: "light:0", type: "light", id: 0, on: false}] = device.outputs
    end

    test "reads legacy ble.enable and an auto-update schedule job" do
      config = %{
        "ble" => %{"enable" => true, "rpc" => %{"enable" => true}},
        "sys" => %{"device" => %{"name" => "Den", "eco_mode" => true}},
        "wifi" => %{"ap" => %{"enable" => true}},
        "switch:0" => %{"name" => "Plug"}
      }

      status = %{
        "sys" => %{"available_updates" => %{"stable" => %{"version" => "2.0.0"}}},
        "switch:0" => %{"output" => true}
      }

      schedules = %{
        "jobs" => [
          %{
            "id" => 1,
            "enable" => true,
            "timespec" => "0 0 0 * * 0,1,2,3,4,5,6",
            "calls" => [%{"method" => "Shelly.Update", "params" => %{"stage" => "beta"}}]
          },
          %{"id" => 2, "enable" => true, "calls" => [%{"method" => "Switch.Set"}]}
        ]
      }

      device =
        "192.168.1.21"
        |> Device.from_info(@gen3_info)
        |> Device.apply_details(config, status, schedules)

      assert device.ble == true
      assert device.ble_legacy?
      assert device.ap == true
      assert device.eco_mode == true
      assert device.matter == nil
      assert device.auto_update == %{enabled: true, stage: "beta", job_ids: [1]}
      assert device.updates.stable == "2.0.0"
      assert [%{key: "switch:0", name: "Plug", on: true}] = device.outputs
      assert [%{type: "switch"}] = Device.switchable_outputs(device)
    end

    test "covers are listed but not switchable" do
      status = %{"cover:0" => %{"state" => "closed"}}
      device = Device.from_info("1.1.1.1", @gen3_info) |> Device.apply_details(%{}, status, %{})

      assert [%{type: "cover", state: "closed", on: nil}] = device.outputs
      assert Device.switchable_outputs(device) == []
    end
  end

  test "mark_offline/2 keeps data and records the reason" do
    device = Device.from_info("1.1.1.1", @gen3_info) |> Device.mark_offline("timeout")
    refute device.online
    assert device.error == "timeout"
    assert device.name == "Kitchen ceiling"
  end

  test "version_key/1 orders firmware versions numerically with pre-releases first" do
    keys =
      Enum.map(
        ~w(2.0.0 2.0.0-beta1 2.0.1-beta2 1.7.99-dimmerg4-prod1 10.0.0),
        &Device.version_key/1
      )

    assert Enum.sort(keys) ==
             Enum.map(
               ~w(1.7.99-dimmerg4-prod1 2.0.0-beta1 2.0.0 2.0.1-beta2 10.0.0),
               &Device.version_key/1
             )

    assert Device.version_key(nil) < Device.version_key("0.0.1")
  end

  test "ip_key/1 sorts numerically per octet" do
    assert Device.ip_key("192.168.1.9") < Device.ip_key("192.168.1.30")
    assert Device.ip_key("192.168.1.30") < Device.ip_key("192.168.1.100")
  end

  test "sort_key/1 puts supported devices first, then by name" do
    a = Device.from_info("1.1.1.1", %{@gen3_info | "name" => "zeta"})
    b = Device.from_info("1.1.1.2", %{@gen3_info | "name" => "Alpha"})
    c = Device.from_info("1.1.1.3", @gen1_info)

    assert Enum.sort_by([a, c, b], &Device.sort_key/1) |> Enum.map(& &1.ip) ==
             ["1.1.1.2", "1.1.1.1", "1.1.1.3"]
  end
end
