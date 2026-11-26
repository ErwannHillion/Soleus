defmodule SoleusWeb.DashboardLiveTest do
  use SoleusWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias Soleus.Repo
  alias Soleus.Training.Activity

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

    test "les vues touchees ici se rendent", %{conn: conn} do
      for path <- ~w(/ /predictions /foulee) do
        assert {:ok, _live, _html} = live(conn, path)
      end
    end
  end
end
