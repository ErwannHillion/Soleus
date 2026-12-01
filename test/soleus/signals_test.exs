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

  describe "readiness_pairs/3 et readiness_verdict/1" do
    # Seize sorties tous les trois jours. Une sur deux suit une bonne nuit et
    # va 5 % plus loin par battement : un score qui dit vrai doit le voir.
    setup do
      dates = for i <- 0..15, do: Date.add(~D[2026-03-02], i * 3)

      points =
        dates
        |> Enum.with_index()
        |> Enum.map(fn {date, i} ->
          %{date: date, activity_id: i, ef: if(rem(i, 2) == 0, do: 1.05, else: 1.0)}
        end)

      wellness =
        dates
        |> Enum.with_index()
        |> Enum.map(fn {date, i} ->
          good? = rem(i, 2) == 0

          body(%{
            date: date,
            hrv_overnight: if(good?, do: 100.0, else: 58.0),
            resting_hr: if(good?, do: 46, else: 62),
            sleep_score: if(good?, do: 90, else: 45)
          })
        end)

      loads = Enum.map(dates, &%{date: Date.add(&1, -1), tsb: 0.0})

      %{points: points, wellness: wellness, loads: loads}
    end

    test "rapproche le score du matin de l'ecart d'efficacite", ctx do
      pairs = Signals.readiness_pairs(ctx.points, ctx.wellness, ctx.loads)

      # Les trois premieres sorties n'ont pas de reference sur six semaines.
      assert length(pairs) == 13
      assert Enum.all?(pairs, &is_integer(&1.score))

      check = Signals.readiness_verdict(pairs)

      assert check.verdict == :confirmed
      assert check.correlation > 0.9

      ready = Enum.find(check.bands, &(&1.level == :ready))
      assert ready.count > 0
      assert ready.mean_residual > 0
    end

    test "une mesure manquante reprend celle de la veille, pas au-dela de trois jours", ctx do
      [first | _] = ctx.wellness
      gap = Date.add(first.date, 5)
      point = %{date: gap, activity_id: 99, ef: 1.0}
      history = for d <- 1..3, do: %{date: Date.add(gap, -6 * d), activity_id: d, ef: 1.0}

      assert Signals.readiness_pairs(history ++ [point], [first], []) == []
    end

    test "rend un verdict d'attente sous dix sorties" do
      assert %{verdict: :insufficient, samples: 0} = Signals.readiness_verdict([])
    end
  end
end
