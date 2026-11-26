defmodule SoleusWeb.DashboardLiveTest do
  use SoleusWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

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

    test "les vues touchees ici se rendent", %{conn: conn} do
      for path <- ~w(/ /predictions) do
        assert {:ok, _live, _html} = live(conn, path)
      end
    end
  end
end
