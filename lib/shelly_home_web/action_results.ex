defmodule ShellyHomeWeb.ActionResults do
  @moduledoc """
  Per-device outcome of the last batch action, shown under the device name.

  Successful outcomes disappear on their own once the device has confirmed the
  action:

    * for firmware updates, once the device is online and reports the version
      it was asked to install;
    * for everything else, once a later poll shows the device online again.
      A short settle window makes sure a device that is about to reboot is not
      considered done just because it answered the poll right after the action.

  Errors stay until they are dismissed or the next batch action replaces them.
  """

  alias ShellyHome.Shelly.Device

  @settle_seconds 10

  @type condition :: :back_online | {:fw_version, String.t()}
  @type entry :: %{
          status: :ok | :error,
          message: String.t(),
          at: DateTime.t(),
          until: condition
        }
  @type t :: %{optional(String.t()) => entry}

  @doc "Seconds a device must have been polled after the action before an ok result is cleared."
  def settle_seconds, do: @settle_seconds

  @spec new() :: t
  def new, do: %{}

  @doc """
  Turn the raw `%{ip => {:ok | :error, message}}` batch outcome into result
  entries. `targets` are the devices as they were when the action ran; for
  update actions they tell which firmware version has to show up.
  """
  @spec record(atom(), %{String.t() => {:ok | :error, String.t()}}, [Device.t()], DateTime.t()) ::
          t
  def record(action, outcomes, targets, now \\ DateTime.utc_now()) do
    by_ip = Map.new(targets, &{&1.ip, &1})

    Map.new(outcomes, fn {ip, {status, message}} ->
      {ip, %{status: status, message: message, at: now, until: condition(action, by_ip[ip])}}
    end)
  end

  @spec dismiss(t, String.t()) :: t
  def dismiss(results, ip), do: Map.delete(results, ip)

  @doc "Counts `{ok, failed}`."
  @spec summary(t) :: {non_neg_integer(), non_neg_integer()}
  def summary(results) do
    ok = Enum.count(results, fn {_ip, entry} -> entry.status == :ok end)
    {ok, map_size(results) - ok}
  end

  @doc "Is this an ok result that still waits for the device to confirm it?"
  @spec pending?(entry) :: boolean()
  def pending?(%{status: :ok, until: {:fw_version, _}}), do: true
  def pending?(_entry), do: false

  @doc """
  Drop every ok result its device has confirmed, and every result for a device
  that is no longer listed.
  """
  @spec prune(t, [Device.t()]) :: t
  def prune(results, _devices) when map_size(results) == 0, do: results

  def prune(results, devices) do
    by_ip = Map.new(devices, &{&1.ip, &1})
    Map.reject(results, fn {ip, entry} -> settled?(entry, Map.get(by_ip, ip)) end)
  end

  defp condition(:update_stable, %Device{updates: %{stable: version}}) when is_binary(version),
    do: {:fw_version, version}

  defp condition(:update_beta, %Device{updates: %{beta: version}}) when is_binary(version),
    do: {:fw_version, version}

  defp condition(_action, _device), do: :back_online

  defp settled?(_entry, nil), do: true

  # an update counts as done only when the new version is actually running
  defp settled?(%{status: :ok, until: {:fw_version, version}}, %Device{} = device) do
    device.online and device.fw_version == version
  end

  defp settled?(%{status: :ok, until: :back_online, at: at}, %Device{
         online: true,
         last_seen: %DateTime{} = seen
       }) do
    DateTime.diff(seen, at, :second) >= @settle_seconds
  end

  defp settled?(_entry, _device), do: false
end
