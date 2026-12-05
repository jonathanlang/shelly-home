defmodule ShellyHomeWeb.DashboardLive do
  use ShellyHomeWeb, :live_view
  require Logger

  alias ShellyHome.Devices
  alias ShellyHome.Shelly.{Actions, Device}
  alias ShellyHomeWeb.ActionResults

  @refresh_after_action_ms 2_000
  @groups ~w(all online updates restart)
  @sort_columns ~w(name ip firmware outputs ble ap auto_update eco matter signal)a

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Devices.subscribe()

    socket =
      socket
      |> assign(:page_title, "Dashboard")
      |> assign(:filter, "")
      |> assign(:sort, {:name, :asc})
      |> assign(:selected, MapSet.new())
      |> assign(:results, ActionResults.new())
      |> assign(:running, nil)
      |> assign(:subnet_input, nil)
      |> assign(:subnet_error, nil)
      |> apply_snapshot(Devices.snapshot())

    {:ok, socket}
  end

  # -- PubSub -----------------------------------------------------------------

  @impl true
  def handle_info({:devices, snapshot}, socket) do
    {:noreply, apply_snapshot(socket, snapshot)}
  end

  def handle_info({:refresh_after_action, ips}, socket) do
    Devices.refresh(Devices, ips)
    {:noreply, socket}
  end

  # -- events -----------------------------------------------------------------

  @impl true
  def handle_event("scan", %{"subnet" => input}, socket) do
    case Devices.scan(subnet: input) do
      {:ok, subnet} ->
        {:noreply, socket |> assign(:subnet_input, subnet) |> assign(:subnet_error, nil)}

      {:error, reason} ->
        {:noreply, assign(socket, :subnet_error, reason)}
    end
  end

  def handle_event("scan", _params, socket) do
    Devices.scan()
    {:noreply, socket}
  end

  def handle_event("subnet_changed", %{"subnet" => input}, socket) do
    {:noreply, socket |> assign(:subnet_input, input) |> assign(:subnet_error, nil)}
  end

  def handle_event("reset_subnet", _params, socket) do
    {:noreply,
     socket
     |> assign(:subnet_input, socket.assigns.default_subnet)
     |> assign(:subnet_error, nil)}
  end

  def handle_event("refresh", _params, socket) do
    Devices.refresh()
    {:noreply, socket}
  end

  def handle_event("filter", %{"filter" => filter}, socket) do
    {:noreply, socket |> assign(:filter, filter) |> assign_visible()}
  end

  # clicking the active column flips the direction, any other column starts ascending
  def handle_event("sort", %{"by" => by}, socket) do
    case Enum.find(@sort_columns, &(Atom.to_string(&1) == by)) do
      nil ->
        {:noreply, socket}

      col ->
        sort =
          case socket.assigns.sort do
            {^col, :asc} -> {col, :desc}
            _ -> {col, :asc}
          end

        {:noreply, socket |> assign(:sort, sort) |> assign_visible()}
    end
  end

  def handle_event("toggle", %{"ip" => ip}, socket) do
    selected =
      if MapSet.member?(socket.assigns.selected, ip),
        do: MapSet.delete(socket.assigns.selected, ip),
        else: MapSet.put(socket.assigns.selected, ip)

    {:noreply, assign(socket, :selected, selected)}
  end

  def handle_event("toggle_all", _params, socket) do
    visible_ips =
      socket.assigns.visible
      |> Enum.filter(& &1.supported?)
      |> MapSet.new(& &1.ip)

    selected =
      if MapSet.subset?(visible_ips, socket.assigns.selected),
        do: MapSet.difference(socket.assigns.selected, visible_ips),
        else: MapSet.union(socket.assigns.selected, visible_ips)

    {:noreply, assign(socket, :selected, selected)}
  end

  def handle_event("clear_selection", _params, socket) do
    {:noreply, assign(socket, :selected, MapSet.new())}
  end

  def handle_event("dismiss_result", %{"ip" => ip}, socket) do
    {:noreply, assign(socket, :results, ActionResults.dismiss(socket.assigns.results, ip))}
  end

  # A stat card selects exactly the devices it counts (Gen1 excluded, since it
  # cannot be acted on). Clicking the card again clears that selection.
  def handle_event("select_group", %{"group" => group}, socket) when group in @groups do
    ips = group_ips(socket.assigns.devices, group)

    selected =
      if MapSet.size(ips) > 0 and MapSet.equal?(ips, socket.assigns.selected),
        do: MapSet.new(),
        else: ips

    {:noreply,
     socket
     |> assign(:selected, selected)
     # make sure every selected row is visible
     |> assign(:filter, "")
     |> assign_visible()}
  end

  def handle_event("run", %{"action" => name}, socket) do
    case {Actions.parse(name), socket.assigns.running} do
      {nil, _} ->
        {:noreply, put_flash(socket, :error, "Unknown action")}

      {_action, running} when not is_nil(running) ->
        {:noreply, put_flash(socket, :error, "Another action is still running")}

      {action, nil} ->
        targets =
          socket.assigns.devices
          |> Enum.filter(&MapSet.member?(socket.assigns.selected, &1.ip))

        if targets == [] do
          {:noreply, put_flash(socket, :error, "No devices selected")}
        else
          socket =
            socket
            |> assign(:running, action)
            |> assign(:results, ActionResults.new())
            |> clear_flash()
            |> start_async(:batch, fn -> run_batch(targets, action) end)

          {:noreply, socket}
        end
    end
  end

  # -- async batch ------------------------------------------------------------

  @impl true
  def handle_async(:batch, {:ok, {action, targets, outcomes}}, socket) do
    results = ActionResults.record(action, outcomes, targets)
    {ok, failed} = ActionResults.summary(results)
    label = Actions.label(action)

    summary =
      case failed do
        0 -> "#{label}: #{ok} device(s) done"
        n -> "#{label}: #{ok} done, #{n} failed"
      end

    log_batch(summary, targets, outcomes)

    Process.send_after(
      self(),
      {:refresh_after_action, Map.keys(results)},
      @refresh_after_action_ms
    )

    socket =
      socket
      |> assign(:running, nil)
      |> assign(:results, results)
      |> put_flash(if(failed == 0, do: :info, else: :error), summary)

    {:noreply, socket}
  end

  def handle_async(:batch, {:exit, reason}, socket) do
    socket =
      socket
      |> assign(:running, nil)
      |> put_flash(:error, "Batch action crashed: #{inspect(reason)}")

    {:noreply, socket}
  end

  # the log file is the only trace once the page is closed
  defp log_batch(summary, targets, outcomes) do
    names = Map.new(targets, &{&1.ip, Device.display_name(&1)})
    Logger.info("batch #{summary}")

    for {ip, {:error, reason}} <- outcomes do
      Logger.warning("  #{names[ip] || ip} (#{ip}) failed: #{reason}")
    end

    :ok
  end

  defp run_batch(targets, action) do
    results =
      targets
      |> Task.async_stream(fn device -> {device.ip, Actions.run(device, action)} end,
        max_concurrency: 8,
        ordered: false,
        timeout: 60_000,
        on_timeout: :kill_task
      )
      |> Enum.zip(targets)
      |> Map.new(fn
        {{:ok, {ip, result}}, _} -> {ip, result}
        {{:exit, _}, device} -> {device.ip, {:error, "timeout"}}
      end)

    {action, targets, results}
  end

  # -- assigns helpers --------------------------------------------------------

  defp apply_snapshot(socket, snapshot) do
    known = MapSet.new(snapshot.devices, & &1.ip)

    # follow the server-side subnet unless it is unchanged (keeps the user's typing)
    subnet_input =
      if snapshot.subnet == socket.assigns[:subnet],
        do: socket.assigns.subnet_input,
        else: snapshot.subnet

    socket
    |> assign(:devices, snapshot.devices)
    # a fresh poll clears finished results (see ActionResults)
    |> assign(:results, ActionResults.prune(socket.assigns.results, snapshot.devices))
    |> assign(:subnet, snapshot.subnet)
    |> assign(:default_subnet, snapshot.default_subnet)
    |> assign(:subnet_input, subnet_input)
    |> assign(:scanning?, snapshot.scanning?)
    |> assign(:refreshing?, snapshot.refreshing?)
    |> assign(:last_scan, snapshot.last_scan)
    |> assign(:last_refresh, snapshot.last_refresh)
    |> assign(:network, Map.get(snapshot, :network, :unknown))
    |> assign(:network_error, Map.get(snapshot, :network_error))
    |> assign(:forget_after_ms, Map.get(snapshot, :forget_after_ms, :infinity))
    |> assign(:selected, MapSet.intersection(socket.assigns.selected, known))
    |> assign_visible()
    |> assign_stats()
  end

  defp assign_visible(socket) do
    filter = socket.assigns.filter |> String.trim() |> String.downcase()

    visible =
      if filter == "" do
        socket.assigns.devices
      else
        Enum.filter(socket.assigns.devices, fn d ->
          [Device.display_name(d), d.ip, d.model, d.app, d.id, d.fw_version]
          |> Enum.reject(&is_nil/1)
          |> Enum.any?(&String.contains?(String.downcase(&1), filter))
        end)
      end

    assign(socket, :visible, sort_devices(visible, socket.assigns.sort))
  end

  defp sort_devices(devices, {col, dir}) do
    Enum.sort_by(devices, &{sort_value(&1, col), Device.sort_key(&1)}, dir)
  end

  defp sort_value(d, :name), do: Device.sort_key(d)
  defp sort_value(d, :ip), do: Device.ip_key(d.ip)
  defp sort_value(d, :firmware), do: Device.version_key(d.fw_version)
  defp sort_value(d, :outputs), do: Enum.count(d.outputs, &(&1.on == true))
  defp sort_value(d, :ble), do: flag_rank(d.ble)
  defp sort_value(d, :ap), do: flag_rank(d.ap)
  defp sort_value(d, :auto_update), do: flag_rank(d.auto_update && d.auto_update.enabled)
  defp sort_value(d, :eco), do: flag_rank(d.eco_mode)
  defp sort_value(d, :matter), do: flag_rank(d.matter && d.matter.enabled)
  defp sort_value(d, :signal), do: d.rssi || -1000

  # unknown < off < on, so an ascending sort ends with the devices that have it on
  defp flag_rank(true), do: 2
  defp flag_rank(false), do: 1
  defp flag_rank(_), do: 0

  defp assign_stats(socket) do
    devices = socket.assigns.devices

    assign(socket, :stats, %{
      total: length(devices),
      online: Enum.count(devices, & &1.online),
      # a card counts exactly what clicking it selects: reachable Gen2+ devices
      # (what an offline device reported last is stale)
      updates: MapSet.size(group_ips(devices, "updates")),
      restart: MapSet.size(group_ips(devices, "restart"))
    })
  end

  # -- template ---------------------------------------------------------------

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <div class="space-y-6">
        <%!-- page header --%>
        <div class="flex flex-wrap items-end justify-between gap-4">
          <div class="space-y-1">
            <div class="flex items-center gap-3">
              <h1 class="text-3xl font-semibold tracking-tight">Devices</h1>
              <span class="inline-flex items-center gap-2 rounded-full border border-base-content/10 bg-base-100/60 px-2.5 py-1 text-xs text-base-content/70">
                <span class={[
                  "relative inline-flex size-2 rounded-full",
                  cond do
                    @scanning? or @refreshing? -> "bg-primary text-primary live-dot"
                    @stats.online > 0 -> "bg-success text-success live-dot"
                    true -> "bg-base-content/30"
                  end
                ]} />
                <%= cond do %>
                  <% @scanning? -> %>
                    scanning subnet
                  <% @refreshing? -> %>
                    refreshing
                  <% @last_refresh -> %>
                    live · updated <.local_time id="last-refresh" at={@last_refresh} />
                  <% true -> %>
                    idle
                <% end %>
              </span>
            </div>
            <p class="text-sm text-base-content/60">
              Every Shelly on your local network, with the settings you actually care about.
            </p>
          </div>
          <div class="flex flex-wrap items-start gap-2">
            <button
              id="btn-refresh"
              type="button"
              class="btn btn-sm btn-ghost gap-1.5 rounded-full"
              phx-click="refresh"
              disabled={@refreshing? or @scanning?}
            >
              <.icon
                name="hero-arrow-path"
                class={["size-4", @refreshing? && "motion-safe:animate-spin"]}
              /> Refresh
            </button>

            <form
              id="scan-form"
              phx-submit="scan"
              phx-change="subnet_changed"
              class="flex flex-wrap items-start gap-2"
            >
              <div class="flex flex-col">
                <label
                  class={[
                    "input input-sm flex w-52 items-center gap-2 rounded-full bg-base-100/70 transition-colors",
                    @subnet_error && "input-error",
                    !@subnet_error && @subnet_input != @default_subnet && "border-primary/50"
                  ]}
                  title="Subnet to scan, e.g. 192.168.2.0/24 or 192.168.2.x. Changes last until the app restarts."
                >
                  <.icon name="hero-globe-alt" class="size-4 shrink-0 opacity-50" />
                  <input
                    id="subnet"
                    type="text"
                    name="subnet"
                    value={@subnet_input}
                    placeholder={@default_subnet}
                    class="grow font-mono text-xs"
                    spellcheck="false"
                    autocomplete="off"
                    phx-debounce="200"
                    disabled={@scanning?}
                  />
                  <button
                    :if={@subnet_input != @default_subnet}
                    id="btn-reset-subnet"
                    type="button"
                    class="shrink-0 opacity-50 transition-opacity hover:opacity-100"
                    phx-click="reset_subnet"
                    title={"Reset to default (#{@default_subnet})"}
                  >
                    <.icon name="hero-x-circle-solid" class="size-4" />
                  </button>
                </label>
                <p :if={@subnet_error} class="mt-1 pl-3 text-[11px] text-error">{@subnet_error}</p>
              </div>
              <button
                id="btn-scan"
                type="submit"
                class="btn btn-sm btn-primary gap-1.5 rounded-full shadow-md shadow-primary/25"
                disabled={@scanning?}
              >
                <span :if={@scanning?} class="loading loading-spinner loading-xs" />
                <.icon :if={!@scanning?} name="hero-magnifying-glass" class="size-4" />
                {if @scanning?, do: "Scanning…", else: "Scan network"}
              </button>
            </form>
          </div>
        </div>

        <.network_banner
          :if={@network == :unreachable}
          subnet={@subnet}
          error={@network_error}
          stale?={@devices != []}
        />

        <%!-- stats: each card selects the devices it counts --%>
        <div class="grid grid-cols-2 gap-3 lg:grid-cols-4">
          <.stat
            id="stat-all"
            label="Discovered"
            value={@stats.total}
            icon="hero-cpu-chip"
            caption="devices on the subnet"
            group="all"
            active={group_active?(@devices, @selected, "all")}
          />
          <.stat
            id="stat-online"
            label="Online"
            value={@stats.online}
            icon="hero-signal"
            tone={:success}
            caption={"of #{@stats.total} reachable"}
            group="online"
            active={group_active?(@devices, @selected, "online")}
          />
          <.stat
            id="stat-updates"
            label="Updates"
            value={@stats.updates}
            icon="hero-arrow-down-tray"
            tone={:warning}
            caption="stable firmware available"
            group="updates"
            active={group_active?(@devices, @selected, "updates")}
          />
          <.stat
            id="stat-restart"
            label="Restart pending"
            value={@stats.restart}
            icon="hero-power"
            tone={:info}
            caption="config change not yet applied"
            group="restart"
            active={group_active?(@devices, @selected, "restart")}
          />
        </div>

        <%!-- table card --%>
        <div class="surface overflow-hidden rounded-2xl">
          <div class="flex flex-wrap items-center justify-between gap-3 border-b border-base-content/5 px-4 py-3">
            <form id="filter-form" phx-change="filter" phx-submit="filter" class="w-full sm:w-80">
              <label class="input input-sm flex w-full items-center gap-2 rounded-full bg-base-200/60">
                <.icon name="hero-magnifying-glass" class="size-4 opacity-50" />
                <input
                  id="filter"
                  type="text"
                  name="filter"
                  value={@filter}
                  placeholder="Filter by name, IP, model…"
                  phx-debounce="150"
                  class="grow"
                  autocomplete="off"
                />
                <kbd :if={@filter != ""} class="kbd kbd-xs opacity-60">{length(@visible)}</kbd>
              </label>
            </form>
            <p class="text-xs text-base-content/50">
              {length(@visible)} shown · subnet <span class="font-mono">{@subnet}</span>
              · auto-refresh every 30 s · click a row to select, a header to sort
            </p>
          </div>

          <div class="overflow-x-auto">
            <table id="devices" class="table w-full">
              <thead>
                <tr class="text-[11px] uppercase tracking-wider text-base-content/50">
                  <th class="w-10 pl-4">
                    <input
                      id="select-all"
                      type="checkbox"
                      class="checkbox checkbox-primary checkbox-sm"
                      phx-click="toggle_all"
                      checked={all_visible_selected?(@visible, @selected)}
                    />
                  </th>
                  <.sort_th col={:name} sort={@sort}>Device</.sort_th>
                  <.sort_th col={:ip} sort={@sort}>IP</.sort_th>
                  <.sort_th col={:firmware} sort={@sort}>Firmware</.sort_th>
                  <.sort_th col={:outputs} sort={@sort}>Outputs</.sort_th>
                  <.sort_th col={:ble} sort={@sort} align={:center}>Bluetooth</.sort_th>
                  <.sort_th col={:ap} sort={@sort} align={:center}>AP</.sort_th>
                  <.sort_th col={:auto_update} sort={@sort} align={:center}>Auto-update</.sort_th>
                  <.sort_th col={:eco} sort={@sort} align={:center}>Eco</.sort_th>
                  <.sort_th col={:matter} sort={@sort} align={:center}>Matter</.sort_th>
                  <.sort_th col={:signal} sort={@sort} class="pr-4">Status</.sort_th>
                </tr>
              </thead>
              <tbody>
                <tr :if={@visible == []}>
                  <td colspan="11" class="py-16">
                    <div class="flex flex-col items-center gap-3 text-center text-base-content/60">
                      <%= cond do %>
                        <% @scanning? -> %>
                          <span class="loading loading-ring loading-lg text-primary" />
                          <p class="text-sm">
                            Probing <span class="font-mono">{@subnet}</span> for Shelly devices…
                          </p>
                        <% @devices == [] -> %>
                          <.icon name="hero-cpu-chip" class="size-10 opacity-30" />
                          <p class="text-sm">
                            No devices found on <span class="font-mono">{@subnet}</span>. Adjust the
                            subnet above or start a scan.
                          </p>
                        <% true -> %>
                          <.icon name="hero-funnel" class="size-10 opacity-30" />
                          <p class="text-sm">Nothing matches “{@filter}”.</p>
                      <% end %>
                    </div>
                  </td>
                </tr>
                <tr
                  :for={device <- @visible}
                  id={"device-#{dom_ip(device.ip)}"}
                  phx-click={device.supported? && "toggle"}
                  phx-value-ip={device.ip}
                  class={[
                    "rise group border-b border-base-content/5 transition-colors last:border-0",
                    device.supported? && "cursor-pointer hover:bg-base-content/[0.03]",
                    MapSet.member?(@selected, device.ip) && "is-selected bg-primary/[0.06]",
                    !device.online && "opacity-45"
                  ]}
                >
                  <td class="pl-4">
                    <%!-- no own phx-click: the click bubbles to the row, which toggles selection --%>
                    <input
                      type="checkbox"
                      class="checkbox checkbox-primary checkbox-sm"
                      checked={MapSet.member?(@selected, device.ip)}
                      disabled={!device.supported?}
                    />
                  </td>
                  <td class="min-w-56">
                    <div class="flex flex-wrap items-center gap-x-2 gap-y-1">
                      <span class="font-medium tracking-tight">{Device.display_name(device)}</span>
                      <.chip
                        :if={!device.online}
                        tone={:ghost}
                        title={offline_title(device, @forget_after_ms)}
                      >
                        offline
                      </.chip>
                      <.chip :if={!device.supported?} tone={:ghost}>Gen1 · read-only</.chip>
                      <.chip :if={device.restart_required} tone={:info}>restart pending</.chip>
                    </div>
                    <div class="mt-0.5 flex items-center gap-1.5 text-[11px] text-base-content/50">
                      <span class="font-medium text-base-content/60">{device.app || device.model}</span>
                      <span>·</span>
                      <span class="font-mono">{device.id}</span>
                    </div>
                    <.result result={@results[device.ip]} ip={device.ip} />
                  </td>
                  <td>
                    <a
                      href={"http://#{device.ip}"}
                      target="_blank"
                      rel="noopener"
                      onclick="event.stopPropagation()"
                      class="inline-flex items-center gap-1 font-mono text-xs text-base-content/80 hover:text-primary"
                    >
                      {device.ip}
                      <.icon
                        name="hero-arrow-top-right-on-square"
                        class="size-3 opacity-0 transition-opacity group-hover:opacity-60"
                      />
                    </a>
                  </td>
                  <td>
                    <div class="font-mono text-xs">{device.fw_version || "—"}</div>
                    <div
                      :if={device.updates.stable || device.updates.beta}
                      class="mt-1 flex flex-wrap gap-1"
                    >
                      <.chip :if={device.updates.stable} tone={:warning}>
                        <.icon name="hero-arrow-up-circle" class="size-3" /> {device.updates.stable}
                      </.chip>
                      <.chip :if={device.updates.beta} tone={:ghost}>β {device.updates.beta}</.chip>
                    </div>
                  </td>
                  <td>
                    <div class="flex flex-wrap gap-1">
                      <.output :for={output <- device.outputs} output={output} />
                      <span :if={device.outputs == []} class="text-xs text-base-content/30">—</span>
                    </div>
                  </td>
                  <td class="text-center"><.setting value={device.ble} /></td>
                  <td class="text-center"><.setting value={device.ap} /></td>
                  <td class="text-center">
                    <.setting
                      value={device.auto_update && device.auto_update.enabled}
                      hint={device.auto_update && device.auto_update.stage}
                    />
                  </td>
                  <td class="text-center"><.setting value={device.eco_mode} /></td>
                  <td class="text-center">
                    <.setting
                      value={device.matter && device.matter.enabled}
                      hint={
                        device.matter && device.matter.fabrics && "#{device.matter.fabrics} fabric(s)"
                      }
                    />
                  </td>
                  <td class="whitespace-nowrap pr-4">
                    <div
                      :if={device.rssi}
                      class="flex items-center gap-2 text-xs text-base-content/70"
                    >
                      <.signal rssi={device.rssi} />
                      <span class="tabular-nums">{device.rssi} dBm</span>
                    </div>
                    <div :if={device.uptime} class="mt-0.5 text-[11px] text-base-content/45">
                      up {format_uptime(device.uptime)}
                    </div>
                    <div
                      :if={device.ram}
                      class="text-[11px] tabular-nums text-base-content/45"
                      title={ram_title(device.ram)}
                    >
                      RAM {kb(device.ram.free)} KB free
                      <span :if={device.ram.min_free}>· low {kb(device.ram.min_free)} KB</span>
                    </div>
                  </td>
                </tr>
              </tbody>
            </table>
          </div>
        </div>

        <p class="text-xs text-base-content/45">
          Changes that need a restart reboot the device automatically. Auto-update on Gen2+ is the
          daily <code class="font-mono">Shelly.Update</code> schedule the Shelly web UI creates.
        </p>
      </div>

      <%!-- floating batch action bar --%>
      <div
        :if={MapSet.size(@selected) > 0}
        id="action-bar"
        class="float-in surface fixed bottom-5 left-1/2 z-30 w-[calc(100%-2rem)] max-w-5xl rounded-2xl p-3"
      >
        <div class="flex flex-wrap items-center gap-2">
          <div class="flex items-center gap-2 pr-1">
            <span class="badge badge-primary badge-lg rounded-full font-semibold tabular-nums">
              {MapSet.size(@selected)}
            </span>
            <span class="text-sm">selected</span>
            <button
              id="btn-clear-selection"
              type="button"
              class="btn btn-xs btn-ghost btn-circle"
              phx-click="clear_selection"
              title="Clear selection"
            >
              <.icon name="hero-x-mark" class="size-4" />
            </button>
          </div>
          <span class="hidden h-6 w-px bg-base-content/10 sm:block" />

          <.action_group
            label="Bluetooth"
            icon="hero-signal"
            on={:ble_on}
            off={:ble_off}
            running={@running}
          />
          <.action_group label="AP" icon="hero-wifi" on={:ap_on} off={:ap_off} running={@running} />
          <.action_group
            label="Auto-update"
            icon="hero-arrow-path"
            on={:auto_update_on}
            off={:auto_update_off}
            running={@running}
          />
          <.action_group
            label="Eco"
            icon="hero-sparkles"
            on={:eco_on}
            off={:eco_off}
            running={@running}
          />
          <.action_group
            label="Relays"
            icon="hero-light-bulb"
            on={:relay_on}
            off={:relay_off}
            running={@running}
          />

          <span class="hidden h-6 w-px bg-base-content/10 sm:block" />
          <.action_button action={:update_stable} running={@running} class="btn-warning rounded-full">
            <.icon name="hero-arrow-down-tray" class="size-3.5" /> Update stable
          </.action_button>
          <.action_button action={:update_beta} running={@running} class="btn-ghost rounded-full">
            Update beta
          </.action_button>
          <.action_button
            action={:reboot}
            running={@running}
            class="btn-error btn-outline rounded-full"
          >
            <.icon name="hero-power" class="size-3.5" /> Reboot
          </.action_button>

          <span :if={@running} class="ml-auto flex items-center gap-2 text-xs text-base-content/70">
            <span class="loading loading-spinner loading-xs text-primary" />
            Running “{Actions.label(@running)}”…
          </span>
        </div>
      </div>
    </Layouts.app>
    """
  end

  # -- components -------------------------------------------------------------

  attr :subnet, :string, required: true
  attr :error, :string, default: nil
  attr :stale?, :boolean, default: false, doc: "devices from earlier polls are listed"

  defp network_banner(assigns) do
    assigns =
      assign(assigns,
        local_network?: local_network_error?(assigns.error),
        desktop?: ShellyHome.Desktop.enabled?()
      )

    ~H"""
    <div
      id="network-banner"
      role="alert"
      class="flex gap-3 rounded-2xl border border-error/40 bg-error/10 px-4 py-3 text-sm"
    >
      <.icon name="hero-exclamation-triangle-solid" class="mt-0.5 size-5 shrink-0 text-error" />
      <div class="space-y-1">
        <p class="font-semibold">
          Shelly Home can't reach any device on <span class="font-mono">{@subnet}</span>
        </p>
        <p :if={@error || @stale?} class="text-base-content/70">
          <span :if={@error}>Last error: {@error}.</span>
          <span :if={@stale?}>
            Everything below is from the last successful poll and may be out of date.
          </span>
        </p>
        <p :if={@local_network?} class="text-base-content/70">
          On macOS this usually means Shelly Home may not use the local network. Open
          <span class="font-medium">System Settings › Privacy &amp; Security › Local Network</span>
          and switch Shelly Home on. It tries again every 30 seconds. If nothing changes, {if @desktop?,
            do: "click Quit and start the app again.",
            else: "restart the server."}
        </p>
        <p :if={!@local_network?} class="text-base-content/70">
          Check that this computer is on the same network as your Shelly devices, then press
          Refresh.
        </p>
      </div>
    </div>
    """
  end

  # errors that mean "the operating system refused", not "the device is off"
  defp local_network_error?(error) do
    error in [
      nil,
      "host unreachable",
      "network unreachable",
      "permission denied",
      ShellyHome.Devices.fast_scan_error()
    ]
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :value, :integer, required: true
  attr :icon, :string, required: true
  attr :caption, :string, default: nil
  attr :tone, :atom, default: nil
  attr :group, :string, required: true, doc: "device group the card selects when clicked"
  attr :active, :boolean, default: false, doc: "the current selection equals this group"

  # Rendered as a button while it counts something, as a plain card otherwise.
  defp stat(%{value: value} = assigns) when value > 0 do
    ~H"""
    <button
      id={@id}
      type="button"
      class={[
        "surface group flex w-full cursor-pointer items-center gap-4 rounded-2xl px-4 py-4 text-left",
        "transition-all hover:-translate-y-0.5 hover:border-base-content/20 active:translate-y-0",
        @active && "!border-primary/60 ring-2 ring-primary/25"
      ]}
      phx-click="select_group"
      phx-value-group={@group}
      title={if @active, do: "Clear selection", else: "Select these #{@value} device(s)"}
    >
      <.stat_body
        label={@label}
        value={@value}
        icon={@icon}
        caption={@caption}
        tone={@tone}
        active={@active}
      />
      <span class="ml-auto shrink-0">
        <.icon :if={@active} name="hero-check-circle-solid" class="size-5 text-primary" />
        <.icon
          :if={!@active}
          name="hero-cursor-arrow-rays"
          class="size-5 text-base-content/40 opacity-0 transition-opacity group-hover:opacity-100"
        />
      </span>
    </button>
    """
  end

  defp stat(assigns) do
    ~H"""
    <div id={@id} class="surface flex items-center gap-4 rounded-2xl px-4 py-4 opacity-80">
      <.stat_body label={@label} value={@value} icon={@icon} caption={@caption} tone={@tone} />
    </div>
    """
  end

  attr :label, :string, required: true
  attr :value, :integer, required: true
  attr :icon, :string, required: true
  attr :caption, :string, default: nil
  attr :tone, :atom, default: nil
  attr :active, :boolean, default: false

  defp stat_body(assigns) do
    ~H"""
    <span class={[
      "flex size-10 shrink-0 items-center justify-center rounded-xl",
      @tone == :success && "bg-success/15 text-success",
      @tone == :warning && "bg-warning/15 text-warning",
      @tone == :info && "bg-info/15 text-info",
      is_nil(@tone) && "bg-primary/15 text-primary"
    ]}>
      <.icon name={@icon} class="size-5" />
    </span>
    <span class="block min-w-0">
      <span class="block text-[11px] font-medium uppercase tracking-wider text-base-content/50">
        {@label}
      </span>
      <span class="block text-2xl font-semibold leading-tight tabular-nums">{@value}</span>
      <span class="block truncate text-[11px] text-base-content/45">
        {if @active, do: "selected · click to clear", else: @caption}
      </span>
    </span>
    """
  end

  attr :label, :string, required: true
  attr :icon, :string, required: true
  attr :on, :atom, required: true
  attr :off, :atom, required: true
  attr :running, :atom, default: nil

  defp action_group(assigns) do
    ~H"""
    <div class="join rounded-full border border-base-content/10 bg-base-200/60">
      <span class="join-item inline-flex items-center gap-1 px-2.5 text-xs text-base-content/70">
        <.icon name={@icon} class="size-3.5 opacity-70" /> {@label}
      </span>
      <.action_button action={@on} running={@running} class="join-item btn-ghost">on</.action_button>
      <.action_button action={@off} running={@running} class="join-item btn-ghost rounded-r-full">
        off
      </.action_button>
    </div>
    """
  end

  attr :action, :atom, required: true
  attr :running, :atom, default: nil
  attr :class, :string, default: nil
  slot :inner_block, required: true

  defp action_button(assigns) do
    ~H"""
    <button
      id={"action-#{@action}"}
      type="button"
      class={["btn btn-xs gap-1 transition-transform active:scale-95", @class]}
      phx-click="run"
      phx-value-action={@action}
      data-confirm={
        Actions.confirm?(@action) &&
          "Run “#{Actions.label(@action)}” on the selected devices?"
      }
      disabled={@running != nil}
    >
      {render_slot(@inner_block)}
    </button>
    """
  end

  attr :col, :atom, required: true
  attr :sort, :any, required: true, doc: "the current {column, direction}"
  attr :align, :atom, default: :left
  attr :class, :string, default: nil
  slot :inner_block, required: true

  defp sort_th(assigns) do
    {active_col, dir} = assigns.sort
    assigns = assign(assigns, active: active_col == assigns.col, dir: dir)

    ~H"""
    <th
      class={[@align == :center && "text-center", @class]}
      aria-sort={
        cond do
          @active and @dir == :asc -> "ascending"
          @active -> "descending"
          true -> "none"
        end
      }
    >
      <button
        id={"sort-#{@col}"}
        type="button"
        phx-click="sort"
        phx-value-by={@col}
        class={[
          "group inline-flex items-center gap-0.5 uppercase tracking-wider transition-colors hover:text-base-content",
          @active && "text-base-content"
        ]}
        title="Sort by this column"
      >
        {render_slot(@inner_block)}
        <.icon
          name={
            if @active and @dir == :desc,
              do: "hero-chevron-down-micro",
              else: "hero-chevron-up-micro"
          }
          class={[
            "size-3.5 transition-opacity",
            if(@active, do: "opacity-100", else: "opacity-0 group-hover:opacity-50")
          ]}
        />
      </button>
    </th>
    """
  end

  attr :tone, :atom, default: :ghost
  attr :title, :string, default: nil
  slot :inner_block, required: true

  defp chip(assigns) do
    ~H"""
    <span
      class={[
        "inline-flex items-center gap-1 rounded-full border px-1.5 py-px text-[10px] font-medium leading-4",
        @tone == :ghost && "border-base-content/10 bg-base-content/5 text-base-content/60",
        @tone == :info && "border-info/30 bg-info/10 text-info",
        @tone == :warning && "border-warning/40 bg-warning/15 text-warning",
        @tone == :success && "border-success/30 bg-success/10 text-success"
      ]}
      title={@title}
    >
      {render_slot(@inner_block)}
    </span>
    """
  end

  attr :value, :any, default: nil
  attr :hint, :any, default: nil

  defp setting(assigns) do
    ~H"""
    <span
      class={[
        "inline-flex min-w-11 items-center justify-center gap-1.5 rounded-full px-2 py-0.5 text-[11px] font-medium",
        @value == true && "bg-success/15 text-success",
        @value == false && "bg-base-content/5 text-base-content/45",
        is_nil(@value) && "text-base-content/25"
      ]}
      title={@hint}
    >
      <span class={[
        "size-1.5 rounded-full",
        @value == true && "bg-success",
        @value == false && "bg-base-content/30",
        is_nil(@value) && "border border-base-content/25"
      ]} />
      <%= cond do %>
        <% @value == true -> %>
          on
        <% @value == false -> %>
          off
        <% true -> %>
          n/a
      <% end %>
    </span>
    """
  end

  attr :output, :map, required: true

  defp output(assigns) do
    ~H"""
    <span
      class={[
        "inline-flex items-center gap-1.5 rounded-full border px-2 py-0.5 text-[11px]",
        @output.on == true && "border-success/30 bg-success/10 text-success",
        @output.on == false && "border-base-content/10 bg-base-content/5 text-base-content/55",
        is_nil(@output.on) && "border-info/30 bg-info/10 text-info"
      ]}
      title={@output.key}
    >
      <.icon
        name={if @output.type == "cover", do: "hero-arrows-up-down", else: "hero-light-bulb"}
        class="size-3"
      />
      <span class="max-w-28 truncate">{@output.name || @output.key}</span>
      <span class="font-semibold">
        <%= cond do %>
          <% @output.type == "cover" -> %>
            {@output.state || "?"}
          <% @output.on == true -> %>
            on
          <% @output.on == false -> %>
            off
          <% true -> %>
            ?
        <% end %>
      </span>
    </span>
    """
  end

  attr :rssi, :integer, required: true

  defp signal(assigns) do
    ~H"""
    <span class="sig" data-level={signal_level(@rssi)} title={"#{@rssi} dBm"}>
      <i /><i /><i /><i />
    </span>
    """
  end

  attr :id, :string, required: true
  attr :at, DateTime, required: true

  defp local_time(assigns) do
    ~H"""
    <time id={@id} datetime={DateTime.to_iso8601(@at)} phx-hook=".LocalTime">
      {Calendar.strftime(@at, "%H:%M:%S")} UTC
    </time>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".LocalTime">
      export default {
        mounted() { this.render() },
        updated() { this.render() },
        render() {
          const date = new Date(this.el.getAttribute("datetime"))
          if (!isNaN(date)) this.el.textContent = date.toLocaleTimeString()
        }
      }
    </script>
    """
  end

  attr :result, :map, default: nil
  attr :ip, :string, required: true

  defp result(%{result: result} = assigns) when is_map(result) do
    assigns =
      assign(assigns,
        kind:
          cond do
            result.status == :error -> :error
            ActionResults.pending?(result) -> :pending
            true -> :ok
          end
      )

    ~H"""
    <div
      class={[
        "mt-1 inline-flex items-center gap-1 text-[11px]",
        @kind == :ok && "text-success",
        @kind == :pending && "text-warning",
        @kind == :error && "text-error"
      ]}
      title={
        case @kind do
          :ok -> "Clears itself once the device reports back"
          :pending -> "Clears itself once the device runs the new firmware"
          :error -> "Stays until dismissed or the next action"
        end
      }
    >
      <%= case @kind do %>
        <% :ok -> %>
          <.icon name="hero-check-circle-solid" class="size-3.5" />
        <% :pending -> %>
          <.icon name="hero-arrow-path" class="size-3.5 motion-safe:animate-spin" />
        <% :error -> %>
          <.icon name="hero-exclamation-circle-solid" class="size-3.5" />
      <% end %>
      {@result.message}
      <button
        id={"dismiss-#{dom_ip(@ip)}"}
        type="button"
        class="ml-0.5 rounded-full opacity-50 transition-opacity hover:opacity-100"
        phx-click="dismiss_result"
        phx-value-ip={@ip}
        title="Dismiss"
      >
        <.icon name="hero-x-mark" class="size-3" />
      </button>
    </div>
    """
  end

  defp result(assigns), do: ~H""

  # -- helpers ----------------------------------------------------------------

  defp group_ips(devices, group) do
    devices
    |> Enum.filter(&(&1.supported? and in_group?(&1, group)))
    |> MapSet.new(& &1.ip)
  end

  defp in_group?(_device, "all"), do: true
  defp in_group?(device, "online"), do: device.online
  defp in_group?(device, "updates"), do: device.online and device.updates.stable != nil
  defp in_group?(device, "restart"), do: device.online and device.restart_required

  # is the current selection exactly this card's group?
  defp group_active?(devices, selected, group) do
    ips = group_ips(devices, group)
    MapSet.size(ips) > 0 and MapSet.equal?(ips, selected)
  end

  defp all_visible_selected?(visible, selected) do
    ips = visible |> Enum.filter(& &1.supported?) |> Enum.map(& &1.ip)
    ips != [] and Enum.all?(ips, &MapSet.member?(selected, &1))
  end

  defp dom_ip(ip), do: String.replace(ip, ".", "-")

  defp format_uptime(seconds) when is_integer(seconds) do
    days = div(seconds, 86_400)
    hours = div(rem(seconds, 86_400), 3_600)
    minutes = div(rem(seconds, 3_600), 60)

    cond do
      days > 0 -> "#{days}d #{hours}h"
      hours > 0 -> "#{hours}h #{minutes}m"
      true -> "#{minutes}m"
    end
  end

  defp format_uptime(_), do: "—"

  defp kb(bytes), do: round(bytes / 1024)

  defp ram_title(%{size: size, free: free, min_free: min_free}) do
    now = "#{kb(free)} of #{kb(size)} KB free (#{round(free * 100 / size)} %)"
    if min_free, do: "#{now} · lowest since boot: #{kb(min_free)} KB", else: now
  end

  # hover text of the offline chip: why, since when, and whether the next
  # "Scan network" removes the device
  defp offline_title(device, forget_after_ms) do
    [
      device.error,
      device.last_seen && "last seen #{ago(device.last_seen)}",
      Devices.forgettable?(device, forget_after_ms) && "Scan network removes it"
    ]
    |> Enum.filter(&is_binary/1)
    |> Enum.join(" · ")
  end

  @doc false
  def ago(%DateTime{} = at, now \\ DateTime.utc_now()) do
    seconds = max(DateTime.diff(now, at), 0)

    cond do
      seconds < 90 -> "just now"
      seconds < 90 * 60 -> "#{round(seconds / 60)} min ago"
      seconds < 36 * 3600 -> "#{round(seconds / 3600)} h ago"
      true -> "#{round(seconds / 86_400)} days ago"
    end
  end

  defp signal_level(rssi) when rssi >= -55, do: 4
  defp signal_level(rssi) when rssi >= -65, do: 3
  defp signal_level(rssi) when rssi >= -75, do: 2
  defp signal_level(_), do: 1
end
