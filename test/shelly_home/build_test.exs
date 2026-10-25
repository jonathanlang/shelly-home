defmodule ShellyHome.BuildTest do
  use ExUnit.Case, async: true

  alias ShellyHome.Build
  doctest ShellyHome.Build

  test "outside a release the app version is marked as dev" do
    assert Build.version() == "#{Application.spec(:shelly_home, :vsn)}-dev"
  end

  test "label/1 handles plain, odd and unknown versions" do
    assert Build.label("0.1.1") == "v0.1.1"
    assert Build.label("0.1.1-rc1") == "v0.1.1-rc1"
    assert Build.label("0.1.1-build.nightly") == "v0.1.1 · build nightly"
    assert Build.label("something") == "something"
  end
end
