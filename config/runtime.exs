import Config

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere.

# Subnet to scan for Shelly devices, e.g. SHELLY_SUBNET=192.168.1.0/24
if subnet = System.get_env("SHELLY_SUBNET") do
  config :shelly_home, ShellyHome.Devices, subnet: subnet
end

# Desktop mode, set by the macOS app launcher (rel/macos/launch): the app
# binds to localhost, picks its port, opens the browser and offers a Quit
# button. See ShellyHome.Desktop.
desktop? = System.get_env("SHELLY_HOME_APP") in ["1", "true"]

config :shelly_home, ShellyHome.Desktop,
  enabled: desktop?,
  preferred_port: String.to_integer(System.get_env("SHELLY_HOME_PORT") || "4040"),
  open_browser: System.get_env("SHELLY_HOME_OPEN_BROWSER", "1") != "0"

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it. The desktop app
# always serves.
if System.get_env("PHX_SERVER") || desktop? do
  config :shelly_home, ShellyHomeWeb.Endpoint, server: true
end

if config_env() == :prod do
  # The desktop app only talks to localhost, so a fresh secret per start is fine.
  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      (desktop? && Base.encode64(:crypto.strong_rand_bytes(48))) ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      You can generate one by calling: mix phx.gen.secret
      """

  config :shelly_home, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  if desktop? do
    # The port is finalised by ShellyHome.Desktop.prepare!/0 before the
    # endpoint starts (preferred port, or any free one if it is taken).
    config :shelly_home, ShellyHomeWeb.Endpoint,
      url: [host: "localhost"],
      http: [ip: {127, 0, 0, 1}, port: 4040],
      check_origin: ["//localhost", "//127.0.0.1"],
      secret_key_base: secret_key_base

    # Logs go to a file the user can send along when something is off.
    log_dir =
      case :os.type() do
        {:unix, :darwin} -> Path.join([System.user_home!(), "Library", "Logs", "Shelly Home"])
        _ -> Path.join([System.user_home!(), ".local", "state", "shelly-home"])
      end

    File.mkdir_p!(log_dir)

    config :logger, :default_handler,
      config: [
        file: String.to_charlist(Path.join(log_dir, "shelly-home.log")),
        max_no_bytes: 2_000_000,
        max_no_files: 3
      ]
  else
    host = System.get_env("PHX_HOST") || "example.com"
    port = String.to_integer(System.get_env("PORT") || "4000")

    config :shelly_home, ShellyHomeWeb.Endpoint,
      url: [host: host, port: 443, scheme: "https"],
      http: [
        # Enable IPv6 and bind on all interfaces.
        # Set it to  {0, 0, 0, 0, 0, 0, 0, 1} for local network only access.
        ip: {0, 0, 0, 0, 0, 0, 0, 0},
        port: port
      ],
      secret_key_base: secret_key_base
  end
end
