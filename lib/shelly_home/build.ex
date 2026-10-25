defmodule ShellyHome.Build do
  @moduledoc """
  Which build of Shelly Home is running.

  A release boots from a script named after the release and its version, so
  `:init.script_id/0` returns the full release version including the build
  stamp `rel/macos/build.sh` adds (`0.1.1-build.20261026002215`). Outside a
  release (`mix phx.server`, tests) the app version is marked as `-dev`.
  """

  @doc "The full version of the running build."
  @spec version() :: String.t()
  def version do
    case :init.script_id() do
      {~c"shelly_home", vsn} -> List.to_string(vsn)
      _ -> "#{Application.spec(:shelly_home, :vsn)}-dev"
    end
  end

  @doc """
  A short human-readable form:

      iex> ShellyHome.Build.label("0.1.1-build.20261026002215")
      "v0.1.1 · build 2026-10-26 00:22"

      iex> ShellyHome.Build.label("0.1.1-dev")
      "v0.1.1 · development"
  """
  @spec label(String.t()) :: String.t()
  def label(version \\ version()) do
    case Regex.run(~r/^(\d+\.\d+\.\d+)(?:-(.*))?$/, version) do
      [_, base, "dev"] ->
        "v#{base} · development"

      [_, base, "build." <> stamp] ->
        case Regex.run(~r/^(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})\d{2}$/, stamp) do
          [_, y, m, d, hh, mm] -> "v#{base} · build #{y}-#{m}-#{d} #{hh}:#{mm}"
          nil -> "v#{base} · build #{stamp}"
        end

      [_, base] ->
        "v#{base}"

      [_, base, other] ->
        "v#{base}-#{other}"

      nil ->
        version
    end
  end
end
