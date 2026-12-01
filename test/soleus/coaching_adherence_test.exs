defmodule Soleus.CoachingAdherenceTest do
  use ExUnit.Case, async: true

  alias Soleus.Coaching.Adherence

  doctest Soleus.Coaching.Plan, only: [week_start: 3]

  @easy_pace 2.75

  defp session(kind), do: %{"kind" => kind, "pace_ms" => @easy_pace, "load" => 30.0}

  defp week(index, start, kinds, target_load \\ 100.0) do
    %{
      "index" => index,
      "label" => "Base",
      "phase" => "base",
      "start" => Date.to_iso8601(start),
      "target_load" => target_load,
      "sessions" => Enum.map(kinds, &session/1)
    }
  end

  defp run(id, date, speed, load \\ 30.0),
    do: %{id: id, local_date: date, avg_speed_ms: speed, load: load}

  @monday ~D[2026-11-02]

  test "une semaine terminee compte les seances faites, respectees et la charge" do
    weeks = [week(1, @monday, ~w(easy intervals long))]

    activities = [
      run(1, ~D[2026-11-03], 2.7),
      run(2, ~D[2026-11-05], 2.8),
      run(3, ~D[2026-11-08], 2.6)
    ]

    kinds = %{1 => :easy, 2 => :easy, 3 => :long}

    %{weeks: [row], summary: summary} =
      Adherence.compute(weeks, activities, kinds, ~D[2026-11-20])

    assert row.status == :done
    assert row.done_count == 3
    # Le fractionne a ete remplace par un footing : fait, mais pas respecte.
    assert row.matched == 2
    assert row.missing == [:intervals]
    assert row.done_load == 90.0
    assert summary.planned == 3
    assert summary.matched == 2
    assert_in_delta summary.load_ratio, 0.9, 0.001
  end

  test "un footing couru bien plus vite que l'allure facile est signale" do
    weeks = [week(1, @monday, ~w(easy easy))]
    # 3,1 m/s contre 2,75 prescrits : 13 % plus vite.
    activities = [run(1, ~D[2026-11-03], 3.1), run(2, ~D[2026-11-05], 2.8)]
    kinds = %{1 => :easy, 2 => :easy}

    %{weeks: [row]} = Adherence.compute(weeks, activities, kinds, ~D[2026-11-20])

    assert row.too_fast == 1
  end

  test "l'allure course prescrite se valide par une seance au seuil" do
    weeks = [week(1, @monday, ~w(race_pace))]
    activities = [run(1, ~D[2026-11-04], 3.3)]

    %{weeks: [row]} = Adherence.compute(weeks, activities, %{1 => :threshold}, ~D[2026-11-20])

    assert row.matched == 1
    assert row.missing == []
  end

  test "les semaines a venir sont ecartees, la semaine en cours n'entre pas au resume" do
    weeks = [week(1, @monday, ~w(easy)), week(2, Date.add(@monday, 7), ~w(easy))]

    result = Adherence.compute(weeks, [], %{}, ~D[2026-11-04])

    assert [%{status: :current}] = result.weeks
    assert result.summary == nil
    assert result.total == 2
  end
end
