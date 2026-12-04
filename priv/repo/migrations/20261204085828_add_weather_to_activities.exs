defmodule Soleus.Repo.Migrations.AddWeatherToActivities do
  use Ecto.Migration

  def change do
    alter table(:activities) do
      # Conditions a mi-seance, lues chez Open-Meteo. `weather_fetched_at`
      # distingue « pas encore demande » de « demande, sans reponse ».
      add :weather_temp_c, :float
      add :weather_dew_point_c, :float
      add :weather_humidity_pct, :float
      add :weather_wind_ms, :float
      add :weather_fetched_at, :utc_datetime
    end
  end
end
