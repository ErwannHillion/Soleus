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
    end

    test "la page predictions affiche la calibration du moteur", %{conn: conn} do
      {:ok, _live, html} = live(conn, ~p"/predictions")

      assert html =~ "Calibration du moteur"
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
      assert html =~ "1 sorties tracees"
    end

    test "toutes les vues du tableau de bord se rendent", %{conn: conn} do
      for path <- ~w(/ /forme /seances /courbe /corps /foulee /carte /compare /predictions) do
        assert {:ok, _live, _html} = live(conn, path)
      end
    end
  end
end
