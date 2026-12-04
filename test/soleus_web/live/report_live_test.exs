defmodule SoleusWeb.ReportLiveTest do
  use SoleusWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias Soleus.Repo
  alias Soleus.Training.Activity

  doctest Soleus.Report

  defp insert_run(date, minutes) do
    {:ok, started_at} = DateTime.new(date, ~T[07:30:00])

    %Activity{}
    |> Activity.ingest_changeset(%{
      source: "fit_import",
      sport: "run",
      name: "Sortie du #{date.day}",
      started_at: started_at,
      distance_m: minutes * 60 * 2.8,
      moving_time_s: minutes * 60,
      avg_speed_ms: 2.8,
      avg_hr: 150
    })
    |> Repo.insert!()
  end

  test "le bilan de la semaine en cours se rend sur une base vide", %{conn: conn} do
    {:ok, _live, html} = live(conn, ~p"/bilan")

    assert html =~ "en cours"
    assert html =~ "Aucune seance sur la periode"
  end

  test "le bilan d'un mois passe compare au mois precedent", %{conn: conn} do
    insert_run(~D[2026-10-06], 50)
    insert_run(~D[2026-10-20], 100)
    insert_run(~D[2026-09-15], 40)

    {:ok, _live, html} = live(conn, ~p"/bilan?vue=mois&date=2026-10-15")

    assert html =~ "Octobre 2026"
    assert html =~ "Sortie du 20"
    assert html =~ "Sortie longue"
    assert html =~ "+1"
    refute html =~ "Sortie du 15"
  end

  test "le bilan d'une annee se lit mois par mois", %{conn: conn} do
    insert_run(~D[2025-03-10], 40)
    insert_run(~D[2025-03-17], 45)
    insert_run(~D[2025-09-02], 60)
    insert_run(~D[2024-06-01], 30)

    {:ok, live, html} = live(conn, ~p"/bilan?vue=annee&date=2025-05-01")

    assert html =~ "2025"
    assert html =~ "Mois par mois"
    assert html =~ "annee complete"
    assert html =~ "Mars"
    assert html =~ "Sortie du 2"
    refute html =~ "Sortie du 1<"

    html = live |> element("a[aria-label='periode precedente']") |> render_click()
    assert html =~ "2024"
  end

  test "la fleche precedente mene a la semaine d'avant", %{conn: conn} do
    {:ok, live, _html} = live(conn, ~p"/bilan?vue=semaine&date=2026-11-26")

    html =
      live
      |> element("a[aria-label='periode precedente']")
      |> render_click()

    assert html =~ "16 nov. – 22 nov."
  end
end
