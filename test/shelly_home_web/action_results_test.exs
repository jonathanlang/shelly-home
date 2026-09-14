defmodule ShellyHomeWeb.ActionResultsTest do
  use ExUnit.Case, async: true

  alias ShellyHome.Shelly.Device
  alias ShellyHomeWeb.ActionResults

  @t0 ~U[2026-09-14 10:00:00Z]

  defp device(ip, online?, seen_after_seconds, attrs \\ %{}) do
    struct!(
      %Device{
        ip: ip,
        supported?: true,
        online: online?,
        fw_version: "2.0.0",
        updates: %{stable: "2.0.1", beta: "2.1.0-beta1"},
        last_seen: DateTime.add(@t0, seen_after_seconds, :second)
      },
      attrs
    )
  end

  defp targets, do: [device("10.0.0.1", true, 0), device("10.0.0.2", true, 0)]

  defp reboot_results do
    ActionResults.record(
      :reboot,
      %{"10.0.0.1" => {:ok, "rebooting"}, "10.0.0.2" => {:error, "timeout"}},
      targets(),
      @t0
    )
  end

  defp update_results do
    ActionResults.record(
      :update_stable,
      %{"10.0.0.1" => {:ok, "updating to stable 2.0.1"}},
      targets(),
      @t0
    )
  end

  test "record/4 stamps the outcome and remembers what confirms it" do
    assert %{"10.0.0.1" => %{status: :ok, message: "rebooting", at: @t0, until: :back_online}} =
             reboot_results()

    assert %{"10.0.0.1" => %{until: {:fw_version, "2.0.1"}}} = update_results()
    assert ActionResults.summary(reboot_results()) == {1, 1}
    assert ActionResults.pending?(update_results()["10.0.0.1"])
    refute ActionResults.pending?(reboot_results()["10.0.0.1"])
  end

  test "an ok result stays while the device is offline or was polled too early" do
    still_rebooting = [device("10.0.0.1", false, 30), device("10.0.0.2", true, 30)]
    assert Map.has_key?(ActionResults.prune(reboot_results(), still_rebooting), "10.0.0.1")

    polled_right_after = [device("10.0.0.1", true, ActionResults.settle_seconds() - 1)]
    assert Map.has_key?(ActionResults.prune(reboot_results(), polled_right_after), "10.0.0.1")
  end

  test "an ok result clears once the device reports back after the settle window" do
    back = [
      device("10.0.0.1", true, ActionResults.settle_seconds()),
      device("10.0.0.2", true, 60)
    ]

    pruned = ActionResults.prune(reboot_results(), back)

    refute Map.has_key?(pruned, "10.0.0.1")
    # errors are kept even though the device is online again
    assert %{status: :error} = pruned["10.0.0.2"]
  end

  test "an update result stays until the new firmware version is running" do
    old_version_still_online = [device("10.0.0.1", true, 120)]

    assert Map.has_key?(
             ActionResults.prune(update_results(), old_version_still_online),
             "10.0.0.1"
           )

    new_version_but_offline = [device("10.0.0.1", false, 120, %{fw_version: "2.0.1"})]

    assert Map.has_key?(
             ActionResults.prune(update_results(), new_version_but_offline),
             "10.0.0.1"
           )

    installed = [device("10.0.0.1", true, 1, %{fw_version: "2.0.1"})]
    assert ActionResults.prune(update_results(), installed) == %{}
  end

  test "a beta update waits for the beta version" do
    results =
      ActionResults.record(:update_beta, %{"10.0.0.1" => {:ok, "updating"}}, targets(), @t0)

    assert %{"10.0.0.1" => %{until: {:fw_version, "2.1.0-beta1"}}} = results
  end

  test "results for devices that vanished from the list are dropped" do
    assert ActionResults.prune(reboot_results(), []) == %{}
  end

  test "dismiss/2 removes a single result" do
    assert ActionResults.dismiss(reboot_results(), "10.0.0.2") |> Map.keys() == ["10.0.0.1"]
  end
end
