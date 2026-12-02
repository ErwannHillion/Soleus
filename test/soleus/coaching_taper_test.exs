defmodule Soleus.CoachingTaperTest do
  use ExUnit.Case, async: true

  alias Soleus.Coaching.Taper

  doctest Taper

  @today ~D[2026-12-06]
  @race ~D[2027-01-03]

  # Un athlete a l'equilibre : charge chronique et aigue egales, forme nulle.
  defp seed(level), do: %{date: @today, ctl: level, atl: level}

  # Quatre semaines du lundi 7 decembre au dimanche 3 janvier, jour de course.
  defp weeks(loads_per_week) do
    loads_per_week
    |> Enum.with_index()
    |> Enum.map(fn {loads, i} ->
      %{start: Date.add(~D[2026-12-07], i * 7), loads: loads, done: 0}
    end)
  end

  describe "schedule/3" do
    test "la semaine en cours ne garde que les seances pas encore courues" do
      weeks = [%{start: ~D[2026-12-01], loads: [10.0, 20.0, 30.0], done: 2}]

      # La semaine court du 1er au 7 : il ne reste que demain, qui recoit la
      # seule seance pas encore courue.
      assert Taper.schedule(weeks, @today, @race) == %{~D[2026-12-07] => 30.0}

      # Plus tot dans la semaine, la seance restante tombe sur le premier des
      # jours qui restent.
      assert Taper.schedule(weeks, ~D[2026-12-03], @race) == %{~D[2026-12-04] => 30.0}
    end

    test "le jour de course ne recoit aucune seance" do
      weeks = [%{start: ~D[2026-12-28], loads: List.duplicate(10.0, 7), done: 0}]

      planned = Taper.schedule(weeks, @today, @race)

      refute Map.has_key?(planned, @race)
      assert_in_delta Enum.sum(Map.values(planned)), 70.0, 1.0e-9
    end
  end

  describe "project/3" do
    test "un affutage a moitie de charge fait arriver frais" do
      # 70 par semaine en entretien, soit 10 par jour : l'equilibre de la graine.
      weeks = weeks([[35.0, 35.0], [35.0, 35.0], [35.0, 35.0], [17.5, 17.5]])

      form = Taper.project(seed(10.0), Taper.schedule(weeks, @today, @race), @race)

      assert form.race.date == @race
      assert {:fresh, _} = form.verdict
      assert form.cut == nil
    end

    test "une derniere semaine pleine laisse fatigue, et l'allegement est chiffre" do
      weeks = weeks([[35.0, 35.0], [35.0, 35.0], [35.0, 35.0], [45.0, 45.0]])

      form = Taper.project(seed(10.0), Taper.schedule(weeks, @today, @race), @race)

      assert elem(form.verdict, 0) in [:flat, :tired]
      assert form.cut > 0.2 and form.cut < 1.0
    end

    test "le verdict est relatif a la charge chronique" do
      # Le meme plan, multiplie par dix avec la graine : la forme absolue est
      # dix fois plus grande, le verdict ne bouge pas.
      small = weeks([[35.0, 35.0], [35.0, 35.0], [35.0, 35.0], [17.5, 17.5]])
      large = Enum.map(small, fn w -> %{w | loads: Enum.map(w.loads, &(&1 * 10))} end)

      a = Taper.project(seed(10.0), Taper.schedule(small, @today, @race), @race)
      b = Taper.project(seed(100.0), Taper.schedule(large, @today, @race), @race)

      assert a.verdict == b.verdict
      assert_in_delta a.ratio, b.ratio, 1.0e-9
    end

    test "trois semaines sans courir : trop frais" do
      form = Taper.project(seed(10.0), %{}, @race)

      assert {:stale, _} = form.verdict
    end

    test "sans etat de depart ou course passee, pas de projection" do
      assert Taper.project(nil, %{}, @race) == nil
      assert Taper.project(seed(10.0), %{}, @today) == nil
    end
  end
end
