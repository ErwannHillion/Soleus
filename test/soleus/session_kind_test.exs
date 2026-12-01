defmodule Soleus.SessionKindTest do
  use ExUnit.Case, async: true

  alias Soleus.Analytics
  alias Soleus.Analytics.SessionKind
  alias Soleus.Training.Lap

  doctest SessionKind

  @cs 3.3

  defp run(minutes, ratio), do: %{moving_time_s: minutes * 60, avg_speed_ms: @cs * ratio}

  defp work(ratio), do: %Lap{intensity: "active", speed_ms: @cs * ratio, duration_s: 60.0}
  defp auto_km, do: %Lap{intensity: "interval", speed_ms: @cs * 0.85, duration_s: 330.0}

  describe "classify/3" do
    test "des series plus rapides que la vitesse critique font un fractionne" do
      laps = [auto_km(), work(1.25), work(1.22), auto_km()]
      assert SessionKind.classify(run(60, 0.88), laps, @cs) == :intervals
    end

    test "des blocs sous la vitesse critique font une seance au seuil" do
      assert SessionKind.classify(run(60, 0.9), [work(0.95), work(0.96)], @cs) == :threshold
    end

    test "les tours automatiques ne font pas une seance a series" do
      assert SessionKind.classify(run(60, 0.86), [auto_km(), auto_km()], @cs) == :easy
    end

    test "un effort continu proche de la vitesse critique est un tempo" do
      assert SessionKind.classify(run(30, 0.99), [], @cs) == :threshold
    end

    test "un effort rapide trop court reste un footing" do
      assert SessionKind.classify(run(15, 1.0), [], @cs) == :easy
    end

    test "une sortie de plus de quatre-vingts minutes est une sortie longue" do
      assert SessionKind.classify(run(130, 0.81), [], @cs) == :long
    end

    test "une sortie courte et lente est une recuperation" do
      assert SessionKind.classify(run(30, 0.72), [], @cs) == :recovery
    end

    test "sans modele, les series restent reconnues et le reste se lit a la duree" do
      assert SessionKind.classify(run(60, 0.9), [work(1.2)], nil) == :intervals
      assert SessionKind.classify(run(90, 0.9), [], nil) == :long
      assert SessionKind.classify(run(45, 0.9), [], nil) == :easy
    end
  end

  describe "cs_on/2" do
    test "prend l'ajustement en vigueur a la date, ou le premier avant l'historique" do
      history = [{~D[2026-01-01], 3.0}, {~D[2026-02-01], 3.1}, {~D[2026-03-01], 3.2}]

      assert Analytics.cs_on(history, ~D[2026-02-15]) == 3.1
      assert Analytics.cs_on(history, ~D[2026-03-01]) == 3.2
      assert Analytics.cs_on(history, ~D[2025-12-01]) == 3.0
      assert Analytics.cs_on([], ~D[2026-02-15]) == nil
    end
  end

  describe "kind_breakdown/2" do
    test "repartit le temps et ignore les seances non classees" do
      activities = [
        %{id: 1, moving_time_s: 3000, distance_m: 9000.0},
        %{id: 2, moving_time_s: 1000, distance_m: 4000.0},
        %{id: 3, moving_time_s: 5000, distance_m: 0.0}
      ]

      rows = Analytics.kind_breakdown(activities, %{1 => :easy, 2 => :intervals})
      by_kind = Map.new(rows, &{&1.kind, &1})

      assert by_kind.easy.count == 1
      assert by_kind.easy.share == 75.0
      assert by_kind.intervals.distance_m == 4000.0
      assert by_kind.long.count == 0
    end
  end

  describe "efficiency_summary/1" do
    test "rend l'allure a frequence de reference en debut et en fin de periode" do
      # Huit sorties a 150 bpm, de plus en plus rapides : 2,80 a 2,94 m/s.
      points =
        for week <- 0..7 do
          speed = 2.8 + week * 0.02

          %{
            date: Date.add(~D[2026-01-05], week * 7),
            activity_id: week,
            ef: speed * 60 / 150,
            avg_hr: 150,
            speed_ms: speed,
            decoupling: 4.0
          }
        end

      summary = Analytics.efficiency_summary(points)

      assert summary.ref_hr == 150
      assert_in_delta summary.start_speed_ms, 2.80, 0.001
      assert_in_delta summary.end_speed_ms, 2.94, 0.001
      assert summary.change_pct > 0
      assert summary.decoupling == 4.0
    end

    test "ne tire pas de tendance de trois sorties" do
      points =
        for day <- [0, 10, 20] do
          %{date: Date.add(~D[2026-01-05], day), activity_id: day, ef: 1.1, avg_hr: 150}
          |> Map.merge(%{speed_ms: 2.75, decoupling: nil})
        end

      summary = Analytics.efficiency_summary(points)

      assert summary.ref_hr == 150
      assert summary.change_pct == nil
      assert summary.decoupling == nil
    end
  end
end
