defmodule SoleusWeb.ActivityLiveTest do
  use SoleusWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Soleus.Repo
  alias Soleus.Training
  alias Soleus.Training.{Activity, Stream}

  defp activity(attrs \\ %{}) do
    base = %{
      source: "fit_import",
      sport: "run",
      name: "Fractionne",
      started_at: DateTime.utc_now() |> DateTime.truncate(:second),
      distance_m: 10_000.0,
      moving_time_s: 3000,
      avg_speed_ms: 3.3,
      avg_hr: 150
    }

    %Activity{}
    |> Activity.ingest_changeset(Map.merge(base, attrs))
    |> Repo.insert!()
  end

  defp with_series(activity) do
    series = %{
      t: Enum.to_list(0..600),
      distance_m: Enum.map(0..600, &(&1 * 3.3)),
      speed_ms: Enum.map(0..600, fn _ -> 3.3 end),
      hr: Enum.map(0..600, fn _ -> 150 end),
      lat: Enum.map(0..600, &(48.82 + &1 * 0.00001)),
      lon: Enum.map(0..600, &(2.33 + &1 * 0.00001))
    }

    %Stream{}
    |> Stream.changeset(%{activity_id: activity.id, series: series})
    |> Repo.insert!()

    activity
  end

  defp laps(activity, specs) do
    rows =
      specs
      |> Enum.with_index()
      |> Enum.map(fn {{intensity, distance, duration}, index} ->
        %{
          index: index,
          intensity: intensity,
          distance_m: distance * 1.0,
          duration_s: duration * 1.0,
          speed_ms: distance / duration,
          avg_hr: 150,
          avg_power: 250
        }
      end)

    Training.insert_laps(activity, rows)
    activity
  end

  describe "seance structuree" do
    test "resume les series et distingue les intensites", %{conn: conn} do
      act =
        activity()
        |> with_series()
        |> laps([
          {"warmup", 1000, 360},
          {"active", 400, 100},
          {"recovery", 140, 75},
          {"active", 400, 98},
          {"recovery", 130, 75},
          {"cooldown", 1000, 350}
        ])

      {:ok, _live, html} = live(conn, ~p"/seance/#{act.id}")

      assert html =~ "Seance structuree"
      # Le resume doit regrouper les deux series de quatre cents metres.
      assert html =~ "2 x 400 m"
      assert html =~ "echauffement"
      assert html =~ "recuperation"
    end
  end

  describe "seance repetee" do
    test "renvoie aux seances qui ont rejoue la meme structure", %{conn: conn} do
      reps = fn duration ->
        Enum.flat_map(1..4, fn _ -> [{"active", 400, duration}, {"recovery", 140, 75}] end)
      end

      earlier =
        activity(%{
          started_at: DateTime.add(DateTime.utc_now(), -14, :day) |> DateTime.truncate(:second)
        })

      laps(earlier, reps.(100))
      act = activity() |> with_series() |> laps(reps.(96))

      {:ok, _live, html} = live(conn, ~p"/seance/#{act.id}")

      assert html =~ "4 × 400 m"
      assert html =~ "2e fois sur 2"
      assert html =~ "la plus rapide"
      assert html =~ "/series?structure=4x400m"
    end
  end

  describe "conditions" do
    test "affiche la meteo et l'allure equivalente au frais", %{conn: conn} do
      act =
        activity(%{
          weather_temp_c: 27.0,
          weather_dew_point_c: 19.0,
          weather_humidity_pct: 62.0,
          weather_wind_ms: 3.0
        })

      Training.set_weather(act, %{weather_temp_c: 27.0, weather_dew_point_c: 19.0})

      {:ok, _live, html} = live(conn, ~p"/seance/#{act.id}")

      assert html =~ "Conditions"
      assert html =~ "27 °C"
      assert html =~ "Chaleur penalisante"
      assert html =~ "allure au frais"
    end

    test "sans meteo, le panneau n'apparait pas", %{conn: conn} do
      {:ok, _live, html} = live(conn, ~p"/seance/#{activity().id}")

      refute html =~ "point de rosee"
    end
  end

  describe "chaussures" do
    test "la paire en service est attribuee par date, et se change a la main", %{conn: conn} do
      today = Date.utc_today()

      {:ok, first} =
        Training.upsert_gear(%{
          external_id: "1",
          name: "Kiprun",
          started_on: Date.add(today, -30),
          retired_on: Date.add(today, -1)
        })

      {:ok, second} =
        Training.upsert_gear(%{external_id: "2", name: "Endorphin", started_on: today})

      act = activity() |> with_series()

      {:ok, live, html} = live(conn, ~p"/seance/#{act.id}")
      assert html =~ "paire (par date)"

      html = live |> form("form[phx-change=set_gear]", %{gear: first.id}) |> render_change()

      refute html =~ "paire (par date)"
      assert %{gear: %{id: id}, how: :linked} = Training.gear_of(act)
      assert id == first.id
      refute id == second.id

      {:ok, _live, sessions} = live(conn, ~p"/seances")
      assert sessions =~ "Chaussures"
      assert sessions =~ "Kiprun"
      assert sessions =~ "Endorphin"
    end
  end

  describe "course" do
    test "marquer une seance comme course affiche sa lecture, et la marque se retire", %{
      conn: conn
    } do
      act = activity(%{elapsed_time_s: 3000}) |> with_series()

      {:ok, live, html} = live(conn, ~p"/seance/#{act.id}")
      refute html =~ "Lecture de la course"

      html = live |> element("button", "Marquer comme course") |> render_click()

      assert html =~ "Lecture de la course"
      assert html =~ "aucun modele avant cette date"
      assert Repo.get!(Activity, act.id).race

      html = live |> element("button[phx-click=toggle_race]") |> render_click()

      refute html =~ "Lecture de la course"
      refute Repo.get!(Activity, act.id).race
    end

    test "le type d'evenement Garmin marque la course, sans jamais la demarquer" do
      act = activity()

      Training.apply_summary(act.id, %{"eventTypeId" => 1})
      assert Repo.get!(Activity, act.id).race

      Training.apply_summary(act.id, %{"eventTypeId" => 9})
      assert Repo.get!(Activity, act.id).race
    end
  end

  describe "seance ordinaire" do
    test "les tours automatiques au kilometre ne passent pas pour des series", %{conn: conn} do
      # Garmin marque les tours automatiques `interval`, qui serait tentant a
      # lire comme « serie ». Un footing ne doit pas s'afficher comme une
      # seance structuree.
      act =
        activity(%{name: "Footing"})
        |> with_series()
        |> laps([
          {"interval", 1000, 380},
          {"interval", 1000, 375},
          {"interval", 1000, 378}
        ])

      {:ok, _live, html} = live(conn, ~p"/seance/#{act.id}")

      assert html =~ "Tours"
      refute html =~ "Seance structuree"
      refute html =~ "x 1000 m"
    end
  end

  describe "liaison avec la carte" do
    test "les points de survol portent leur instant", %{conn: conn} do
      act = activity() |> with_series()

      {:ok, _live, html} = live(conn, ~p"/seance/#{act.id}")

      # Sans cet instant, la carte ne peut pas placer son curseur a l'endroit
      # survole sur le graphique. Les guillemets du JSON sont echappes par
      # HEEx puisqu'il voyage dans un attribut.
      assert html =~ ~r/&quot;t&quot;:\d+/
    end

    test "le trace porte l'instant de chaque point", %{conn: conn} do
      act = activity() |> with_series()

      {:ok, _live, html} = live(conn, ~p"/seance/#{act.id}")

      assert html =~ ~r/data-track="\[\[[\d.]+,[\d.]+,\d+\]/
    end
  end

  describe "details" do
    test "le panneau disparait quand la montre n'a rien enregistre", %{conn: conn} do
      act = activity() |> with_series()

      {:ok, _live, html} = live(conn, ~p"/seance/#{act.id}")

      # Un bloc de tirets n'apprend rien et prend la place d'autre chose.
      refute html =~ "oscillation verticale"
    end

    test "n'affiche que les graphiques dont la serie existe", %{conn: conn} do
      # Une montre d'entree de gamme n'enregistre ni puissance ni dynamiques
      # de course. Un graphique vide ne dirait rien et prendrait la place.
      act = activity() |> with_series()

      {:ok, _live, html} = live(conn, ~p"/seance/#{act.id}")

      assert html =~ "Allure"
      assert html =~ "Frequence cardiaque"
      refute html =~ "Longueur de foulee"
      refute html =~ "Temps de contact au sol"
    end

    test "affiche les dynamiques de course quand elles existent", %{conn: conn} do
      act = activity() |> with_series()

      Training.update_metrics(act, %{
        avg_power: 250,
        normalized_power: 265,
        vertical_oscillation_mm: 95.1,
        stance_time_ms: 254.0,
        step_length_mm: 1073.1,
        aerobic_effect: 3.3
      })

      {:ok, _live, html} = live(conn, ~p"/seance/#{act.id}")

      assert html =~ "oscillation verticale"
      assert html =~ "temps de contact"
      assert html =~ "250 W"
      assert html =~ "effet d&#39;entrainement"
    end

    test "l'allure corrigee de la pente apparait quand Garmin la fournit", %{conn: conn} do
      act = activity() |> with_series()
      Training.update_metrics(act, %{grade_adjusted_speed_ms: 3.4})

      {:ok, _live, html} = live(conn, ~p"/seance/#{act.id}")

      assert html =~ "allure corrigee"
    end
  end

  describe "allure corrigee de la pente" do
    test "est ignoree quand Garmin n'a pas de donnee d'altitude" do
      # Sans altimetre actif, Garmin renseigne quand meme le champ avec une
      # valeur sans signification : sur l'historique reel, des corrections de
      # trente pour cent sur du plat.
      act = activity()

      Training.apply_summary(act.id, %{
        "avgSpeed" => 0.283,
        "avgGradeAdjustedSpeed" => 0.1875,
        "elevationGain" => 0.0
      })

      assert Repo.get!(Activity, act.id).grade_adjusted_speed_ms == nil
    end

    test "est retenue quand le denivele existe et que le rapport est plausible" do
      act = activity()

      Training.apply_summary(act.id, %{
        "avgSpeed" => 0.283,
        "avgGradeAdjustedSpeed" => 0.2855,
        "elevationGain" => 4761.0
      })

      corrigee = Repo.get!(Activity, act.id).grade_adjusted_speed_ms

      # Le rapport, sans unite, s'applique a la vitesse du fichier FIT. Le
      # resume n'emploie pas la meme echelle que le FIT, donc reprendre sa
      # valeur telle quelle donnerait une allure dix fois trop lente.
      assert_in_delta corrigee, 3.3 * (0.2855 / 0.283), 0.001
    end
  end
end
