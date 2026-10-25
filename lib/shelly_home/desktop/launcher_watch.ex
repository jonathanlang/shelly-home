defmodule ShellyHome.Desktop.LauncherWatch do
  @moduledoc """
  Stops the server when the app's launcher process goes away.

  In the macOS app the process chain is: the app's native launcher (the
  bundle's main executable, `rel/macos/launcher.c`), the Burrito wrapper, and
  the Erlang VM (`beam.smp`). If the launcher or the wrapper dies without
  taking the VM along, the orphaned VM would keep port 4040, lose macOS' local
  network permission and make every relaunch hand over to it.

  So we shut down when either
    * the launcher announced in `SHELLY_HOME_LAUNCHER_PID` is gone, or
    * our own parent process changes (the wrapper died).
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
    parent = if parent in [nil, "", "0", "1"], do: nil, else: parent

    launcher =
      case Keyword.get_lazy(opts, :launcher_pid, fn ->
             System.get_env("SHELLY_HOME_LAUNCHER_PID")
           end) do
        pid when pid in [nil, ""] -> nil
        pid -> pid
      end

    if is_nil(parent) and is_nil(launcher) do
      # started without a launcher (or already orphaned): nothing to watch
      :ignore
    else
      state = %{
        os_pid: os_pid,
        parent: parent,
        launcher: launcher,
        ppid_fun: ppid_fun,
        alive_fun: Keyword.get(opts, :alive_fun, &alive?/1),
        interval: Keyword.get(opts, :interval, @interval),
        on_orphan: Keyword.get(opts, :on_orphan, fn -> System.stop(0) end)
      }

      schedule(state)
      {:ok, state}
    end
  end

  @impl true
  def handle_info(:check, state) do
    case gone(state) do
      nil ->
        schedule(state)
        {:noreply, state}

      what ->
        Logger.warning("the Shelly Home #{what} is gone, shutting down")
        state.on_orphan.()
        {:noreply, state}
    end
  end

  defp gone(state) do
    cond do
      state.launcher && not state.alive_fun.(state.launcher) ->
        "launcher (pid #{state.launcher})"

      state.parent && state.ppid_fun.(state.os_pid) != state.parent ->
        "parent process (pid #{state.parent})"

      true ->
        nil
    end
  end

  @doc "Does an OS process with this id exist?"
  def alive?(os_pid) do
    match?(
      {_, 0},
      System.cmd("ps", ["-o", "pid=", "-p", to_string(os_pid)], stderr_to_stdout: true)
    )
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
