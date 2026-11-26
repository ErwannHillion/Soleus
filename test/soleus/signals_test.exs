defmodule Soleus.SignalsTest do
  use ExUnit.Case, async: true

  alias Soleus.Signals

  # Lignes de base plausibles pour cet athlete, reprises des fixtures de sante.
  @baselines %{
    hr_baseline_low: 45,
    hr_baseline_high: 60,
    hrv_baseline_low: 61.0,
    hrv_baseline_high: 104.0
  }

  defp body(extra), do: Map.merge(@baselines, extra)

  describe "readiness/2" do
    test "une bonne nuit et une forme equilibree donnent une disponibilite elevee" do
      readiness =
        Signals.readiness(
          body(%{hrv_overnight: 95.0, resting_hr: 48, sleep_score: 88, sleep_total_s: 27_900}),
          %{tsb: 5.0}
        )

      assert readiness.level == :ready
      assert readiness.score >= 75
      assert readiness.verdict == "Bonne disponibilite"
      assert length(readiness.components) == 4
      assert Enum.all?(readiness.components, &(&1.status == :in_range))
    end

    test "chaque composante est situee sur les lignes de base, pas sur un seuil fixe" do
      # Variabilite sous la fourchette, frequence au repos au-dessus : les deux
      # doivent ressortir en alerte meme si les valeurs brutes sembleraient
      # ordinaires chez un autre athlete.
      readiness =
        Signals.readiness(
          body(%{hrv_overnight: 50.0, resting_hr: 66, sleep_score: 45, sleep_total_s: 19_800}),
          %{tsb: -28.0}
        )

      assert readiness.level == :compromised
      assert readiness.score < 50
      assert readiness.verdict =~ "limitee par"

      hrv = Enum.find(readiness.components, &(&1.key == :hrv))
      resting = Enum.find(readiness.components, &(&1.key == :resting_hr))
      assert hrv.status == :low
      assert resting.status == :low
    end

    test "nomme la composante la plus faible dans le verdict" do
      # Tout va bien sauf le sommeil : le verdict doit le pointer.
      readiness =
        Signals.readiness(
          body(%{hrv_overnight: 95.0, resting_hr: 48, sleep_score: 38, sleep_total_s: 16_200}),
          %{tsb: 2.0}
        )

      assert readiness.verdict =~ "sommeil"
    end

    test "n'agrege que les composantes presentes" do
      readiness = Signals.readiness(%{sleep_score: 80}, nil)

      assert [%{key: :sleep}] = readiness.components
      assert readiness.score == 80
    end

    test "sans aucune mesure, rend une disponibilite inconnue plutot qu'un zero" do
      readiness = Signals.readiness(%{}, nil)

      assert readiness.score == nil
      assert readiness.level == :unknown
      assert readiness.components == []
      assert readiness.verdict =~ "Pas assez"
    end

    test "ignore une mesure dont la ligne de base manque" do
      # Une variabilite sans sa fourchette n'est pas interpretable : la
      # composante est absente, pas devinee.
      readiness = Signals.readiness(%{hrv_overnight: 70.0, sleep_score: 80}, nil)

      refute Enum.any?(readiness.components, &(&1.key == :hrv))
      assert Enum.any?(readiness.components, &(&1.key == :sleep))
    end
  end
end
