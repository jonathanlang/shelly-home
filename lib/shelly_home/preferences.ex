defmodule ShellyHome.Preferences do
  @moduledoc """
  Tiny key/value store for user preferences that survive restarts.

  On macOS the values go through the `defaults` tool, so they live in
  `~/Library/Preferences/de.jonathanlang.shelly-home.plist` like any other
  app's settings and can be inspected with `defaults read`. Elsewhere a JSON
  file is used. Tests run without a store.

  Configure with `config :shelly_home, ShellyHome.Preferences, store: ...`
  where `store` is `:auto`, `{:defaults, domain}`, `{:file, path}` or `:none`.
  """

  require Logger

  @domain "de.jonathanlang.shelly-home"

  @type store :: :none | {:defaults, String.t()} | {:file, Path.t()}

  @doc "The macOS preferences domain (the plist name without extension)."
  def domain, do: @domain

  @doc "The configured store, with `:auto` resolved for this machine."
  @spec store() :: store
  def store do
    case Keyword.get(Application.get_env(:shelly_home, __MODULE__, []), :store, :auto) do
      :auto -> if macos?(), do: {:defaults, @domain}, else: {:file, default_file()}
      other -> other
    end
  end

  @spec get(String.t(), store) :: String.t() | nil
  def get(key, store \\ store()) when is_binary(key) do
    case store do
      :none -> nil
      {:defaults, domain} -> defaults_read(domain, key)
      {:file, path} -> path |> read_file() |> Map.get(key)
    end
  end

  @spec put(String.t(), String.t(), store) :: :ok | {:error, term()}
  def put(key, value, store \\ store()) when is_binary(key) and is_binary(value) do
    case store do
      :none -> :ok
      {:defaults, domain} -> defaults(["write", domain, key, "-string", value])
      {:file, path} -> write_file(path, Map.put(read_file(path), key, value))
    end
  end

  @spec delete(String.t(), store) :: :ok | {:error, term()}
  def delete(key, store \\ store()) when is_binary(key) do
    case store do
      :none ->
        :ok

      {:defaults, domain} ->
        # deleting a key that does not exist is not an error for us
        case defaults(["delete", domain, key]) do
          :ok -> :ok
          {:error, _} -> :ok
        end

      {:file, path} ->
        write_file(path, Map.delete(read_file(path), key))
    end
  end

  # -- defaults (macOS) -------------------------------------------------------

  defp defaults_read(domain, key) do
    case System.cmd("defaults", ["read", domain, key], stderr_to_stdout: true) do
      {out, 0} -> String.trim(out)
      {_out, _code} -> nil
    end
  end

  defp defaults(args) do
    case System.cmd("defaults", args, stderr_to_stdout: true) do
      {_out, 0} ->
        :ok

      {out, code} ->
        Logger.warning("defaults #{Enum.join(args, " ")} failed (#{code}): #{String.trim(out)}")
        {:error, {code, String.trim(out)}}
    end
  end

  defp macos? do
    :os.type() == {:unix, :darwin} and System.find_executable("defaults") != nil
  end

  # -- JSON file (everything else) --------------------------------------------

  defp default_file do
    Path.join([System.user_home!(), ".config", "shelly-home", "preferences.json"])
  end

  defp read_file(path) do
    with {:ok, body} <- File.read(path),
         {:ok, %{} = map} <- Jason.decode(body) do
      map
    else
      _ -> %{}
    end
  end

  defp write_file(path, map) do
    with :ok <- File.mkdir_p(Path.dirname(path)) do
      File.write(path, Jason.encode!(map, pretty: true))
    end
  end
end
