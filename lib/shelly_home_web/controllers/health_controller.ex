defmodule ShellyHomeWeb.HealthController do
  use ShellyHomeWeb, :controller

  @doc """
  Lets a second app instance recognise a running Shelly Home, and tells it
  whether that instance can reach any device (`network`: ok, unreachable or
  unknown) and which OS process to stop if it cannot.
  """
  def show(conn, _params) do
    %{network: network} = ShellyHome.Devices.snapshot()

    json(conn, %{
      app: "shelly-home",
      version: to_string(Application.spec(:shelly_home, :vsn)),
      build: ShellyHome.Build.version(),
      pid: System.pid(),
      network: Atom.to_string(network)
    })
  end
end
