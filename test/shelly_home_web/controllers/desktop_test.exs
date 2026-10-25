defmodule ShellyHomeWeb.DesktopTest do
  use ShellyHomeWeb.ConnCase, async: true

  alias ShellyHome.Desktop

  test "the health endpoint identifies the app and its state", %{conn: conn} do
    assert %{"app" => "shelly-home", "version" => version, "pid" => pid, "network" => network} =
             conn |> get(~p"/api/health") |> json_response(200)

    assert version =~ ~r/^\d+\.\d+\.\d+/
    assert pid == System.pid()
    assert %{"build" => build} = conn |> get(~p"/api/health") |> json_response(200)
    assert build == ShellyHome.Build.version()
    assert network in ~w(ok unreachable unknown)
  end

  describe "decide/1 on a second launch" do
    test "hands over to a healthy instance" do
      assert Desktop.decide({:shelly_home, %{"network" => "ok", "pid" => "42"}}) == :reuse
      assert Desktop.decide({:shelly_home, %{"network" => "unknown", "pid" => "42"}}) == :reuse
      # instances built before 0.1.1 report neither field
      assert Desktop.decide({:shelly_home, %{"app" => "shelly-home"}}) == :reuse
    end

    test "replaces an instance that cannot reach any device" do
      assert Desktop.decide({:shelly_home, %{"network" => "unreachable", "pid" => "42"}}) ==
               {:replace, "42"}
    end

    test "passes port states through" do
      assert Desktop.decide(:free) == :free
      assert Desktop.decide(:busy) == :busy
    end
  end

  test "quit is refused and hidden outside the desktop app", %{conn: conn} do
    assert conn |> post(~p"/quit") |> response(404)
    refute conn |> get(~p"/") |> html_response(200) =~ "btn-quit"
  end
end
