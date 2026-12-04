defmodule Soleus.WeatherTest do
  use Soleus.DataCase, async: true

  alias Soleus.Analytics.Heat
  alias Soleus.Ingest.Weather
  alias Soleus.Repo
  alias Soleus.Training.{Activity, Stream}

  doctest Heat
  doctest Weather

  defp hourly(temp, dew) do
    %{
      "hourly" => %{
        "time" => for(h <- 0..23, do: "2026-07-01T#{String.pad_leading("#{h}", 2, "0")}:00"),
        "temperature_2m" => List.duplicate(temp, 24),
        "dew_point_2m" => List.duplicate(dew, 24),
        "relative_humidity_2m" => List.duplicate(60, 24),
        "wind_speed_10m" => List.duplicate(2.5, 24)
      }
    }
  end

  defp run(gps?) do
    activity =
      %Activity{}
      |> Activity.ingest_changeset(%{
        source: "fit_import",
        sport: "run",
        started_at: ~U[2026-07-01 07:00:00Z],
        elapsed_time_s: 3600,
        distance_m: 10_000.0,
        moving_time_s: 3600,
        avg_speed_ms: 2.78
      })
      |> Repo.insert!()

    series =
      if gps?,
        do: %{t: [0, 1], lat: [nil, 48.8566789], lon: [nil, 2.3522219]},
        else: %{t: [0, 1], hr: [120, 121]}

    %Stream{} |> Stream.changeset(%{activity_id: activity.id, series: series}) |> Repo.insert!()
    activity
  end

  test "lit l'heure du milieu de la seance, a une position arrondie au kilometre" do
    test_pid = self()

    Req.Test.stub(Weather, fn conn ->
      send(test_pid, {:request, conn.host, conn.query_params})
      Req.Test.json(conn, hourly(24.0, 17.0))
    end)

    activity = run(true)

    assert :ok = Weather.complete(activity)
    assert_received {:request, "archive-api.open-meteo.com", params}
    assert params["latitude"] == "48.86"
    assert params["longitude"] == "2.35"
    assert params["start_date"] == "2026-07-01"

    stored = Repo.get!(Activity, activity.id)
    assert stored.weather_temp_c == 24.0
    assert stored.weather_dew_point_c == 17.0
    assert stored.weather_fetched_at
  end

  test "une seance recente passe par la prevision, l'archive n'etant pas encore publiee" do
    test_pid = self()

    Req.Test.stub(Weather, fn conn ->
      send(test_pid, {:host, conn.host})
      Req.Test.json(conn, hourly(10.0, 5.0))
    end)

    assert {:ok, _} = Weather.fetch(48.85, 2.35, ~U[2026-07-01 08:00:00Z], ~D[2026-07-03])
    assert_received {:host, "api.open-meteo.com"}
  end

  test "une seance sans GPS est marquee pour ne pas etre redemandee" do
    activity = run(false)

    assert :no_position = Weather.complete(activity)
    assert Repo.get!(Activity, activity.id).weather_fetched_at
    assert Weather.backfill() == 0
  end

  @tag :capture_log
  test "une panne du service ne marque pas la seance" do
    Req.Test.stub(Weather, fn conn -> Plug.Conn.send_resp(conn, 503, "indisponible") end)
    activity = run(true)

    assert {:error, {:unexpected_status, 503}} = Weather.complete(activity)
    assert is_nil(Repo.get!(Activity, activity.id).weather_fetched_at)
  end

  describe "Heat" do
    test "le point de rosee pese autant que la temperature" do
      assert Heat.penalty(30.0, 5.0) < Heat.penalty(30.0, 22.0)
      assert Heat.penalty(8.0, 7.0) == 0.0
    end

    test "au-dela de la table, le cout plafonne et la lecture deconseille l'effort" do
      assert Heat.penalty(38.0, 28.0) == 0.10
      assert Heat.explain(0.10, Heat.index(38.0, 28.0)) =~ "Trop chaud"
    end
  end
end
