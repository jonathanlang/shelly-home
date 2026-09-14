defmodule ShellyHomeWeb.DesktopTest do
  use ShellyHomeWeb.ConnCase, async: true

  test "the health endpoint identifies the app", %{conn: conn} do
    assert %{"app" => "shelly-home", "version" => version} =
             conn |> get(~p"/api/health") |> json_response(200)

    assert version =~ ~r/^\d+\.\d+\.\d+/
  end

  test "quit is refused and hidden outside the desktop app", %{conn: conn} do
    assert conn |> post(~p"/quit") |> response(404)
    refute conn |> get(~p"/") |> html_response(200) =~ "btn-quit"
  end
end
