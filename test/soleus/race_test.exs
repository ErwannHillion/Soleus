defmodule Soleus.RaceTest do
  use ExUnit.Case, async: true

  alias Soleus.Analytics.Race

  doctest Race

  defp split(index, seconds, hr \\ 170),
    do: %{
      index: index,
      distance_m: 1000.0,
      duration_s: seconds,
      speed_ms: 1000 / seconds,
      avg_hr: hr,
      partial?: false
    }

  defp race(splits, attrs \\ %{}) do
    Map.merge(
      %{
        id: 1,
        local_date: ~D[2026-11-15],
        name: "10 km",
        distance_m: 1000.0 * length(splits),
        elapsed_time_s: splits |> Enum.map(& &1.duration_s) |> Enum.sum(),
        moving_time_s: nil
      },
      attrs
    )
  end

  test "un depart rapide paye en deuxieme moitie est reconnu" do
    splits = [
      split(1, 270),
      split(2, 285),
      split(3, 290),
      split(4, 300),
      split(5, 305, 180),
      split(6, 310, 182)
    ]

    result = Race.analyze(race(splits), splits)

    # 845 s puis 915 s : 8,3 % de plus sur la deuxieme moitie.
    assert_in_delta result.pacing.split, 915 / 845 - 1, 1.0e-9
    assert result.pacing.start > 0.03
    assert {:fast_start, _} = result.verdict
    assert result.pacing.hr_drift > 0
  end

  test "la moitie d'une distance impaire coupe le kilometre du milieu" do
    splits = [split(1, 300), split(2, 300), split(3, 330)]

    result = Race.analyze(race(splits), splits)

    # 1 500 m de chaque cote : 300 + 150 contre 150 + 330.
    assert_in_delta result.pacing.split, 480 / 450 - 1, 1.0e-9
  end

  test "l'ecart a la prediction suit la convention de la calibration" do
    splits = [split(1, 300), split(2, 300)]

    # Couru en 600 s, predit 630 : plus rapide que prevu, ecart positif.
    result = Race.analyze(race(splits), splits, 630.0, 610.0)

    assert_in_delta result.prediction_gap, 0.05, 1.0e-9
    assert result.record?
  end

  test "sans portions, l'allure n'est pas jugee" do
    result = Race.analyze(race([split(1, 300)]), [])

    assert result.pacing == nil
    assert {:unknown, _} = result.verdict
  end
end
