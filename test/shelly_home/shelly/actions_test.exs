defmodule ShellyHome.Shelly.ActionsTest do
  use ExUnit.Case, async: true

  alias ShellyHome.Shelly.{Actions, Device}

  test "parse/1 maps UI names to actions and rejects unknown ones" do
    assert Actions.parse("ble_off") == :ble_off
    assert Actions.parse("reboot") == :reboot
    assert Actions.parse("rm_rf") == nil
  end

  test "every action has a label" do
    for {action, _} <- Actions.all(), do: assert(is_binary(Actions.label(action)))
  end

  test "destructive actions require confirmation" do
    assert Actions.confirm?(:reboot)
    assert Actions.confirm?(:update_stable)
    assert Actions.confirm?(:eco_on)
    refute Actions.confirm?(:ble_off)
  end

  test "gen1 devices are rejected without touching the network" do
    device = Device.from_info("192.0.2.1", %{"type" => "SHDM-2", "mac" => "AA", "fw" => "x"})
    assert {:error, "unsupported device (Gen1)"} = Actions.run(device, :ble_off)
  end

  test "auto-update no-ops when already in the requested state" do
    base = %Device{ip: "192.0.2.1", supported?: true}

    assert {:ok, _} =
             Actions.run(
               %{base | auto_update: %{enabled: true, stage: "stable", job_ids: [1]}},
               :auto_update_on
             )

    assert {:ok, _} =
             Actions.run(
               %{base | auto_update: %{enabled: false, stage: nil, job_ids: []}},
               :auto_update_off
             )
  end

  test "relay actions fail cleanly on devices without switchable outputs" do
    device = %Device{ip: "192.0.2.1", supported?: true, outputs: []}
    assert {:error, "no switchable outputs"} = Actions.run(device, :relay_on)
  end

  test "updates fail cleanly when no update is available" do
    device = %Device{ip: "192.0.2.1", supported?: true, updates: %{stable: nil, beta: nil}}
    assert {:error, "no stable update available"} = Actions.run(device, :update_stable)
  end
end
