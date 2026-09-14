defmodule ShellyHome.Shelly.Actions do
  @moduledoc """
  Batch-able actions that change a device's settings or state.

  Every action returns `{:ok, message}` or `{:error, reason}`. When a config
  change reports `restart_required`, the device is rebooted automatically.
  """

  alias ShellyHome.Shelly.{Client, Device}

  @actions [
    ble_on: "Bluetooth on",
    ble_off: "Bluetooth off",
    ap_on: "Access point on",
    ap_off: "Access point off",
    auto_update_on: "Auto-update on",
    auto_update_off: "Auto-update off",
    eco_on: "Eco mode on",
    eco_off: "Eco mode off",
    relay_on: "Relays on",
    relay_off: "Relays off",
    update_stable: "Install stable update",
    update_beta: "Install beta update",
    reboot: "Reboot"
  ]

  @doc "All actions as `{atom, label}` pairs."
  def all, do: @actions

  @doc "Human-readable label for an action."
  def label(action), do: Keyword.fetch!(@actions, action)

  @doc "Parse an action name coming from the UI. Returns `nil` for unknown names."
  def parse(name) when is_binary(name) do
    Enum.find_value(@actions, fn {atom, _} -> if Atom.to_string(atom) == name, do: atom end)
  end

  @doc "Actions that should ask for confirmation in the UI."
  def confirm?(action), do: action in [:eco_on, :eco_off, :update_stable, :update_beta, :reboot]

  @spec run(Device.t(), atom()) :: {:ok, String.t()} | {:error, String.t()}
  def run(%Device{supported?: false}, _action), do: {:error, "unsupported device (Gen1)"}

  def run(%Device{} = device, :ble_on), do: set_ble(device, true)
  def run(%Device{} = device, :ble_off), do: set_ble(device, false)
  def run(%Device{} = device, :ap_on), do: set_ap(device, true)
  def run(%Device{} = device, :ap_off), do: set_ap(device, false)
  def run(%Device{} = device, :auto_update_on), do: set_auto_update(device, true)
  def run(%Device{} = device, :auto_update_off), do: set_auto_update(device, false)
  def run(%Device{} = device, :eco_on), do: set_eco(device, true)
  def run(%Device{} = device, :eco_off), do: set_eco(device, false)
  def run(%Device{} = device, :relay_on), do: set_relays(device, true)
  def run(%Device{} = device, :relay_off), do: set_relays(device, false)
  def run(%Device{} = device, :update_stable), do: update(device, "stable")
  def run(%Device{} = device, :update_beta), do: update(device, "beta")
  def run(%Device{} = device, :reboot), do: reboot(device)

  # -- individual actions -----------------------------------------------------

  defp set_ble(%Device{ip: ip, ble_legacy?: legacy?}, on) do
    config =
      if legacy?,
        do: %{enable: on, rpc: %{enable: on}},
        else: %{rpc: %{enable: on}}

    ip
    |> Client.rpc("BLE.SetConfig", %{config: config})
    |> maybe_reboot(ip, "Bluetooth #{on_off(on)}")
  end

  defp set_ap(%Device{ip: ip}, on) do
    ip
    |> Client.rpc("WiFi.SetConfig", %{config: %{ap: %{enable: on}}})
    |> maybe_reboot(ip, "AP #{on_off(on)}")
  end

  defp set_auto_update(%Device{ip: ip, auto_update: %{enabled: true}}, true) do
    _ = ip
    {:ok, "auto-update already on"}
  end

  defp set_auto_update(%Device{ip: ip}, true) do
    params = %{
      enable: true,
      timespec: Device.auto_update_timespec(),
      calls: [%{method: "Shelly.Update", params: %{stage: "stable"}}]
    }

    with {:ok, _} <- Client.rpc(ip, "Schedule.Create", params) do
      {:ok, "auto-update on (daily, stable)"}
    end
  end

  defp set_auto_update(%Device{ip: ip, auto_update: %{job_ids: ids}}, false) when ids != [] do
    ids
    |> Enum.reduce_while({:ok, nil}, fn id, _ ->
      case Client.rpc(ip, "Schedule.Delete", %{id: id}) do
        {:ok, _} -> {:cont, {:ok, nil}}
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, _} -> {:ok, "auto-update off"}
      error -> error
    end
  end

  defp set_auto_update(_device, false), do: {:ok, "auto-update already off"}

  defp set_eco(%Device{ip: ip}, on) do
    ip
    |> Client.rpc("Sys.SetConfig", %{config: %{device: %{eco_mode: on}}})
    |> maybe_reboot(ip, "eco mode #{on_off(on)}")
  end

  defp set_relays(%Device{ip: ip} = device, on) do
    case Device.switchable_outputs(device) do
      [] ->
        {:error, "no switchable outputs"}

      outputs ->
        outputs
        |> Enum.reduce_while({:ok, 0}, fn output, {:ok, n} ->
          method = if output.type == "light", do: "Light.Set", else: "Switch.Set"

          case Client.rpc(ip, method, %{id: output.id, on: on}) do
            {:ok, _} -> {:cont, {:ok, n + 1}}
            {:error, reason} -> {:halt, {:error, "#{output.key}: #{reason}"}}
          end
        end)
        |> case do
          {:ok, n} -> {:ok, "#{n} output(s) #{on_off(on)}"}
          error -> error
        end
    end
  end

  defp update(%Device{ip: ip, updates: updates}, stage) do
    case Map.get(updates, String.to_existing_atom(stage)) do
      nil ->
        {:error, "no #{stage} update available"}

      version ->
        with {:ok, _} <- Client.rpc(ip, "Shelly.Update", %{stage: stage}, timeout: 15_000) do
          {:ok, "updating to #{stage} #{version}"}
        end
    end
  end

  defp reboot(%Device{ip: ip}) do
    with {:ok, _} <- Client.rpc(ip, "Shelly.Reboot") do
      {:ok, "rebooting"}
    end
  end

  # -- helpers ----------------------------------------------------------------

  defp maybe_reboot({:ok, %{"restart_required" => true}}, ip, message) do
    case Client.rpc(ip, "Shelly.Reboot") do
      {:ok, _} -> {:ok, message <> " (rebooting)"}
      {:error, reason} -> {:error, "#{message}, but reboot failed: #{reason}"}
    end
  end

  defp maybe_reboot({:ok, _}, _ip, message), do: {:ok, message}
  defp maybe_reboot({:error, _} = error, _ip, _message), do: error

  defp on_off(true), do: "on"
  defp on_off(false), do: "off"
end
