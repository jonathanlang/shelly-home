defmodule ShellyHomeWeb.HealthController do
  use ShellyHomeWeb, :controller

  @doc "Lets a second app instance recognise a running Shelly Home."
  def show(conn, _params) do
    json(conn, %{app: "shelly-home", version: to_string(Application.spec(:shelly_home, :vsn))})
  end
end
