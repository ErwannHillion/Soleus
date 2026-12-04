defmodule SoleusWeb.PlanLiveTest do
  use SoleusWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Soleus.Analytics.ModelFit
  alias Soleus.Repo

  # La faisabilite part du dernier ajustement : sans lui, toute evaluation
  # rend « pas assez de donnees », ce qui est correct mais ne teste rien.
  setup do
    Repo.insert!(%ModelFit{
      fitted_on: Date.utc_today(),
      sport: "run",
      window_days: 90,
      cs_ms: 3.2,
      d_prime_m: 140.0,
      r2: 0.99,
      sample_count: 8,
      vdot: 37.4,
      endurance_exponent: 1.06,
      exponent_source: "literature",
      predictions: %{"10000" => 3180.0}
    })

    :ok
  end

  defp set(live, overrides) do
    defaults = %{
      "date" => Date.utc_today() |> Date.add(84) |> Date.to_iso8601(),
      "distance" => "10000",
      "elevation" => "0",
      "target" => ""
    }

    render_change(live, "change", Map.merge(defaults, overrides))
  end

  test "sans temps cible, propose un objectif deduit de la forme", %{conn: conn} do
    {:ok, live, _html} = live(conn, ~p"/plan")

    html = set(live, %{})

    assert html =~ "Objectif retenu" or html =~ "OBJECTIF RETENU" or html =~ "objectif retenu"
    refute html =~ "incomprehensible"
  end

  test "un objectif hors de portee est annonce comme tel, avec le repli", %{conn: conn} do
    {:ok, live, _html} = live(conn, ~p"/plan")

    # Trois minutes sur dix kilometres : impossible pour quiconque.
    html = set(live, %{"target" => "3:00"})

    assert html =~ "Hors de portee"
    # Le plan ne doit pas disparaitre : il vise alors ce qui est atteignable.
    assert html =~ "Les seances"
  end

  test "un temps cible illisible le dit, sans casser la page", %{conn: conn} do
    {:ok, live, _html} = live(conn, ~p"/plan")

    html = set(live, %{"target" => "tres vite"})

    assert html =~ "incomprehensible"
  end

  test "le denivele est converti en distance equivalente", %{conn: conn} do
    {:ok, live, _html} = live(conn, ~p"/plan")

    html = set(live, %{"elevation" => "300"})

    assert html =~ "300 m de denivele"
    assert html =~ "13.0 km"
  end

  test "une date passee ne produit pas de plan", %{conn: conn} do
    {:ok, live, _html} = live(conn, ~p"/plan")

    html = set(live, %{"date" => Date.utc_today() |> Date.add(-7) |> Date.to_iso8601()})

    refute html =~ "Les seances"
  end

  describe "plan suivi" do
    test "suivre le plan l'enregistre, l'abandonner l'efface", %{conn: conn} do
      {:ok, live, html} = live(conn, ~p"/plan")
      refute html =~ "Suivi du plan"

      html = live |> element("button", "Suivre ce plan") |> render_click()

      assert html =~ "Suivi du plan"
      assert html =~ "Suivre celui-ci a la place"
      assert %Soleus.Coaching.AdoptedPlan{} = adopted = Soleus.Coaching.active_plan()
      assert adopted.distance_m == 10_000.0

      assert List.last(adopted.weeks)["start"] |> Date.from_iso8601!() |> Date.add(6) ==
               Date.add(Date.utc_today(), 84)

      html = live |> element("button", "Abandonner") |> render_click()

      refute html =~ "Suivi du plan"
      assert Soleus.Coaching.active_plan() == nil
    end

    test "la forme du jour J est prevue a partir de la charge du jour", %{conn: conn} do
      today = Date.utc_today()

      for offset <- -30..0 do
        Repo.insert!(%Soleus.Analytics.DailyLoad{
          date: Date.add(today, offset),
          load: 10.0,
          ctl: 10.0,
          atl: 10.0,
          tsb: 0.0
        })
      end

      {:ok, live, html} = live(conn, ~p"/plan")
      # Le plan en preparation annonce deja son verdict.
      assert html =~ "le jour J" or html =~ "Pas assez frais" or html =~ "Trop frais"

      html = live |> element("button", "Suivre ce plan") |> render_click()

      assert html =~ "Forme le jour J"
      assert html =~ "taper-chart"
    end

    test "le plan suivi s'exporte en calendrier, et la seance du jour apparait a l'accueil",
         %{conn: conn} do
      assert conn |> get(~p"/plan.ics") |> response(404) =~ "Aucun plan"

      {:ok, live, _html} = live(conn, ~p"/plan")
      html = live |> element("button", "Suivre ce plan") |> render_click()
      assert html =~ "Exporter (.ics)"

      conn = get(build_conn(), ~p"/plan.ics")
      body = response(conn, 200)

      assert ["text/calendar" <> _] = get_resp_header(conn, "content-type")
      assert body =~ "BEGIN:VCALENDAR"
      assert body =~ "SUMMARY:Course · 10 km"
      events = body |> String.split("BEGIN:VEVENT") |> length()
      assert events > 10
      # Aucune ligne au-dela de 75 octets, saut de ligne compris.
      assert body |> String.split("\r\n") |> Enum.all?(&(byte_size(&1) <= 75))

      {:ok, _live, home} = live(build_conn(), ~p"/")
      assert home =~ "Seance du jour"
      assert home =~ "plan suivi →"
    end

    test "un plan suivi survit au rechargement de la page", %{conn: conn} do
      {:ok, live, _html} = live(conn, ~p"/plan")
      live |> element("button", "Suivre ce plan") |> render_click()

      {:ok, _live, html} = live(conn, ~p"/plan")

      assert html =~ "Suivi du plan"
    end
  end
end
