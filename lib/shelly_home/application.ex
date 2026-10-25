defmodule ShellyHome.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    # desktop app: reuse a running instance or settle the port before binding
    if ShellyHome.Desktop.enabled?(), do: ShellyHome.Desktop.prepare!()

    children =
      [
        ShellyHomeWeb.Telemetry,
        {DNSCluster, query: Application.get_env(:shelly_home, :dns_cluster_query) || :ignore},
        {Phoenix.PubSub, name: ShellyHome.PubSub},
        {Task.Supervisor, name: ShellyHome.TaskSupervisor},
        ShellyHome.Devices,
        # Start to serve requests, typically the last entry
        ShellyHomeWeb.Endpoint
      ] ++ desktop_children()

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: ShellyHome.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # stop together with the app's launcher; once the endpoint listens, print
  # the URL and open the browser
  defp desktop_children do
    if ShellyHome.Desktop.enabled?() do
      [
        ShellyHome.Desktop.LauncherWatch,
        Supervisor.child_spec({Task, &ShellyHome.Desktop.announce/0},
          id: :desktop_announce,
          restart: :temporary
        )
      ]
    else
      []
    end
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    ShellyHomeWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
