defmodule ShellyHome.Desktop do
  @moduledoc """
  Glue for running Shelly Home as a double-clickable app.

  Enabled when the `SHELLY_HOME_APP` environment variable is set, which the
  macOS launcher in `rel/macos/launch` does. In that mode the app binds to
  localhost only, picks its port, opens the browser, hands over to an already
  running instance instead of starting twice, and offers a Quit button.
  """

  require Logger

  @health_path "/api/health"

  def enabled?, do: config(:enabled) == true

  @doc """
  Called before the endpoint starts. If another Shelly Home already listens on
  the preferred port, its page is opened and this process exits. Otherwise the
  endpoint is configured to use the preferred port, or any free one if it is
  taken by something else.
  """
  #
  # Note for the packaged binary: Burrito boots the VM through Elixir's CLI,
  # which halts right after the applications started unless `--no-halt` is
  # passed as argument (mix releases do the same). The launcher script passes
  # it; run the raw binary as `shelly_home --no-halt`.
  def prepare! do
    port = config(:preferred_port) || 4040

    case probe(port) do
      :shelly_home ->
        url = "http://localhost:#{port}"
        Logger.info("Shelly Home is already running at #{url}, opening it instead")
        open_browser(url)
        # halting skips the log handler's buffer, so flush first
        Logger.flush()
        System.halt(0)

      :free ->
        configure_port(port)

      :busy ->
        Logger.info("port #{port} is taken by another program, picking a free one")
        configure_port(0)
    end
  end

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
    case :gen_tcp.listen(port, [:binary, ip: {127, 0, 0, 1}, reuseaddr: true]) do
      {:ok, socket} ->
        :gen_tcp.close(socket)
        :free

      {:error, :eaddrinuse} ->
        if healthy?(port), do: :shelly_home, else: :busy

      {:error, _} ->
        :busy
    end
  end

  defp healthy?(port) do
    case Req.get("http://127.0.0.1:#{port}#{@health_path}",
           receive_timeout: 1_500,
           connect_options: [timeout: 1_500],
           retry: false,
           redirect: false
         ) do
      {:ok, %Req.Response{status: 200, body: %{"app" => "shelly-home"}}} -> true
      _ -> false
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
