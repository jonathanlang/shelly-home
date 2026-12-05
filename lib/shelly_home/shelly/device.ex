defmodule ShellyHome.Shelly.Device do
  @moduledoc """
  In-memory representation of a discovered Shelly device, assembled from
  `/shelly`, `Shelly.GetConfig`, `Shelly.GetStatus` and `Schedule.List`.
  """

  @type output :: %{
          key: String.t(),
          type: String.t(),
          id: non_neg_integer(),
          name: String.t() | nil,
          on: boolean() | nil,
          state: String.t() | nil
        }

  @type t :: %__MODULE__{}

  defstruct ip: nil,
            id: nil,
            mac: nil,
            name: nil,
            model: nil,
            app: nil,
            gen: nil,
            fw_version: nil,
            fw_id: nil,
            supported?: false,
            online: false,
            error: nil,
            last_seen: nil,
            # settings
            ble: nil,
            ble_legacy?: false,
            ap: nil,
            auto_update: nil,
            eco_mode: nil,
            matter: nil,
            cloud: nil,
            outputs: [],
            # status
            updates: %{stable: nil, beta: nil},
            restart_required: false,
            uptime: nil,
            rssi: nil,
            # %{size, free, min_free} in bytes; min_free is the lowest since boot
            ram: nil

  @auto_update_timespec "0 0 0 * * 0,1,2,3,4,5,6"

  @doc "The cron-like timespec the Shelly web UI uses for its auto-update job."
  def auto_update_timespec, do: @auto_update_timespec

  @doc "Build a device from a `GET /shelly` response. Works for Gen1 and Gen2+."
  @spec from_info(String.t(), map()) :: t
  def from_info(ip, %{"gen" => gen} = info) when is_integer(gen) do
    %__MODULE__{
      ip: ip,
      id: info["id"],
      mac: info["mac"],
      name: blank_to_nil(info["name"]),
      model: info["model"],
      app: info["app"],
      gen: gen,
      fw_version: info["ver"],
      fw_id: info["fw_id"],
      supported?: gen >= 2,
      online: true,
      last_seen: DateTime.utc_now()
    }
  end

  # Gen1 devices answer /shelly with {"type", "mac", "fw", ...}
  def from_info(ip, info) do
    %__MODULE__{
      ip: ip,
      id:
        info["type"] && "#{String.downcase(info["type"])}-#{String.downcase(info["mac"] || "")}",
      mac: info["mac"],
      model: info["type"],
      gen: 1,
      fw_version: info["fw"],
      fw_id: info["fw"],
      supported?: false,
      online: true,
      last_seen: DateTime.utc_now()
    }
  end

  @doc "Refresh the identity fields from a fresh `/shelly` response."
  @spec merge_info(t, map()) :: t
  def merge_info(%__MODULE__{ip: ip} = device, info) do
    fresh = from_info(ip, info)

    %{
      device
      | id: fresh.id,
        mac: fresh.mac,
        name: fresh.name || device.name,
        model: fresh.model,
        app: fresh.app,
        gen: fresh.gen,
        fw_version: fresh.fw_version,
        fw_id: fresh.fw_id,
        supported?: fresh.supported?,
        online: true,
        error: nil,
        last_seen: fresh.last_seen
    }
  end

  @doc "Fill settings and status from the Gen2+ RPC responses."
  @spec apply_details(t, map(), map(), map()) :: t
  def apply_details(%__MODULE__{} = device, config, status, schedules) do
    sys_cfg = Map.get(config, "sys", %{})
    dev_cfg = Map.get(sys_cfg, "device", %{})
    ble_cfg = Map.get(config, "ble", %{})
    sys_status = Map.get(status, "sys", %{})
    updates = Map.get(sys_status, "available_updates") || %{}

    %{
      device
      | name: blank_to_nil(dev_cfg["name"]) || device.name,
        online: true,
        error: nil,
        last_seen: DateTime.utc_now(),
        ble: ble_enabled(ble_cfg),
        ble_legacy?: Map.has_key?(ble_cfg, "enable"),
        ap: get_in(config, ["wifi", "ap", "enable"]),
        auto_update: auto_update(schedules),
        eco_mode: dev_cfg["eco_mode"],
        matter: matter(config, status),
        cloud: get_in(config, ["cloud", "enable"]),
        outputs: outputs(config, status),
        updates: %{
          stable: get_in(updates, ["stable", "version"]),
          beta: get_in(updates, ["beta", "version"])
        },
        restart_required: sys_status["restart_required"] == true,
        uptime: sys_status["uptime"],
        rssi: get_in(status, ["wifi", "rssi"]),
        ram: ram(sys_status)
    }
  end

  @doc "Mark the device unreachable, keeping the last known data."
  def mark_offline(%__MODULE__{} = device, reason) do
    %{device | online: false, error: reason}
  end

  @doc "Display name with sensible fallbacks."
  def display_name(%__MODULE__{name: name}) when is_binary(name), do: name
  def display_name(%__MODULE__{id: id}) when is_binary(id), do: id
  def display_name(%__MODULE__{ip: ip}), do: ip

  @doc "Sort key: supported devices first, then by name (case-insensitive)."
  def sort_key(%__MODULE__{} = d) do
    {if(d.supported?, do: 0, else: 1), String.downcase(display_name(d)), ip_key(d.ip)}
  end

  @doc "Sort key for dotted IPv4 strings (numeric per octet)."
  def ip_key(ip) when is_binary(ip) do
    ip |> String.split(".") |> Enum.map(&String.to_integer/1)
  rescue
    _ -> [0]
  end

  def ip_key(_), do: [0]

  @doc """
  Sort key for firmware versions such as `"2.0.1-beta2"`. Numeric parts
  compare numerically and a pre-release sorts before its final release.
  """
  def version_key(version) when is_binary(version) do
    case Regex.run(~r/^(\d+)\.(\d+)\.(\d+)(.*)$/, version) do
      [_, major, minor, patch, rest] ->
        {String.to_integer(major), String.to_integer(minor), String.to_integer(patch),
         if(rest == "", do: 1, else: 0), rest}

      nil ->
        {0, 0, 0, 0, version}
    end
  end

  def version_key(_), do: {0, 0, 0, 0, ""}

  @doc "Outputs that can be switched (switch/light components)."
  def switchable_outputs(%__MODULE__{outputs: outputs}) do
    Enum.filter(outputs, &(&1.type in ["switch", "light"]))
  end

  # Firmware < 2.0 has a global `enable`; 2.0+ only has `rpc.enable`.
  defp ble_enabled(%{"enable" => enable}) when is_boolean(enable), do: enable
  defp ble_enabled(%{"rpc" => %{"enable" => enable}}) when is_boolean(enable), do: enable
  defp ble_enabled(_), do: nil

  # The Shelly web UI implements "auto update" as a schedule job calling Shelly.Update.
  defp auto_update(%{"jobs" => jobs}) when is_list(jobs) do
    update_jobs =
      Enum.filter(jobs, fn job ->
        Enum.any?(job["calls"] || [], &(&1["method"] == "Shelly.Update"))
      end)

    enabled_jobs = Enum.filter(update_jobs, &(&1["enable"] == true))

    stage =
      enabled_jobs
      |> Enum.flat_map(& &1["calls"])
      |> Enum.find_value(fn call -> get_in(call, ["params", "stage"]) end)

    %{
      enabled: enabled_jobs != [],
      stage: stage,
      job_ids: Enum.map(update_jobs, & &1["id"])
    }
  end

  defp auto_update(_), do: nil

  defp ram(%{"ram_size" => size, "ram_free" => free} = sys)
       when is_integer(size) and is_integer(free) do
    min_free = if is_integer(sys["ram_min_free"]), do: sys["ram_min_free"]
    %{size: size, free: free, min_free: min_free}
  end

  defp ram(_), do: nil

  defp matter(config, status) do
    case Map.get(config, "matter") do
      %{"enable" => enabled} ->
        %{
          enabled: enabled,
          fabrics: get_in(status, ["matter", "num_fabrics"]),
          commissionable: get_in(status, ["matter", "commissionable"])
        }

      _ ->
        nil
    end
  end

  defp outputs(config, status) do
    status
    |> Enum.filter(fn {key, _} -> String.starts_with?(key, ["switch:", "light:", "cover:"]) end)
    |> Enum.map(fn {key, comp_status} ->
      [type, id] = String.split(key, ":")

      %{
        key: key,
        type: type,
        id: String.to_integer(id),
        name: blank_to_nil(get_in(config, [key, "name"])),
        on: comp_status["output"],
        state: comp_status["state"]
      }
    end)
    |> Enum.sort_by(&{&1.type, &1.id})
  end

  defp blank_to_nil(nil), do: nil
  defp blank_to_nil(str) when is_binary(str), do: if(String.trim(str) == "", do: nil, else: str)
  defp blank_to_nil(_), do: nil
end
