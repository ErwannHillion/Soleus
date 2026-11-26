defmodule Soleus.AnalyticsTest do
  use ExUnit.Case, async: true

  doctest Soleus.Analytics.Pace
  doctest Soleus.Analytics.Regression
  doctest Soleus.Analytics.Vdot

  alias Soleus.Analytics

  describe "modele de progression amorti" do
    @model %{weekly_gain: 0.0085, tau_weeks: 12.0}

    test "le rythme de depart est celui de la premiere semaine" do
      assert_in_delta Analytics.cumulative_gain(@model, 1), 0.0085, 0.0005
    end

    test "le gain ralentit et reste sous le plateau" do
      plateau = 0.0085 * 12.0
      gains = Enum.map([4, 8, 12, 52, 520], &Analytics.cumulative_gain(@model, &1))

      assert gains == Enum.sort(gains)
      assert Enum.all?(gains, &(&1 <= plateau))
      assert Analytics.cumulative_gain(@model, 4) > Analytics.cumulative_gain(@model, 8) / 2
    end

    test "weeks_for_gain inverse exactement cumulative_gain" do
      for weeks <- [1.0, 6.0, 11.2, 30.0] do
        gain = Analytics.cumulative_gain(@model, weeks)
        assert_in_delta Analytics.weeks_for_gain(@model, gain), weeks, 1.0e-9
      end
    end

    test "un ecart au dela du plateau ne se date pas" do
      assert Analytics.weeks_for_gain(@model, 0.0085 * 12.0) == nil
      assert Analytics.weeks_for_gain(@model, 0.2) == nil
    end

    test "un ecart nul ou negatif est deja atteint" do
      assert Analytics.weeks_for_gain(@model, 0.0) == 0.0
      assert Analytics.weeks_for_gain(@model, -0.01) == 0.0
    end

    test "le repli generique progresse en ligne droite" do
      linear = %{weekly_gain: 0.001, tau_weeks: :infinity}

      assert_in_delta Analytics.cumulative_gain(linear, 62), 0.062, 1.0e-9
      assert_in_delta Analytics.weeks_for_gain(linear, 0.062), 62.0, 1.0e-9
    end
  end

  describe "back-test du moteur (backtest/2)" do
    test "confronte un record a la prediction du modele de la veille" do
      efforts = [
        %{distance_m: 5000.0, duration_s: 1450, local_date: ~D[2025-06-10], activity_id: 7}
      ]

      fits = [
        %{fitted_on: ~D[2025-06-09], predictions: %{"5000" => 1500.0}}
      ]

      assert [point] = Analytics.backtest(efforts, fits)
      assert point.predicted_s == 1500.0
      assert point.actual_s == 1450.0
      # Predit plus lent que couru : erreur positive, le moteur sous-estimait.
      assert_in_delta point.error, (1500.0 - 1450.0) / 1450.0, 1.0e-9
      assert point.activity_id == 7
    end

    test "ne garde que les efforts qui etaient des records a l'instant ou ils sont courus" do
      efforts = [
        %{distance_m: 5000.0, duration_s: 1500, local_date: ~D[2025-06-02], activity_id: 1},
        # Plus lent que le record du moment : un kilometre tranquille, ignore.
        %{distance_m: 5000.0, duration_s: 1550, local_date: ~D[2025-06-09], activity_id: 2},
        %{distance_m: 5000.0, duration_s: 1480, local_date: ~D[2025-06-16], activity_id: 3}
      ]

      fits = [
        %{fitted_on: ~D[2025-06-15], predictions: %{"5000" => 1490.0}},
        %{fitted_on: ~D[2025-06-08], predictions: %{"5000" => 1495.0}},
        %{fitted_on: ~D[2025-06-01], predictions: %{"5000" => 1520.0}}
      ]

      points = Analytics.backtest(efforts, fits)

      # Du plus recent au plus ancien, et l'effort non maximal est absent.
      assert Enum.map(points, & &1.date) == [~D[2025-06-16], ~D[2025-06-02]]
      assert Enum.map(points, & &1.activity_id) == [3, 1]
    end

    test "ignore un record anterieur au premier ajustement, faute de modele a confronter" do
      efforts = [
        %{distance_m: 5000.0, duration_s: 1500, local_date: ~D[2025-05-01], activity_id: 1}
      ]

      fits = [
        %{fitted_on: ~D[2025-06-01], predictions: %{"5000" => 1500.0}}
      ]

      assert Analytics.backtest(efforts, fits) == []
    end
  end
end
