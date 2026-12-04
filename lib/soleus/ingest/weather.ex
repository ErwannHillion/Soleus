defmodule Soleus.Ingest.Weather do
  @moduledoc """
  Les conditions d'une seance, lues chez Open-Meteo.

  Open-Meteo est gratuit, sans cle, et sert l'historique horaire depuis 1940.
  Deux points d'entree : l'archive, complete mais publiee avec quelques jours
  de retard, et la prevision, qui couvre aussi les trois derniers mois. Une
  seance de moins d'une semaine passe par la seconde.

  ## Ce qui sort de la machine

  Une position et une date. La position est **arrondie au centieme de
  degre**, environ un kilometre : assez pour la meteo, qui se resout a
  plusieurs kilometres, pas assez pour retrouver un domicile a partir du
  depart d'une sortie.

  On retient l'heure la plus proche du **milieu** de la seance : c'est la que
  la chaleur pese, et une sortie longue commencee a l'aube finit souvent au
  soleil.
  """

  require Logger

  import Ecto.Query

  alias Soleus.Config
  alias Soleus.Repo
  alias Soleus.Training
  alias Soleus.Training.Activity

  @archive_url "https://archive-api.open-meteo.com/v1/archive"
  @forecast_url "https://api.open-meteo.com/v1/forecast"

  # L'archive est publiee avec environ cinq jours de retard.
  @archive_delay_days 7

  @hourly "temperature_2m,dew_point_2m,relative_humidity_2m,wind_speed_10m"

  @type conditions :: %{
          weather_temp_c: float() | nil,
          weather_dew_point_c: float() | nil,
          weather_humidity_pct: float() | nil,
          weather_wind_ms: float() | nil
        }

  @doc """
  Conditions a l'instant `at`, a la position donnee.
  """
  @spec fetch(float(), float(), DateTime.t(), Date.t()) :: {:ok, conditions()} | {:error, term()}
  def fetch(lat, lon, at, today \\ Date.utc_today()) do
    date = DateTime.to_date(at)

    url =
      if Date.diff(today, date) > @archive_delay_days, do: @archive_url, else: @forecast_url

    params = [
      latitude: Float.round(lat * 1.0, 2),
      longitude: Float.round(lon * 1.0, 2),
      start_date: Date.to_iso8601(date),
      end_date: Date.to_iso8601(date),
      hourly: @hourly,
      timezone: "GMT",
      wind_speed_unit: "ms"
    ]

    [url: url, params: params, receive_timeout: 20_000]
    |> Keyword.merge(Config.weather_req_options())
    |> Req.get()
    |> case do
      {:ok, %{status: 200, body: body}} -> parse(body, at)
      {:ok, %{status: status}} -> {:error, {:unexpected_status, status}}
      {:error, reason} -> {:error, {:transport, reason}}
    end
  end

  @doc """
  Extrait l'heure la plus proche de `at` d'une reponse horaire.

      iex> body = %{"hourly" => %{"time" => ["2026-07-01T07:00", "2026-07-01T08:00"], "temperature_2m" => [18.0, 21.5], "dew_point_2m" => [12.0, 13.0], "relative_humidity_2m" => [68, 58], "wind_speed_10m" => [2.0, 3.1]}}
      iex> Soleus.Ingest.Weather.parse(body, ~U[2026-07-01 07:50:00Z])
      {:ok, %{weather_temp_c: 21.5, weather_dew_point_c: 13.0, weather_humidity_pct: 58.0, weather_wind_ms: 3.1}}
  """
  @spec parse(map(), DateTime.t()) :: {:ok, conditions()} | {:error, term()}
  def parse(%{"hourly" => %{"time" => [_ | _] = times} = hourly}, at) do
    index =
      times
      |> Enum.with_index()
      |> Enum.min_by(fn {time, _i} -> abs(DateTime.diff(hour(time), at)) end)
      |> elem(1)

    {:ok,
     %{
       weather_temp_c: value(hourly, "temperature_2m", index),
       weather_dew_point_c: value(hourly, "dew_point_2m", index),
       weather_humidity_pct: value(hourly, "relative_humidity_2m", index),
       weather_wind_ms: value(hourly, "wind_speed_10m", index)
     }}
  end

  def parse(_body, _at), do: {:error, :no_hourly_data}

  defp hour(time) do
    case NaiveDateTime.from_iso8601(time <> ":00") do
      {:ok, naive} -> DateTime.from_naive!(naive, "Etc/UTC")
      _invalid -> ~U[1970-01-01 00:00:00Z]
    end
  end

  defp value(hourly, key, index) do
    case hourly[key] do
      values when is_list(values) ->
        case Enum.at(values, index) do
          number when is_number(number) -> number * 1.0
          _missing -> nil
        end

      _absent ->
        nil
    end
  end

  @doc """
  Complete les seances qui n'ont pas encore leurs conditions, les plus
  recentes d'abord. Une seance sans GPS est marquee comme demandee pour ne
  pas etre reprise a chaque passage.

  Rend le nombre de seances completees.
  """
  @spec backfill(pos_integer()) :: non_neg_integer()
  def backfill(limit \\ 200) do
    from(a in Activity,
      where: is_nil(a.weather_fetched_at) and not is_nil(a.started_at),
      order_by: [desc: a.started_at],
      limit: ^limit
    )
    |> Repo.all()
    |> Enum.count(&(complete(&1) == :ok))
  end

  @doc "Lit et enregistre les conditions d'une seance."
  @spec complete(Activity.t()) :: :ok | :no_position | {:error, term()}
  def complete(%Activity{} = activity) do
    case start_position(activity) do
      nil ->
        Training.set_weather(activity, %{})
        :no_position

      {lat, lon} ->
        middle = DateTime.add(activity.started_at, div(activity.elapsed_time_s || 0, 2))

        case fetch(lat, lon, middle) do
          {:ok, conditions} ->
            Training.set_weather(activity, conditions)
            :ok

          {:error, reason} ->
            # On ne marque pas la seance : une panne passagere du service ne
            # doit pas la priver de meteo pour toujours.
            Logger.warning("meteo de la seance #{activity.id} : #{inspect(reason)}")
            {:error, reason}
        end
    end
  end

  defp start_position(activity) do
    case Training.load_series(activity) do
      %{lat: lats, lon: lons} when is_list(lats) and is_list(lons) ->
        lats
        |> Enum.zip(lons)
        |> Enum.find(fn {lat, lon} -> is_number(lat) and is_number(lon) end)

      _no_gps ->
        nil
    end
  end
end
