defmodule ShellyHome.Devices do
  @moduledoc """
  Holds the in-memory inventory of Shelly devices.

  * A subnet scan (`scan/1`) discovers devices via `GET /shelly`. The subnet
    comes from the config but can be overridden per scan; the override is kept
    until the application restarts.
  * Known devices are re-polled every `refresh_interval` ms and on demand.
  * Every change is broadcast on the `"devices"` PubSub topic as
    `{:devices, snapshot}`.
  """

  use GenServer
  require Logger

  alias ShellyHome.{Preferences, Scanner}
  alias ShellyHome.Shelly.{Client, Device}

  @subnet_pref "subnet"

  @topic "devices"
  @refresh_concurrency 16

  defstruct devices: %{},
            subnet: nil,
            default_subnet: nil,
            scanning?: false,
            refreshing?: false,
            last_scan: nil,
            last_refresh: nil,
            scan_ref: nil,
            refresh_ref: nil,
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
        {:reply, {:ok, state.subnet}, start_scan(state)}

      {:ok, _input} when state.scanning? ->
        {:reply, {:error, "a scan is already running"}, state}

      {:ok, input} ->
        case Scanner.normalize(input) do
          {:ok, subnet} when subnet == state.subnet ->
            {:reply, {:ok, subnet}, start_scan(state)}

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
    {:noreply, start_refresh(state, :all)}
  end

  # scan finished
  def handle_info({ref, {:scan_result, devices}}, %{scan_ref: ref} = state) do
    Process.demonitor(ref, [:flush])

    found = Map.new(devices, &{&1.ip, &1})

    # keep devices that vanished, but flag them offline
    stale =
      state.devices
      |> Map.drop(Map.keys(found))
      |> Map.new(fn {ip, d} -> {ip, Device.mark_offline(d, "not found in last scan")} end)

    state = %{
      state
      | devices: Map.merge(stale, found),
        scanning?: false,
        scan_ref: nil,
        last_scan: DateTime.utc_now(),
        last_refresh: DateTime.utc_now()
    }

    Logger.info("scan finished: #{map_size(found)} device(s)")
    {:noreply, broadcast(state)}
  end

  # refresh finished
  def handle_info({ref, {:refresh_result, devices}}, %{refresh_ref: ref} = state) do
    Process.demonitor(ref, [:flush])

    updated =
      devices
      |> Enum.filter(&Map.has_key?(state.devices, &1.ip))
      |> Map.new(&{&1.ip, &1})

    state = %{
      state
      | devices: Map.merge(state.devices, updated),
        refreshing?: false,
        refresh_ref: nil,
        last_refresh: DateTime.utc_now()
    }

    {:noreply, broadcast(state)}
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, state) do
    cond do
      ref == state.scan_ref ->
        Logger.error("scan crashed: #{inspect(reason)}")
        {:noreply, broadcast(%{state | scanning?: false, scan_ref: nil})}

      ref == state.refresh_ref ->
        Logger.error("refresh crashed: #{inspect(reason)}")
        {:noreply, broadcast(%{state | refreshing?: false, refresh_ref: nil})}

      true ->
        {:noreply, state}
    end
  end

  def handle_info(_msg, state), do: {:noreply, state}

  # -- internals --------------------------------------------------------------

  defp start_scan(%{scanning?: true} = state), do: state

  defp start_scan(state) do
    config = state.config
    subnet = state.subnet
    scanner = Keyword.get(config, :scanner, Scanner)
    scan_timeout = Keyword.get(config, :scan_timeout, 2_500)

    task =
      Task.Supervisor.async_nolink(ShellyHome.TaskSupervisor, fn ->
        devices =
          subnet
          |> scanner.scan(timeout: scan_timeout)
          |> Enum.map(fn {ip, info} -> Device.from_info(ip, info) end)
          |> load_all()

        {:scan_result, devices}
      end)

    Logger.info("scanning #{subnet} for Shelly devices")
    broadcast(%{state | scanning?: true, scan_ref: task.ref})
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
      task =
        Task.Supervisor.async_nolink(ShellyHome.TaskSupervisor, fn ->
          {:refresh_result, load_all(targets)}
        end)

      broadcast(%{state | refreshing?: true, refresh_ref: task.ref})
    end
  end

  defp load_all(devices) do
    devices
    |> Task.async_stream(&load_details/1,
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
      last_refresh: state.last_refresh
    }
  end

  defp broadcast(state) do
    Phoenix.PubSub.broadcast(ShellyHome.PubSub, @topic, {:devices, build_snapshot(state)})
    state
  end
end
