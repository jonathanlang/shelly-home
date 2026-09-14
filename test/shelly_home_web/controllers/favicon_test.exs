defmodule ShellyHomeWeb.FaviconTest do
  use ShellyHomeWeb.ConnCase, async: true

  test "the favicon set is served and linked", %{conn: conn} do
    html = conn |> get(~p"/") |> html_response(200)
    assert html =~ ~s(rel="icon" href="/favicon.ico")
    assert html =~ ~s(type="image/svg+xml" href="/images/favicon.svg")
    assert html =~ ~s(rel="apple-touch-icon")

    for path <- ["/favicon.ico", "/images/favicon.svg", "/images/apple-touch-icon.png"] do
      assert get(conn, path).status == 200, "#{path} is not served"
    end
  end
end
