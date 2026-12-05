defmodule ShellyHome.Devices do
  @moduledoc """
  Holds the in-memory inventory of Shelly devices.

  * A subnet scan (`scan/1`) discovers devices via `GET /shelly`. The subnet
    comes from the config but can be overridden per scan; the override is kept
    until the application restarts.
  * Known devices are re-polled every `refresh_interval` ms and on demand.
  * Every change is broadcast on the `"devices"` PubSub topic as
    `{:devices, snapshot}`.
  * Devices that stop answering stay listed as offline. A manual scan (one
    requested through `scan/2`) forgets those it doesn't find once they have
    been silent for `forget_after_ms` (default 24 h); the automatic startup
    scan never does, and neither does a scan that finds nothing at all.
  * The snapshot carries a `network` status: `:ok` while at least one device
    answers, `:unreachable` when none does (with the most common error in
    `network_error`), `:unknown` before anything is known. Devices going
    offline or coming back, firmware changes and network status changes are
    logged.
  """

  use GenServer
  require Logger

  alias ShellyHome.{Preferences, Scanner}
  alias ShellyHome.Shelly.{Client, Device}

  @subnet_pref "subnet"

  @topic "devices"
  @refresh_concurrency 16

  # A scan of at least this many hosts that finds nothing faster than
  # `unreachable_scan_ms` cannot have waited for a single timeout: every
  # connection failed on the spot. On macOS that is what a missing "Local
  # Network" permission looks like.
  @min_hosts_for_fast_scan_check 14
  @fast_scan_error "every connection failed immediately"

  # above this many devices changing at once, log one summary line instead
  @max_individual_change_logs 5

  @default_forget_after_ms 24 * 60 * 60 * 1000

  defstruct devices: %{},
            subnet: nil,
            default_subnet: nil,
            scanning?: false,
            refreshing?: false,
            last_scan: nil,
            last_refresh: nil,
            scan_ref: nil,
            refresh_ref: nil,
            scan_started: nil,
            scan_quiet: false,
            scan_prune: false,
            network: :unknown,
            network_error: nil,
            config: []

  # -- public API -------------------------------------------------------------

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  def subscribe, do: Phoenix.PubSub.subscribe(ShellyHome.PubSub, @topic)

  @doc "Current state: device list (sorted) plus scan/refresh metadata."
  def snapshot(server \\ __MODULE__), do: GenServer.call(server, :snapshot)

  @doc """
  Start a full subnet scan (no-op while one is running).

  Pass `subnet: "192.168.2.x"` to scan a different subnet. The new subnet is
  kept for later scans until the application restarts, and previously known
  devices are dropped. Returns the (normalized) subnet being scanned.

  This is the manual scan: it also forgets devices it doesn't find that have
  been offline for longer than `forget_after_ms` (see `forgettable?/3`).
  """
  @spec scan(GenServer.server(), keyword()) :: {:ok, String.t()} | {:error, String.t()}
  def scan(server \\ __MODULE__, opts) when is_list(opts) do
    GenServer.call(server, {:scan, opts}, 15_000)
  end

  @doc "Start a scan of the current subnet."
  @spec scan() :: {:ok, String.t()} | {:error, String.t()}
  def scan, do: scan(__MODULE__, [])

  @doc "Re-poll all known devices, or only the given IPs."
  def refresh(server \\ __MODULE__, ips \\ :all), do: GenServer.cast(server, {:refresh, ips})

  @doc "Look up a single device by IP."
  def get(server \\ __MODULE__, ip), do: GenServer.call(server, {:get, ip})

  @doc """
  Whether the next manual scan would forget `device` if it doesn't find it:
  the device is offline and was last seen at least `forget_after_ms` ago.
  `:infinity` never forgets.
  """
  @spec forgettable?(Device.t(), non_neg_integer() | :infinity, DateTime.t()) :: boolean()
  def forgettable?(device, forget_after_ms, now \\ DateTime.utc_now())
  def forgettable?(%Device{online: true}, _forget_after_ms, _now), do: false
  def forgettable?(_device, :infinity, _now), do: false
  def forgettable?(%Device{last_seen: nil}, _forget_after_ms, _now), do: true

  def forgettable?(%Device{last_seen: seen}, forget_after_ms, now),
    do: DateTime.diff(now, seen, :millisecond) >= forget_after_ms

  # -- callbacks --------------------------------------------------------------

  @impl true
  def init(opts) do
    config = Keyword.merge(Application.get_env(:shelly_home, __MODULE__, []), opts)

    default_subnet =
      case Scanner.normalize(Keyword.fetch!(config, :subnet)) do
        {:ok, subnet} -> subnet
        {:error, reason} -> raise ArgumentError, "invalid subnet in config: #{reason}"
      end

    # a subnet chosen in the dashboard earlier wins over the config default
    subnet =
      case Preferences.get(@subnet_pref, preferences_store(config)) do
        nil ->
          default_subnet

        saved ->
          case Scanner.normalize(saved) do
            {:ok, subnet} ->
              subnet

            {:error, reason} ->
              Logger.warning("ignoring saved subnet #{inspect(saved)}: #{reason}")
              default_subnet
          end
      end

    if Keyword.get(config, :auto_scan, true), do: send(self(), :scan)
    schedule_tick(config)

    {:ok, %__MODULE__{config: config, subnet: subnet, default_subnet: default_subnet}}
  end

  @impl true
  def handle_call(:snapshot, _from, state), do: {:reply, build_snapshot(state), state}

  def handle_call({:get, ip}, _from, state), do: {:reply, Map.get(state.devices, ip), state}

  def handle_call({:scan, opts}, _from, state) do
    case Keyword.fetch(opts, :subnet) do
      :error ->
        {:reply, {:ok, state.subnet}, start_scan(state, prune: true)}

      {:ok, _input} when state.scanning? ->
        {:reply, {:error, "a scan is already running"}, state}

      {:ok, input} ->
        case Scanner.normalize(input) do
          {:ok, subnet} when subnet == state.subnet ->
            {:reply, {:ok, subnet}, start_scan(state, prune: true)}

          {:ok, subnet} ->
            Logger.info("switching scan subnet to #{subnet}")
            remember_subnet(subnet, state)
            {:reply, {:ok, subnet}, start_scan(%{state | subnet: subnet, devices: %{}})}

          {:error, reason} ->
            {:reply, {:error, reason}, state}
        end
    end
  end

  @impl true
  def handle_cast({:refresh, ips}, state), do: {:noreply, start_refresh(state, ips)}

  @impl true
  def handle_info(:scan, state), do: {:noreply, start_scan(state)}

  def handle_info(:tick, state) do
    schedule_tick(state.config)

    state =
      if state.network == :unreachable and map_size(state.devices) == 0 do
        # nothing to poll yet and the network was blocked: keep trying to
        # discover, so granting macOS' local network permission is enough
        start_scan(state, quiet: true)
      else
        start_refresh(state, :all)
      end

    {:noreply, state}
  end

  # scan finished
  def handle_info({ref, {:scan_result, devices}}, %{scan_ref: ref} = state) do
    Process.demonitor(ref, [:flush])

    found = Map.new(devices, &{&1.ip, &1})
    duration = System.monotonic_time(:millisecond) - (state.scan_started || 0)
    missing = Map.drop(state.devices, Map.keys(found))

    # A manual scan forgets devices that have been gone for a while. Not when
    # it found nothing at all: then the network is the likelier culprit.
    {forgotten, stale} =
      if state.scan_prune and found != %{} do
        forget_after = forget_after(state.config)
        now = DateTime.utc_now()
        Map.split_with(missing, fn {_ip, d} -> forgettable?(d, forget_after, now) end)
      else
        {%{}, missing}
      end

    log_forgotten(Map.values(forgotten))

    # keep the rest, but flag them offline
    stale =
      Map.new(stale, fn {ip, d} -> {ip, Device.mark_offline(d, "not found in last scan")} end)

    merged = Map.merge(stale, found)
    log_changes(state.devices, Map.values(merged))

    Logger.log(
      if(state.scan_quiet and found == %{}, do: :debug, else: :info),
      "scan finished: #{map_size(found)} device(s) in #{duration} ms"
    )

    network =
      classify_scan(
        map_size(found),
        duration,
        length(Scanner.hosts(state.subnet)),
        Keyword.get(state.config, :unreachable_scan_ms, 1_500),
        Map.values(merged)
      )

    state =
      %{
        state
        | devices: merged,
          scanning?: false,
          scan_ref: nil,
          scan_started: nil,
          scan_prune: false,
          last_scan: DateTime.utc_now(),
          last_refresh: DateTime.utc_now()
      }
      |> put_network(network)

    {:noreply, broadcast(state)}
  end

  # refresh finished
  def handle_info({ref, {:refresh_result, devices}}, %{refresh_ref: ref} = state) do
    Process.demonitor(ref, [:flush])

    updated =
      devices
      |> Enum.filter(&Map.has_key?(state.devices, &1.ip))
      |> Map.new(&{&1.ip, &1})

    log_changes(state.devices, Map.values(updated))
    merged = Map.merge(state.devices, updated)

    state =
      %{
        state
        | devices: merged,
          refreshing?: false,
          refresh_ref: nil,
          last_refresh: DateTime.utc_now()
      }
      |> put_network(classify_poll(Map.values(merged)))

    {:noreply, broadcast(state)}
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, state) do
    cond do
      ref == state.scan_ref ->
        Logger.error("scan crashed: #{inspect(reason)}")
        {:noreply, broadcast(%{state | scanning?: false, scan_ref: nil, scan_prune: false})}

      ref == state.refresh_ref ->
        Logger.error("refresh crashed: #{inspect(reason)}")
        {:noreply, broadcast(%{state | refreshing?: false, refresh_ref: nil})}

      true ->
        {:noreply, state}
    end
  end

  def handle_info(_msg, state), do: {:noreply, state}

  # -- internals --------------------------------------------------------------

  defp start_scan(state, opts \\ [])

  # a manual scan asked for while another one runs: that one's result counts
  defp start_scan(%{scanning?: true} = state, opts),
    do: %{state | scan_prune: state.scan_prune or Keyword.get(opts, :prune, false)}

  defp start_scan(state, opts) do
    quiet = Keyword.get(opts, :quiet, false)
    config = state.config
    subnet = state.subnet
    scanner = Keyword.get(config, :scanner, Scanner)
    scan_timeout = Keyword.get(config, :scan_timeout, 2_500)
    loader = loader(config)

    task =
      Task.Supervisor.async_nolink(ShellyHome.TaskSupervisor, fn ->
        devices =
          subnet
          |> scanner.scan(timeout: scan_timeout)
          |> Enum.map(fn {ip, info} -> Device.from_info(ip, info) end)
          |> load_all(loader)

        {:scan_result, devices}
      end)

    Logger.log(if(quiet, do: :debug, else: :info), "scanning #{subnet} for Shelly devices")

    broadcast(%{
      state
      | scanning?: true,
        scan_ref: task.ref,
        scan_quiet: quiet,
        scan_prune: Keyword.get(opts, :prune, false),
        scan_started: System.monotonic_time(:millisecond)
    })
  end

  defp start_refresh(%{devices: devices} = state, _ips) when map_size(devices) == 0, do: state
  defp start_refresh(%{refreshing?: true} = state, _ips), do: state

  defp start_refresh(state, ips) do
    targets =
      case ips do
        :all -> Map.values(state.devices)
        list -> list |> Enum.map(&Map.get(state.devices, &1)) |> Enum.reject(&is_nil/1)
      end

    if targets == [] do
      state
    else
      loader = loader(state.config)

      task =
        Task.Supervisor.async_nolink(ShellyHome.TaskSupervisor, fn ->
          {:refresh_result, load_all(targets, loader)}
        end)

      broadcast(%{state | refreshing?: true, refresh_ref: task.ref})
    end
  end

  defp load_all(devices, loader) do
    devices
    |> Task.async_stream(loader,
      max_concurrency: @refresh_concurrency,
      ordered: true,
      timeout: 30_000,
      on_timeout: :kill_task
    )
    |> Enum.zip(devices)
    |> Enum.map(fn
      {{:ok, device}, _} -> device
      {{:exit, _}, device} -> Device.mark_offline(device, "timeout")
    end)
  end

  @doc false
  def load_details(%Device{ip: ip} = device) do
    with {:ok, info} <- Client.info(ip),
         device = Device.merge_info(device, info),
         {:ok, device} <- load_gen2_details(device) do
      device
    else
      {:error, reason} -> Device.mark_offline(device, reason)
    end
  end

  defp load_gen2_details(%Device{supported?: false} = device), do: {:ok, device}

  defp load_gen2_details(%Device{ip: ip} = device) do
    with {:ok, config} <- Client.rpc(ip, "Shelly.GetConfig"),
         {:ok, status} <- Client.rpc(ip, "Shelly.GetStatus"),
         {:ok, schedules} <- Client.rpc(ip, "Schedule.List") do
      {:ok, Device.apply_details(device, config, status, schedules)}
    end
  end

  # -- network status ---------------------------------------------------------

  @doc false
  # After a scan: a big subnet that "finished" without waiting for a single
  # timeout means connections are refused on the spot; otherwise judge by the
  # devices like after a poll.
  def classify_scan(found, duration_ms, hosts, threshold_ms, devices) do
    if found == 0 and hosts >= @min_hosts_for_fast_scan_check and duration_ms < threshold_ms,
      do: {:unreachable, @fast_scan_error},
      else: classify_poll(devices)
  end

  @doc false
  # After a poll: fine as long as a single device answers.
  def classify_poll([]), do: {:unknown, nil}

  def classify_poll(devices) do
    if Enum.any?(devices, & &1.online) do
      {:ok, nil}
    else
      {:unreachable, most_common_error(devices)}
    end
  end

  @doc false
  def fast_scan_error, do: @fast_scan_error

  defp most_common_error(devices) do
    devices
    |> Enum.map(& &1.error)
    |> Enum.reject(&is_nil/1)
    |> Enum.frequencies()
    |> Enum.max_by(fn {_error, count} -> count end, fn -> {nil, 0} end)
    |> elem(0)
  end

  defp put_network(state, {status, error}) do
    cond do
      status == state.network and error == state.network_error ->
        :ok

      status == :unreachable ->
        Logger.warning("no Shelly device reachable on #{state.subnet}: #{error}")

      status == :ok and state.network == :unreachable ->
        Logger.info("Shelly devices on #{state.subnet} are reachable again")

      true ->
        :ok
    end

    %{state | network: status, network_error: error}
  end

  # Log devices going offline or coming back and firmware changes. A whole
  # house going dark at once is one line, not 35.
  defp log_changes(old_devices, new_devices) do
    pairs =
      for new <- new_devices, old = Map.get(old_devices, new.ip), not is_nil(old), do: {old, new}

    went_offline = for {old, new} <- pairs, old.online and not new.online, do: new
    came_back = for {old, new} <- pairs, not old.online and new.online, do: new

    log_group(went_offline, :warning, "went offline", fn d -> d.error end)
    log_group(came_back, :info, "is back online", fn _ -> nil end)

    for {old, new} <- pairs,
        new.online,
        is_binary(old.fw_version),
        new.fw_version != old.fw_version do
      Logger.info("#{label(new)} now runs firmware #{new.fw_version} (was #{old.fw_version})")
    end

    :ok
  end

  defp log_group([], _level, _what, _detail), do: :ok

  defp log_group(devices, level, what, detail)
       when length(devices) <= @max_individual_change_logs do
    for d <- devices do
      suffix = if reason = detail.(d), do: ": #{reason}", else: ""
      Logger.log(level, "#{label(d)} #{what}#{suffix}")
    end
  end

  defp log_group(devices, level, what, detail) do
    reason = devices |> Enum.map(detail) |> Enum.reject(&is_nil/1) |> Enum.frequencies()
    suffix = if reason == %{}, do: "", else: " (#{inspect(reason)})"

    Logger.log(
      level,
      "#{length(devices)} devices #{String.replace(what, "is ", "are ")}#{suffix}"
    )
  end

  defp label(device), do: "#{Device.display_name(device)} (#{device.ip})"

  defp log_forgotten(devices) do
    for d <- devices do
      reason =
        if d.last_seen,
          do: "not seen since #{Calendar.strftime(d.last_seen, "%Y-%m-%d %H:%M UTC")}",
          else: "never answered"

      Logger.info("#{label(d)} removed from the list: #{reason}")
    end

    :ok
  end

  defp forget_after(config), do: Keyword.get(config, :forget_after_ms, @default_forget_after_ms)

  # tests swap the device I/O out
  defp loader(config), do: Keyword.get(config, :load_details, &__MODULE__.load_details/1)

  # keep the choice for the next start; the default needs no entry
  defp remember_subnet(subnet, state) do
    store = preferences_store(state.config)

    if subnet == state.default_subnet,
      do: Preferences.delete(@subnet_pref, store),
      else: Preferences.put(@subnet_pref, subnet, store)
  end

  defp preferences_store(config) do
    Keyword.get_lazy(config, :preferences_store, &Preferences.store/0)
  end

  defp schedule_tick(config) do
    case Keyword.get(config, :refresh_interval, 30_000) do
      ms when is_integer(ms) and ms > 0 -> Process.send_after(self(), :tick, ms)
      _ -> :ok
    end
  end

  defp build_snapshot(state) do
    %{
      devices: state.devices |> Map.values() |> Enum.sort_by(&Device.sort_key/1),
      subnet: state.subnet,
      default_subnet: state.default_subnet,
      scanning?: state.scanning?,
      refreshing?: state.refreshing?,
      last_scan: state.last_scan,
      last_refresh: state.last_refresh,
      network: state.network,
      network_error: state.network_error,
      forget_after_ms: forget_after(state.config)
    }
  end

  defp broadcast(state) do
    Phoenix.PubSub.broadcast(ShellyHome.PubSub, @topic, {:devices, build_snapshot(state)})
    state
  end
end
