defmodule ShellyHome.Desktop do
  @moduledoc """
  Glue for running Shelly Home as a double-clickable app.

  Enabled when the `SHELLY_HOME_APP` environment variable is set, which the
  macOS launcher in `rel/macos/launch` does. In that mode the app binds to
  localhost only, picks its port, opens the browser, hands over to an already
  running instance instead of starting twice, and offers a Quit button.

  A running instance that cannot reach any device is not handed over to but
  replaced, so quitting and starting the app again always gives a fresh
  server. `ShellyHome.Desktop.LauncherWatch` makes sure the server stops with
  its launcher.
  """

  require Logger

  @health_path "/api/health"

  def enabled?, do: config(:enabled) == true

  @doc """
  Called before the endpoint starts. If another Shelly Home already listens on
  the preferred port, its page is opened and this process exits, unless that
  instance reports that it cannot reach any device: then it is stopped and
  this process takes over the port. Otherwise the endpoint is configured to use
  the preferred port, or any free one if it is taken by something else.
  """
  #
  # Note for the packaged binary: Burrito boots the VM through Elixir's CLI,
  # which halts right after the applications started unless `--no-halt` is
  # passed as argument (mix releases do the same). The launcher script passes
  # it; run the raw binary as `shelly_home --no-halt`.
  def prepare! do
    port = config(:preferred_port) || 4040

    case port |> probe() |> decide() do
      :reuse ->
        url = "http://localhost:#{port}"
        Logger.info("Shelly Home is already running at #{url}, opening it instead")
        open_browser(url)
        flush_log()
        System.halt(0)

      {:replace, pid} ->
        Logger.warning(
          "the running Shelly Home (pid #{pid}) cannot reach any device, replacing it"
        )

        if stop_instance(pid, port) do
          configure_port(port)
        else
          Logger.warning("could not stop pid #{pid}, picking a free port instead")
          configure_port(0)
        end

      :free ->
        configure_port(port)

      :busy ->
        Logger.info("port #{port} is taken by another program, picking a free one")
        configure_port(0)
    end
  end

  @doc false
  # What to do about the preferred port, given what `probe/1` found there.
  def decide({:shelly_home, %{"network" => "unreachable", "pid" => pid}}) when is_binary(pid),
    do: {:replace, pid}

  def decide({:shelly_home, _health}), do: :reuse
  def decide(other) when other in [:free, :busy], do: other

  @doc "Called once the endpoint listens: log the URL and open the browser."
  def announce do
    case Bandit.PhoenixAdapter.server_info(ShellyHomeWeb.Endpoint, :http) do
      {:ok, {_ip, port}} ->
        url = "http://localhost:#{port}"
        Logger.info("Shelly Home is running at #{url}")
        IO.puts("Shelly Home is running at #{url}")
        if config(:open_browser) != false, do: open_browser(url)

      other ->
        Logger.warning("could not determine the listening port: #{inspect(other)}")
    end
  end

  @doc "Stop the whole application shortly after the current request finished."
  def quit do
    Task.start(fn ->
      Process.sleep(500)
      System.stop(0)
    end)

    :ok
  end

  @doc "Open a URL in the user's default browser."
  def open_browser(url) do
    command =
      case :os.type() do
        {:unix, :darwin} -> "open"
        {:unix, _} -> "xdg-open"
        _ -> nil
      end

    with true <- is_binary(command),
         true <- System.find_executable(command) != nil,
         {_out, 0} <- System.cmd(command, [url], stderr_to_stdout: true) do
      :ok
    else
      _ ->
        Logger.warning("could not open the browser, please open #{url} yourself")
        :error
    end
  end

  # -- internals --------------------------------------------------------------

  defp probe(port) do
    if port_free?(port) do
      :free
    else
      case health(port) do
        {:ok, info} -> {:shelly_home, info}
        :error -> :busy
      end
    end
  end

  defp port_free?(port) do
    case :gen_tcp.listen(port, [:binary, ip: {127, 0, 0, 1}, reuseaddr: true]) do
      {:ok, socket} ->
        :gen_tcp.close(socket)
        true

      {:error, _} ->
        false
    end
  end

  defp health(port) do
    case Req.get("http://127.0.0.1:#{port}#{@health_path}",
           receive_timeout: 1_500,
           connect_options: [timeout: 1_500],
           retry: false,
           redirect: false
         ) do
      {:ok, %Req.Response{status: 200, body: %{"app" => "shelly-home"} = info}} -> {:ok, info}
      _ -> :error
    end
  end

  # Ask the old server to stop (SIGTERM shuts the VM down cleanly), insist if
  # it does not, and report whether the port is free afterwards.
  defp stop_instance(pid, port) do
    cond do
      not beam_process?(pid) ->
        false

      signal(pid, "-TERM") && wait_for_port(port, 50) ->
        true

      true ->
        signal(pid, "-KILL")
        wait_for_port(port, 15)
    end
  end

  defp signal(pid, sig) do
    match?({_, 0}, System.cmd("kill", [sig, pid], stderr_to_stdout: true))
  end

  defp beam_process?(pid) do
    case System.cmd("ps", ["-o", "comm=", "-p", pid], stderr_to_stdout: true) do
      {out, 0} -> String.contains?(out, "beam")
      _ -> false
    end
  end

  defp wait_for_port(_port, 0), do: false

  defp wait_for_port(port, tries) do
    if port_free?(port) do
      true
    else
      Process.sleep(200)
      wait_for_port(port, tries - 1)
    end
  end

  # System.halt/1 skips the log handler's buffers
  defp flush_log do
    Logger.flush()

    try do
      :logger_std_h.filesync(:default)
    catch
      _, _ -> :ok
    end
  end

  defp configure_port(port) do
    endpoint = ShellyHomeWeb.Endpoint
    endpoint_config = Application.get_env(:shelly_home, endpoint, [])
    http = endpoint_config |> Keyword.get(:http, []) |> Keyword.put(:port, port)
    Application.put_env(:shelly_home, endpoint, Keyword.put(endpoint_config, :http, http))
  end

  defp config(key), do: Keyword.get(Application.get_env(:shelly_home, __MODULE__, []), key)
end
