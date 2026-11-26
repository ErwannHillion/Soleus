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
end
