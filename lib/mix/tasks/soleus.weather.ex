defmodule Mix.Tasks.Soleus.Weather do
  @shortdoc "Complete les conditions meteo des seances depuis Open-Meteo"

  @moduledoc """
  Lit chez Open-Meteo la temperature, le point de rosee, l'humidite et le vent
  a mi-seance, pour chaque seance qui ne les a pas encore.

      mix soleus.weather          # jusqu'a 200 seances
      mix soleus.weather 500

  Seules une position arrondie au kilometre et une date sortent de la
  machine. Voir `Soleus.Ingest.Weather`.
  """

  use Mix.Task

  require Logger

  alias Soleus.Ingest.Weather

  @requirements ["app.start"]

  @impl Mix.Task
  def run(args) do
    Logger.configure(level: :warning)

    limit =
      case args do
        [raw | _] -> String.to_integer(raw)
        [] -> 200
      end

    Mix.shell().info("#{Weather.backfill(limit)} seance(s) completee(s)")
  end
end
