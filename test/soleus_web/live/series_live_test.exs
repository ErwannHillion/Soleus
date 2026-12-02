defmodule SoleusWeb.SeriesLiveTest do
  use SoleusWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Soleus.Repo
  alias Soleus.Training
  alias Soleus.Training.Activity

  defp workout(days_ago, duration) do
    activity =
      %Activity{}
      |> Activity.ingest_changeset(%{
        source: "fit_import",
        sport: "run",
        name: "Fractionne",
        started_at:
          DateTime.utc_now() |> DateTime.add(-days_ago, :day) |> DateTime.truncate(:second),
        distance_m: 8_000.0,
        moving_time_s: 2_700,
        avg_speed_ms: 3.0
      })
      |> Repo.insert!()

    rows =
      Enum.flat_map(0..4, fn i ->
        [
          %{
            index: 2 * i,
            intensity: "active",
            distance_m: 600.0,
            duration_s: duration * 1.0,
            speed_ms: 600 / duration
          },
          %{
            index: 2 * i + 1,
            intensity: "recovery",
            distance_m: 150.0,
            duration_s: 90.0,
            speed_ms: 150 / 90
          }
        ]
      end)

    Training.insert_laps(activity, rows)
    activity
  end

  test "sans seance repetee, explique ce qui fera apparaitre une structure", %{conn: conn} do
    {:ok, _live, html} = live(conn, ~p"/series")

    assert html =~ "Aucune seance repetee"
  end

  test "aligne les seances d'une meme structure, la plus rapide en tete", %{conn: conn} do
    workout(30, 186)
    best = workout(10, 175)
    workout(2, 180)

    {:ok, _live, html} = live(conn, ~p"/series?structure=5x600m")

    assert html =~ "5 × 600 m"
    assert html =~ "3 seances"
    assert html =~ "2e sur 3"
    assert html =~ "/seance/#{best.id}"
    assert html =~ "card-signal"
  end
end
