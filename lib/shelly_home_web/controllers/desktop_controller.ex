defmodule ShellyHomeWeb.DesktopController do
  use ShellyHomeWeb, :controller

  alias ShellyHome.Desktop

  @doc "The Quit button of the desktop app."
  def quit(conn, _params) do
    if Desktop.enabled?() do
      Desktop.quit()

      conn
      |> put_status(200)
      |> html(~S"""
      <!doctype html>
      <html lang="en">
        <head>
          <meta charset="utf-8" />
          <title>Shelly Home</title>
          <style>
            body { font-family: system-ui, sans-serif; display: grid; place-items: center;
                   min-height: 100vh; margin: 0; background: #14171f; color: #e6e9f0; }
            main { text-align: center; }
            p { color: #9aa3b5; }
          </style>
        </head>
        <body>
          <main>
            <h1>Shelly Home has quit</h1>
            <p>You can close this tab. Double-click the app to start it again.</p>
          </main>
        </body>
      </html>
      """)
    else
      send_resp(conn, 404, "not running as a desktop app")
    end
  end
end
