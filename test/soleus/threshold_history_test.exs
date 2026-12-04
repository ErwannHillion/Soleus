defmodule Soleus.ThresholdHistoryTest do
  use Soleus.DataCase, async: true

  alias Soleus.Analytics.{ModelFit, Zones}
  alias Soleus.Repo
  alias Soleus.Training.{Activity, BestEffort}

  setup do
    Repo.insert!(%ModelFit{
      fitted_on: ~D[2026-01-01],
      sport: "run",
      window_days: 90,
      cs_ms: 3.2,
      d_prime_m: 140.0
    })

    :ok
  end

  defp effort(date, speed, hr) do
    {:ok, started_at} = DateTime.new(date, ~T[08:00:00])

    activity =
      %Activity{}
      |> Activity.ingest_changeset(%{
        source: "fit_import",
        sport: "run",
        started_at: started_at,
        distance_m: 8000.0,
        moving_time_s: 2400
      })
      |> Repo.insert!()

    Repo.insert!(%BestEffort{
      activity_id: activity.id,
      kind: "duration",
      duration_s: 1200,
      distance_m: speed * 1200,
      speed_ms: speed,
      avg_hr: hr,
      started_at: started_at
    })
  end

  test "ne retient que les efforts proches de la vitesse critique, par le haut" do
    # Cinq efforts au seuil, frequences de 150 a 180, et deux footings dont la
    # frequence basse tirerait l'estimation vers le bas.
    for {hr, i} <- Enum.with_index([150, 165, 172, 176, 180]) do
      effort(Date.add(~D[2026-03-01], i * 7), 3.15, hr)
    end

    effort(~D[2026-03-03], 2.6, 130)
    effort(~D[2026-03-05], 2.6, 128)

    assert %{threshold_hr: 176, samples: 5, low_hr: 150} =
             Zones.recent_threshold("run", ~D[2026-04-15])

    history = Zones.threshold_history("run", ~D[2026-04-15])
    assert List.last(history).date == ~D[2026-04-15]
    assert List.last(history).threshold_hr == 176
  end

  test "sous cinq efforts, pas d'estimation recente" do
    effort(~D[2026-03-01], 3.15, 170)

    assert Zones.recent_threshold("run", ~D[2026-04-15]) == nil
  end
end
