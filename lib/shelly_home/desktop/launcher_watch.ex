defmodule ShellyHome.Desktop.LauncherWatch do
  @moduledoc """
  Stops the server when the app's launcher process goes away.

  In the macOS app the Erlang VM (`beam.smp`) is a child of the launcher that
  macOS knows as "Shelly Home". Quitting that launcher, e.g. in Activity
  Monitor, does not take the VM with it. The orphaned VM would keep port 4040,
  lose macOS' local network permission and make every relaunch hand over to
  it. So once our parent process changes, we shut down.
  """

  use GenServer
  require Logger

  @interval 2_000

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @impl true
  def init(opts) do
    os_pid = Keyword.get_lazy(opts, :os_pid, &System.pid/0)
    ppid_fun = Keyword.get(opts, :ppid_fun, &parent_pid/1)
    parent = Keyword.get_lazy(opts, :parent, fn -> ppid_fun.(os_pid) end)

    if parent in [nil, "0", "1"] do
      # started without a launcher (or already orphaned): nothing to watch
      :ignore
    else
      state = %{
        os_pid: os_pid,
        parent: parent,
        ppid_fun: ppid_fun,
        interval: Keyword.get(opts, :interval, @interval),
        on_orphan: Keyword.get(opts, :on_orphan, fn -> System.stop(0) end)
      }

      schedule(state)
      {:ok, state}
    end
  end

  @impl true
  def handle_info(:check, state) do
    case state.ppid_fun.(state.os_pid) do
      parent when parent == state.parent ->
        schedule(state)
        {:noreply, state}

      _other ->
        Logger.warning("the Shelly Home launcher (pid #{state.parent}) is gone, shutting down")
        state.on_orphan.()
        {:noreply, state}
    end
  end

  @doc "The parent process id of an OS process, as a string, or nil."
  def parent_pid(os_pid) do
    case System.cmd("ps", ["-o", "ppid=", "-p", to_string(os_pid)], stderr_to_stdout: true) do
      {out, 0} -> String.trim(out)
      _ -> nil
    end
  end

  defp schedule(state), do: Process.send_after(self(), :check, state.interval)
end
