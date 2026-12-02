defmodule SoleusWeb.TextTest do
  use ExUnit.Case, async: true

  doctest SoleusWeb.Text

  test "zero prend le singulier" do
    assert SoleusWeb.Text.count(0, "sortie") == "0 sortie"
  end
end
