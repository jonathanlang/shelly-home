defmodule ShellyHome.Shelly.Client do
  @moduledoc """
  Thin HTTP client for Shelly devices.

  * `info/2` hits `GET /shelly`, which every generation answers (Gen1 included)
    and is therefore used for discovery.
  * `rpc/4` speaks the Gen2+ JSON-RPC protocol via `POST /rpc`.
  """

  @type ip :: String.t()
  @type result :: {:ok, map()} | {:error, String.t()}

  @doc "Fetch the unauthenticated device info (`GET /shelly`)."
  @spec info(ip, keyword()) :: result
  def info(ip, opts \\ []) do
    case Req.get(url(ip, "/shelly"), req_opts(opts)) do
      {:ok, %Req.Response{status: 200, body: body}} -> decode(body)
      {:ok, %Req.Response{status: status}} -> {:error, "HTTP #{status}"}
      {:error, error} -> {:error, format_error(error)}
    end
  end

  @doc "Call a Gen2+ RPC method, e.g. `rpc(ip, \"Shelly.GetStatus\")`."
  @spec rpc(ip, String.t(), map(), keyword()) :: result
  def rpc(ip, method, params \\ %{}, opts \\ []) do
    body = %{id: 1, src: "shelly-home", method: method, params: params}

    case Req.post(url(ip, "/rpc"), [json: body] ++ req_opts(opts)) do
      {:ok, %Req.Response{body: body}} -> rpc_result(body)
      {:error, error} -> {:error, format_error(error)}
    end
  end

  defp rpc_result(body) do
    with {:ok, decoded} <- decode(body) do
      case decoded do
        %{"result" => result} when is_map(result) -> {:ok, result}
        %{"result" => nil} -> {:ok, %{}}
        %{"error" => %{"message" => message}} -> {:error, message}
        %{"message" => message} -> {:error, message}
        other -> {:error, "unexpected response: #{inspect(other)}"}
      end
    end
  end

  defp decode(body) when is_map(body), do: {:ok, body}

  defp decode(body) when is_binary(body) do
    case Jason.decode(body) do
      {:ok, map} when is_map(map) -> {:ok, map}
      _ -> {:error, "not a JSON object"}
    end
  end

  defp decode(_), do: {:error, "empty response"}

  defp url(ip, path), do: "http://#{ip}#{path}"

  defp req_opts(opts) do
    timeout = Keyword.get(opts, :timeout, default_timeout())

    [
      receive_timeout: timeout,
      connect_options: [timeout: timeout],
      retry: false,
      redirect: false,
      # Shelly devices answer with text/plain sometimes; decode ourselves
      decode_body: false
    ]
  end

  defp default_timeout do
    Application.get_env(:shelly_home, ShellyHome.Devices, [])
    |> Keyword.get(:rpc_timeout, 4_000)
  end

  defp format_error(%Req.TransportError{reason: :timeout}), do: "timeout"
  defp format_error(%Req.TransportError{reason: :econnrefused}), do: "connection refused"
  defp format_error(%Req.TransportError{reason: :ehostunreach}), do: "host unreachable"
  defp format_error(%Req.TransportError{reason: :enetunreach}), do: "network unreachable"
  defp format_error(%Req.TransportError{reason: :eperm}), do: "permission denied"
  defp format_error(%{__exception__: true} = e), do: Exception.message(e)
  defp format_error(other), do: inspect(other)
end
