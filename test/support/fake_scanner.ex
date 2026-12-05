defmodule ShellyHome.FakeScanner do
  @moduledoc "Scanner stub for tests: never touches the network and finds nothing."

  def scan(_subnet, _opts \\ []), do: []
end

defmodule ShellyHome.OneDeviceScanner do
  @moduledoc """
  Scanner stub for tests: finds one Gen3 plug at 192.168.1.10. Pair it with a
  `load_details` stub so the scan doesn't poll it over the network.
  """

  def scan(_subnet, _opts \\ []) do
    [
      {"192.168.1.10",
       %{"gen" => 3, "id" => "shellyplugsg3-aabbcc", "app" => "PlugSG3", "ver" => "1.7.5"}}
    ]
  end
end
