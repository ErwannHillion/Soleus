defmodule Soleus.Coaching.TodayTest do
  use ExUnit.Case, async: true

  alias Soleus.Coaching.{Calendar, Today}

  doctest Calendar
  doctest Today

  # Une semaine du lundi 7 au dimanche 13 decembre, trois seances.
  @weeks [
    %{
      "index" => 1,
      "phase" => "build",
      "start" => "2026-12-07",
      "sessions" => [
        %{"kind" => "long", "duration_s" => 4800, "pace_ms" => 2.9, "load" => 60.0},
        %{"kind" => "intervals", "duration_s" => 3000, "pace_ms" => 3.9, "load" => 55.0},
        %{"kind" => "easy", "duration_s" => 2400, "pace_ms" => 2.9, "load" => 25.0}
      ]
    },
    %{
      "index" => 2,
      "phase" => "taper",
      "start" => "2026-12-14",
      "sessions" => [%{"kind" => "easy", "duration_s" => 1800, "pace_ms" => 2.9, "load" => 18.0}]
    }
  ]

  @race ~D[2026-12-20]

  @paces %{easy: 2.95, interval: 4.0, threshold: 3.6, marathon: 3.3}

  describe "Calendar.entries/2" do
    test "repartit chaque semaine sur ses sept jours, dans l'ordre du plan" do
      entries = Calendar.entries(@weeks, @race)

      assert Enum.map(entries, &{&1.date, &1.kind}) == [
               {~D[2026-12-07], :long},
               {~D[2026-12-09], :intervals},
               {~D[2026-12-11], :easy},
               {~D[2026-12-14], :easy}
             ]
    end
  end

  describe "Calendar.next/3" do
    setup do
      %{entries: Calendar.entries(@weeks, @race)}
    end

    test "la seance du jour est celle posee aujourd'hui", %{entries: entries} do
      assert {:today, %{kind: :intervals}} = Calendar.next(entries, ~D[2026-12-09], %{1 => 1})
    end

    test "un jour sans seance annonce la suivante", %{entries: entries} do
      assert {:later, %{date: ~D[2026-12-09]}} = Calendar.next(entries, ~D[2026-12-08], %{1 => 1})
    end

    test "une seance en retard revient aujourd'hui", %{entries: entries} do
      # Mercredi passe sans fractionne : jeudi, il est toujours du.
      assert {:today, %{kind: :intervals, date: ~D[2026-12-09]}} =
               Calendar.next(entries, ~D[2026-12-10], %{1 => 1})
    end

    test "les seances courues en avance comptent", %{entries: entries} do
      assert {:later, %{kind: :easy, date: ~D[2026-12-11]}} =
               Calendar.next(entries, ~D[2026-12-10], %{1 => 2})
    end

    test "une semaine terminee n'est plus due", %{entries: entries} do
      assert {:today, %{week: 2}} = Calendar.next(entries, ~D[2026-12-14], %{1 => 0})
    end

    test "rien apres la derniere seance", %{entries: entries} do
      assert Calendar.next(entries, ~D[2026-12-18], %{2 => 1}) == :none
    end
  end

  describe "adjust/4" do
    setup do
      entries = Calendar.entries(@weeks, @race)
      %{intervals: Enum.at(entries, 1), long: Enum.at(entries, 0), easy: Enum.at(entries, 2)}
    end

    test "disponibilite bonne : la seance telle que prevue", %{intervals: entry} do
      suggestion = Today.adjust(entry, :ready, :sweet, @paces)

      assert suggestion.status == :as_planned
      assert suggestion.duration_s == 3000
      # L'allure vient de la vitesse critique du jour, pas du plan fige.
      assert suggestion.pace_ms == 4.0
      assert suggestion.reason == nil
    end

    test "disponibilite moyenne : la qualite perd un quart du travail", %{intervals: entry} do
      suggestion = Today.adjust(entry, :moderate, :sweet, @paces)

      assert suggestion.status == :trimmed
      assert suggestion.kind == :intervals
      assert suggestion.duration_s == 2280
      assert suggestion.reason =~ "retire un quart"
    end

    test "disponibilite moyenne : le footing reste tel quel", %{easy: entry} do
      assert %{status: :as_planned} = Today.adjust(entry, :moderate, :sweet, @paces)
    end

    test "disponibilite reduite : la qualite cede la place a un footing", %{intervals: entry} do
      suggestion = Today.adjust(entry, :compromised, :sweet, @paces)

      assert suggestion.status == :swapped
      assert suggestion.kind == :easy
      assert suggestion.duration_s == 2400
      assert suggestion.pace_ms == 2.95
    end

    test "la zone a risque abaisse la disponibilite d'un cran", %{long: entry} do
      suggestion = Today.adjust(entry, :ready, :danger, @paces)

      assert suggestion.status == :trimmed
      assert suggestion.duration_s == 3840
      assert suggestion.reason =~ "zone a risque"
    end

    test "sans modele, reprend l'allure figee du plan", %{intervals: entry} do
      assert %{pace_ms: 3.9} = Today.adjust(entry, :ready, :sweet, %{})
    end

    test "sans mesure de disponibilite, le dit", %{intervals: entry} do
      suggestion = Today.adjust(entry, :unknown, :sweet, @paces)

      assert suggestion.status == :unknown
      assert suggestion.duration_s == 3000
      assert suggestion.reason =~ "Pas de mesure"
    end
  end
end
