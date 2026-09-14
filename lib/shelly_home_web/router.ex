defmodule ShellyHomeWeb.Router do
  use ShellyHomeWeb, :router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {ShellyHomeWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  scope "/", ShellyHomeWeb do
    pipe_through :browser

    live "/", DashboardLive
    # Quit button of the desktop app (404 unless running as one)
    post "/quit", DesktopController, :quit
  end

  scope "/api", ShellyHomeWeb do
    pipe_through :api

    get "/health", HealthController, :show
  end
end
