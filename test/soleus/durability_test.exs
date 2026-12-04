defmodule Soleus.Analytics.DurabilityTest do
  use ExUnit.Case, async: true

  alias Soleus.Analytics.{Durability, MeanMaximal}

  doctest Durability

  # Une sortie de 80 minutes : une heure a 3 m/s, puis 20 minutes a `late`
  # m/s, frequence cardiaque `hr` sur la fin.
  defp run(late, hr) do
    times = Enum.to_list(0..4800)

    distances =
      Enum.map(times, fn t -> if t <= 3600, do: t * 3.0, else: 10_800 + (t - 3600) * late end)

    hrs = Enum.map(times, fn t -> if t <= 3600, do: 140, else: hr end)

    MeanMaximal.grid(%{t: times, distance_m: distances, hr: hrs})
  end

  test "ne retient que les efforts commences apres une heure" do
    efforts = Durability.late_bests(run(3.4, 170), 3600, [300, 600, 1200])

    assert Enum.map(efforts, & &1.duration_s) == [300, 600, 1200]
    assert Enum.all?(efforts, &(&1.start_s >= 3600))
    assert_in_delta hd(efforts).speed_ms, 3.4, 0.01
    assert hd(efforts).avg_hr == 170
  end

  test "un palier qui ne tient pas dans la partie tardive est ecarte" do
    assert Durability.late_bests(run(3.4, 170), 3600, [7200]) == []
  end

  test "rapporte l'effort tardif au meilleur effort frais" do
    efforts = Durability.late_bests(run(3.4, 175), 3600, [300, 600, 1200])
    fresh = %{300 => 4.0, 600 => 3.8, 1200 => 3.5}

    result = Durability.compare([%{activity: %{id: 1}, efforts: efforts}], fresh, 180)

    assert [_, _, twenty] = result.rows
    assert_in_delta twenty.ratio, 3.4 / 3.5, 0.01
    assert twenty.sustained
    assert {:holds, _} = result.verdict
  end

  test "une fin de sortie en footing ne donne qu'un plancher" do
    efforts = Durability.late_bests(run(2.9, 130), 3600, [300])

    result = Durability.compare([%{activity: %{id: 1}, efforts: efforts}], %{300 => 4.0}, 180)

    assert {:floor, _} = result.verdict
    assert [%{sustained: false}] = result.rows
  end

  test "sans sortie longue, le dit" do
    assert {:unknown, _} = Durability.compare([], %{}, 180).verdict
  end
end
