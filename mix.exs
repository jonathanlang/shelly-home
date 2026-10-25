defmodule ShellyHome.MixProject do
  use Mix.Project

  @version "0.1.1"

  def project do
    [
      app: :shelly_home,
      version: @version,
      elixir: "~> 1.17",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      aliases: aliases(),
      deps: deps(),
      compilers: [:phoenix_live_view] ++ Mix.compilers(),
      listeners: [Phoenix.CodeReloader],
      releases: releases()
    ]
  end

  # `MIX_ENV=prod mix release` produces self-contained binaries via Burrito,
  # see rel/macos/build.sh for the double-clickable macOS app.
  #
  # The bundled Erlang runtime is Burrito's universal macOS build of this OTP
  # version (statically linked OpenSSL, runs on Apple Silicon and Intel). The
  # build script compiles everything with the very same runtime, so keep the
  # version here and in rel/macos/build.sh in sync.
  @packaged_otp "29.0.5"
  @packaged_erts_url "https://beam-machine-universal.b-cdn.net/OTP-#{@packaged_otp}/macos/universal/otp_#{@packaged_otp}_macos_universal.tar.gz"

  # Burrito unpacks a binary only if no payload for its release version exists
  # yet, so a rebuild with the same version would run the old code. The build
  # script therefore stamps every build: 0.1.1-build.20261026001700. It has to
  # be a pre-release tag, not "+metadata": Burrito removes the payloads of
  # lower versions, and SemVer ignores build metadata when ordering.
  defp release_version do
    case System.get_env("SHELLY_HOME_BUILD") do
      nil -> @version
      "" -> @version
      stamp -> "#{@version}-build.#{stamp}"
    end
  end

  defp releases do
    erts = System.get_env("SHELLY_HOME_ERTS") || @packaged_erts_url

    [
      shelly_home: [
        version: release_version(),
        steps: [:assemble, &Burrito.wrap/1],
        burrito: [
          targets: [
            macos_arm: [os: :darwin, cpu: :aarch64, custom_erts: erts],
            macos_intel: [os: :darwin, cpu: :x86_64, custom_erts: erts]
          ]
        ]
      ]
    ]
  end

  # Configuration for the OTP application.
  #
  # Type `mix help compile.app` for more information.
  def application do
    [
      mod: {ShellyHome.Application, []},
      extra_applications: [:logger, :runtime_tools]
    ]
  end

  def cli do
    [
      preferred_envs: [precommit: :test]
    ]
  end

  # Specifies which paths to compile per environment.
  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  # Specifies your project dependencies.
  #
  # Type `mix help deps` for examples and options.
  defp deps do
    [
      {:phoenix, "~> 1.8.13"},
      {:phoenix_html, "~> 4.1"},
      {:phoenix_live_reload, "~> 1.2", only: :dev},
      {:phoenix_live_view, "~> 1.2.0"},
      {:lazy_html, ">= 0.1.0", only: :test},
      {:esbuild, "~> 0.10", runtime: Mix.env() == :dev},
      {:tailwind, "~> 0.5", runtime: Mix.env() == :dev},
      {:heroicons,
       github: "tailwindlabs/heroicons",
       tag: "v2.2.0",
       sparse: "optimized",
       app: false,
       compile: false,
       depth: 1},
      {:daisyui,
       github: "saadeghi/daisyui",
       tag: "v5.5.20",
       sparse: "packages/bundle",
       app: false,
       compile: false,
       depth: 1},
      {:telemetry_metrics, "~> 1.0"},
      {:telemetry_poller, "~> 1.0"},
      {:gettext, "~> 1.0"},
      {:jason, "~> 1.2"},
      {:req, "~> 0.5"},
      {:burrito, "~> 1.6"},
      {:dns_cluster, "~> 0.2.0"},
      {:bandit, "~> 1.5"}
    ]
  end

  # Aliases are shortcuts or tasks specific to the current project.
  # For example, to install project dependencies and perform other setup tasks, run:
  #
  #     $ mix setup
  #
  # See the documentation for `Mix` for more info on aliases.
  defp aliases do
    [
      setup: ["deps.get", "assets.setup", "assets.build"],
      "assets.setup": ["tailwind.install --if-missing", "esbuild.install --if-missing"],
      "assets.build": ["compile", "tailwind shelly_home", "esbuild shelly_home"],
      "assets.deploy": [
        "tailwind shelly_home --minify",
        "esbuild shelly_home --minify",
        "phx.digest"
      ],
      precommit: ["compile --warnings-as-errors", "deps.unlock --unused", "format", "test"]
    ]
  end
end
