defmodule SoleusWeb.DashboardLiveTest do
  use SoleusWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias Soleus.Repo
  alias Soleus.Training.{Activity, Stream}

  # Le piege connu du projet : `mix compile` ne detecte pas un `attr` manquant
  # sur un composant, seul le rendu le revele. Ces tests ne verifient donc pas
  # un contenu precis mais que chaque vue se rend sans base de donnees — l'etat
  # d'un poste neuf et de la CI.

  describe "rendu des vues sur une base vide" do
    test "l'accueil affiche la disponibilite du jour", %{conn: conn} do
      {:ok, _live, html} = live(conn, ~p"/")

      assert html =~ "Disponibilite du jour"
      assert html =~ "Seance du jour"
      assert html =~ "construire un plan"
    end

    test "la page predictions affiche la calibration du moteur", %{conn: conn} do
      {:ok, _live, html} = live(conn, ~p"/predictions")

      assert html =~ "Calibration du moteur"
      assert html =~ "Aucune course pour l&#39;instant"
    end

    test "la page predictions liste les courses marquees", %{conn: conn} do
      run = insert_run(Date.add(Date.utc_today(), -5), minutes: 50, avg_hr: 170)
      Soleus.Training.set_race(run, true)

      {:ok, _live, html} = live(conn, ~p"/predictions")

      assert html =~ "1 course"
      assert html =~ "/seance/#{run.id}"
    end

    test "la page foulee presente les dynamiques de course", %{conn: conn} do
      {:ok, _live, html} = live(conn, ~p"/foulee")

      assert html =~ "Dynamiques de course"
    end

    test "la page foulee trace la cadence quand la seance la porte", %{conn: conn} do
      %Activity{}
      |> Activity.ingest_changeset(%{
        source: "fit_import",
        sport: "run",
        started_at: DateTime.utc_now() |> DateTime.truncate(:second),
        distance_m: 10_000.0,
        moving_time_s: 3000,
        avg_cadence: 85.0,
        vertical_oscillation_mm: 92.0,
        stance_time_ms: 240.0,
        step_length_mm: 1180.0,
        vertical_ratio: 7.4
      })
      |> Repo.insert!()

      {:ok, _live, html} = live(conn, ~p"/foulee")

      assert html =~ "Cadence"
      # Cadence stockee par pied, doublee a l'affichage.
      assert html =~ "170"
    end

    test "la carte des parcours affiche son etat vide sans tracé", %{conn: conn} do
      {:ok, _live, html} = live(conn, ~p"/carte")

      assert html =~ "Carte des parcours"
      assert html =~ "Aucun parcours GPS"
    end

    test "la carte des parcours superpose les tracés GPS disponibles", %{conn: conn} do
      activity =
        %Activity{}
        |> Activity.ingest_changeset(%{
          source: "fit_import",
          sport: "run",
          started_at: DateTime.utc_now() |> DateTime.truncate(:second),
          distance_m: 5000.0,
          moving_time_s: 1500
        })
        |> Repo.insert!()

      %Stream{}
      |> Stream.changeset(%{
        activity_id: activity.id,
        series: %{
          t: Enum.to_list(0..300),
          lat: Enum.map(0..300, &(48.85 + &1 * 0.00001)),
          lon: Enum.map(0..300, &(2.35 + &1 * 0.00001))
        }
      })
      |> Repo.insert!()

      {:ok, _live, html} = live(conn, ~p"/carte")

      assert html =~ "phx-hook=\"RouteMap\""
      assert html =~ "1 sortie tracee"
    end

    test "la liste des seances donne le type de chaque course", %{conn: conn} do
      insert_run(Date.add(Date.utc_today(), -3), minutes: 130, avg_hr: 150)

      {:ok, _live, html} = live(conn, ~p"/seances")

      assert html =~ "Types de seance"
      assert html =~ "Sortie longue"
    end

    test "la page forme suit l'efficacite aerobie", %{conn: conn} do
      for days_ago <- [40, 30, 20, 10] do
        insert_run(Date.add(Date.utc_today(), -days_ago), minutes: 50, avg_hr: 150)
      end

      {:ok, _live, html} = live(conn, ~p"/forme")

      assert html =~ "Efficacite aerobie"
      assert html =~ "4 sorties en endurance"
      assert html =~ "allure a 150 bpm"
      assert html =~ "Risque de blessure"
      assert html =~ "Seuil cardiaque"
    end

    test "la page courbe mesure la resistance a la fatigue", %{conn: conn} do
      {:ok, _live, html} = live(conn, ~p"/courbe")

      assert html =~ "Resistance a la fatigue"
      assert html =~ "Aucune sortie de plus d&#39;une heure"
    end

    test "la page corps confronte le score de disponibilite aux sorties", %{conn: conn} do
      {:ok, _live, html} = live(conn, ~p"/corps")

      assert html =~ "Le score de disponibilite tient-il ?"
      assert html =~ "Pas encore assez de sorties a confronter"
    end

    test "toutes les vues du tableau de bord se rendent", %{conn: conn} do
      for path <- ~w(/ /forme /seances /courbe /corps /foulee /carte /compare /predictions) do
        assert {:ok, _live, _html} = live(conn, path)
      end
    end
  end

  defp insert_run(date, opts) do
    {:ok, started_at} = DateTime.new(date, ~T[08:00:00])
    minutes = Keyword.fetch!(opts, :minutes)

    %Activity{}
    |> Activity.ingest_changeset(%{
      source: "fit_import",
      sport: "run",
      started_at: started_at,
      distance_m: minutes * 60 * 2.8,
      moving_time_s: minutes * 60,
      avg_speed_ms: 2.8,
      avg_hr: Keyword.get(opts, :avg_hr)
    })
    |> Repo.insert!()
  end
end
