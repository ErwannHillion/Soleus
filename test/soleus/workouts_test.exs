defmodule Soleus.WorkoutsTest do
  use ExUnit.Case, async: true

  alias Soleus.Analytics.Workouts
  alias Soleus.Training.Lap

  doctest Workouts

  defp lap(index, intensity, distance, duration, hr \\ 170) do
    %Lap{
      index: index,
      intensity: intensity,
      distance_m: distance * 1.0,
      duration_s: duration * 1.0,
      speed_ms: distance / duration,
      avg_hr: hr
    }
  end

  # Des series courues au temps : les durees sont fixes, les distances suivent
  # l'allure.
  defp timed(distances, duration \\ 45) do
    distances
    |> Enum.with_index()
    |> Enum.flat_map(fn {d, i} ->
      [lap(2 * i, "active", d, duration), lap(2 * i + 1, "recovery", 120, 75, 150)]
    end)
  end

  describe "signature/1" do
    test "des durees identiques font une seance au temps, quelles que soient les distances" do
      assert Workouts.signature(timed([190, 205, 180, 198, 185, 176, 200, 188])) ==
               {:time, 8, 45}
    end

    test "des durees qui varient mais des distances fixes font une seance a la distance" do
      laps =
        for {t, i} <- Enum.with_index([173, 186, 180, 186, 187]), do: lap(i, "active", 600, t)

      assert Workouts.signature(laps) == {:distance, 5, 600}
    end

    test "une pyramide n'a pas de signature" do
      laps =
        for {d, i} <- Enum.with_index([200, 400, 800, 400, 200]), do: lap(i, "active", d, d / 4)

      assert Workouts.signature(laps) == nil
    end

    test "les kilometres automatiques d'un footing ne sont pas des series" do
      laps = for i <- 0..5, do: lap(i, "interval", 1000, 360)

      assert Workouts.signature(laps) == nil
    end
  end

  describe "session/2" do
    test "la tenue compare le dernier tiers des series au premier" do
      session =
        Workouts.session(
          %{id: 1, local_date: ~D[2026-11-02]},
          timed([200, 200, 190, 190, 180, 180])
        )

      # 4,0 m/s au debut, 4,0 x 0,9 a la fin : l'allure a cede de 10 %.
      assert_in_delta session.hold, -0.10, 1.0e-9
      assert session.recovery_hr == 150.0
    end
  end

  describe "group/1" do
    test "regroupe par structure, ecarte les structures courues une seule fois" do
      # Au temps, les distances varient d'une serie a l'autre.
      distances = [180, 184, 176, 182, 179, 181, 177, 181]
      a = Workouts.session(%{id: 1, local_date: ~D[2026-10-01]}, timed(distances))

      b =
        Workouts.session(
          %{id: 2, local_date: ~D[2026-11-01]},
          timed(Enum.map(distances, &(&1 * 1.1)))
        )

      single =
        Workouts.session(%{id: 3, local_date: ~D[2026-11-05]}, timed(List.duplicate(250, 6), 60))

      assert [group] = Workouts.group([b, a, single, nil])

      assert group.label == "8 × 45 s"
      assert Enum.map(group.sessions, & &1.activity_id) == [1, 2]
      assert group.best.activity_id == 2
      assert group.latest_rank == 0
      assert_in_delta group.change, 0.10, 1.0e-9
    end
  end
end
