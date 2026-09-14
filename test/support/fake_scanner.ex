defmodule ShellyHome.FakeScanner do
  @moduledoc "Scanner stub for tests: never touches the network and finds nothing."

  def scan(_subnet, _opts \\ []), do: []
end
