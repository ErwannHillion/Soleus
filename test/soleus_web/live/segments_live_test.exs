defmodule SoleusWeb.SegmentsLiveTest do
  use SoleusWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias Soleus.Repo
  alias Soleus.Training.{Activity, Stream}

  defp insert_run(id_day, speed) do
    {:ok, started_at} = DateTime.new(Date.add(~D[2026-10-01], id_day), ~T[07:00:00])
    seconds = round(1500 / speed)

    activity =
      %Activity{}
      |> Activity.ingest_changeset(%{
        source: "fit_import",
        sport: "run",
        started_at: started_at,
        distance_m: 1500.0,
        moving_time_s: seconds
      })
      |> Repo.insert!()

    %Stream{}
    |> Stream.changeset(%{
      activity_id: activity.id,
      series: %{
        t: Enum.to_list(0..seconds),
        distance_m: Enum.map(0..seconds, &(&1 * speed)),
        lat: Enum.map(0..seconds, &(48.8656 + &1 * speed / 110_540)),
        lon: Enum.map(0..seconds, fn _ -> 2.3212 end)
      }
    })
    |> Repo.insert!()
  end

  test "sans traces GPS, la page explique ce qu'est un segment", %{conn: conn} do
    {:ok, _live, html} = live(conn, ~p"/segments")

    assert html =~ "Aucun segment pour l&#39;instant"
  end

  test "trois passages sur la meme rue donnent un segment et son record", %{conn: conn} do
    insert_run(1, 3.0)
    insert_run(2, 3.3)
    insert_run(3, 2.8)

    {:ok, _live, html} = live(conn, ~p"/segments")

    assert html =~ "1 km vers le nord"
    assert html =~ "3 passages"
    assert html =~ "phx-hook=\"RouteMap\""
  end
end
