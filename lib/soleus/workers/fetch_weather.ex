defmodule Soleus.Workers.FetchWeather do
  @moduledoc """
  Complete les conditions meteo des seances qui ne les ont pas encore. Lance
  apres chaque synchronisation qui a importe une seance.
  """

  use Oban.Worker, queue: :ingestion, max_attempts: 3, unique: [period: 300]

  alias Soleus.Ingest.Weather

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    Weather.backfill(50)
    :ok
  end
end
