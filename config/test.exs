import Config

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :shelly_home, ShellyHomeWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "tTaTYjv/JZrxuOUQbwT+AlyA8xBBt2dKaIEZtsaS2a3hsdctlOYO1zQQv39cXWKc",
  server: false

# Never touch the network in tests
config :shelly_home, ShellyHome.Devices,
  auto_scan: false,
  refresh_interval: :infinity,
  scanner: ShellyHome.FakeScanner,
  # the fake scanner answers instantly; don't read that as a blocked network
  unreachable_scan_ms: 0

# ...and never the real user preferences
config :shelly_home, ShellyHome.Preferences, store: :none

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Enable helpful, but potentially expensive runtime checks
config :phoenix_live_view,
  enable_expensive_runtime_checks: true

# Sort query params output of verified routes for robust url comparisons
config :phoenix,
  sort_verified_routes_query_params: true
