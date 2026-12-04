defmodule Soleus.Analytics.RiskTest do
  use Soleus.DataCase, async: true

  alias Soleus.Analytics.DailyLoad
  alias Soleus.Analytics.Risk
  alias Soleus.Repo
  alias Soleus.Signals

  doctest Risk

  defp days(loads, from \\ ~D[2026-01-01]) do
    loads
    |> Enum.with_index()
    |> Enum.map(fn {load, i} -> %{date: Date.add(from, i), load: load} end)
  end

  describe "series/1" do
    test "une reprise a pleine charge apres une semaine blanche sort de la fenetre" do
      # Six semaines regulieres, une semaine sans courir, puis une semaine
      # chargee : c'est le motif qui revient dans l'historique reel.
      steady = List.duplicate([20.0, 0.0, 15.0, 0.0, 25.0, 0.0, 0.0], 6) |> List.flatten()
      blank = List.duplicate(0.0, 7)
      comeback = [45.0, 0.0, 40.0, 35.0, 0.0, 50.0, 0.0]

      last = (steady ++ blank ++ comeback) |> days() |> Risk.series() |> List.last()

      assert last.acwr > 1.5
      assert Risk.zone(last.acwr) == :danger
    end

    test "une charge reguliere reste dans la fenetre favorable" do
      loads = List.duplicate([20.0, 0.0, 15.0, 0.0, 25.0, 0.0, 10.0], 10) |> List.flatten()
      last = loads |> days() |> Risk.series() |> List.last()

      assert Risk.zone(last.acwr) == :sweet
    end

    test "sans charge chronique, le rapport n'est pas calcule" do
      [first | _] = [5.0, 0.0, 0.0] |> days() |> Risk.series()

      assert first.acwr == nil
    end

    test "la monotonie de Foster est la moyenne sur l'ecart-type de la semaine" do
      last = [10.0, 12.0, 10.0, 12.0, 10.0, 12.0, 10.0] |> days() |> Risk.series() |> List.last()

      mean = 76 / 7
      sd = :math.sqrt((4 * :math.pow(10 - mean, 2) + 3 * :math.pow(12 - mean, 2)) / 7)

      assert_in_delta last.monotony, mean / sd, 1.0e-9
      assert_in_delta last.strain, 76 * mean / sd, 1.0e-6
    end
  end

  describe "summary/1" do
    test "compte la part des jours au-dela de 1,5" do
      rows = [
        %{date: ~D[2026-01-01], acwr: 1.0, monotony: nil},
        %{date: ~D[2026-01-02], acwr: 1.6, monotony: nil},
        %{date: ~D[2026-01-03], acwr: nil, monotony: nil},
        %{date: ~D[2026-01-04], acwr: 1.2, monotony: 2.5}
      ]

      summary = Risk.summary(rows)

      assert_in_delta summary.danger_share, 1 / 3, 1.0e-9
      assert summary.zone == :sweet
      assert summary.monotony_alert
      assert summary.peak.acwr == 1.6
    end
  end

  test "le signal de charge aigue lit le rapport du moteur" do
    today = Date.utc_today()
    loads = List.duplicate(5.0, 60) ++ [90.0, 0.0, 80.0, 0.0, 90.0, 0.0, 10.0]

    for {load, i} <- Enum.with_index(loads) do
      Repo.insert!(%DailyLoad{
        date: Date.add(today, i - length(loads) + 1),
        load: load,
        ctl: 0.0,
        atl: 0.0,
        tsb: 0.0
      })
    end

    assert %{level: :alert} = Enum.find(Signals.all(), &(&1.key == :acwr))
  end
end
