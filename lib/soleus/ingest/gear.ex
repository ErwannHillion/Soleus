defmodule Soleus.Ingest.Gear do
  @moduledoc """
  L'equipement de l'export RGPD Garmin : `DI-Connect-Fitness/*_gear.json`.

  Le fichier liste les paires (`gearDTOS`) et, a part, les seances liees a
  chacune (`gearActivityDTOs`), par `activityId` Garmin. Cet identifiant n'est
  pas celui des fichiers FIT importes : l'appariement passe, comme pour
  `mix soleus.enrich`, par l'instant de depart lu dans le resume des
  activites du meme export.
  """

  require Logger

  alias Soleus.Repo
  alias Soleus.Training
  alias Soleus.Training.Activity

  # Deux minutes, la tolerance de `mix soleus.enrich`.
  @tolerance_s 120

  @doc """
  Lit le JSON de l'equipement. Rend les paires, au format de
  `Soleus.Training.upsert_gear/1`, et les liens `{gearPk, activityId}`.

      iex> json = [%{"gearDTOS" => [%{"gearPk" => 7, "gearTypeName" => "Shoes", "gearStatusName" => "active", "customMakeModel" => "Kiprun", "dateBegin" => "2026-04-16", "maximumMeters" => 650000.0}], "gearActivityDTOs" => %{"7" => [%{"gearPk" => 7, "activityId" => 42}]}}]
      iex> {[gear], links} = Soleus.Ingest.Gear.parse(json)
      iex> {gear.name, gear.kind, gear.started_on, gear.max_m, links}
      {"Kiprun", "shoes", ~D[2026-04-16], 650000.0, [{"7", 42}]}
  """
  @spec parse(term()) :: {[map()], [{String.t(), integer()}]}
  def parse(json) do
    wrappers = if is_list(json), do: json, else: [json]

    gear =
      for wrapper <- wrappers, dto <- wrapper["gearDTOS"] || [], do: gear_attrs(dto)

    links =
      for wrapper <- wrappers,
          {_pk, rows} <- wrapper["gearActivityDTOs"] || %{},
          row <- rows,
          is_integer(row["activityId"]),
          do: {to_string(row["gearPk"]), row["activityId"]}

    {gear, links}
  end

  defp gear_attrs(dto) do
    %{
      external_id: to_string(dto["gearPk"]),
      name: name(dto),
      kind: kind(dto["gearTypeName"]),
      status: status(dto["gearStatusName"]),
      started_on: date(dto["dateBegin"]),
      retired_on: date(dto["dateEnd"]),
      max_m: number(dto["maximumMeters"])
    }
  end

  defp name(dto) do
    [dto["displayName"], dto["customMakeModel"], dto["modelName"]]
    |> Enum.find(&(is_binary(&1) and &1 != ""))
    |> Kernel.||("Paire sans nom")
  end

  defp kind("Shoes"), do: "shoes"
  defp kind(_other), do: "other"

  defp status("retired"), do: "retired"
  defp status(_active), do: "active"

  defp date(value) when is_binary(value) do
    case Date.from_iso8601(String.slice(value, 0, 10)) do
      {:ok, date} -> date
      _invalid -> nil
    end
  end

  defp date(_value), do: nil

  defp number(value) when is_number(value) and value > 0, do: value * 1.0
  defp number(_value), do: nil

  @doc """
  Importe l'equipement depuis le dossier `DI_CONNECT` d'un export. Rend le
  nombre de paires et de liens poses.
  """
  @spec import_dir(Path.t()) :: {:ok, %{gear: non_neg_integer(), links: non_neg_integer()}}
  def import_dir(dir) do
    fitness = Path.join(dir, "DI-Connect-Fitness")
    {gear, links} = fitness |> Path.join("*_gear.json") |> read_all() |> parse()

    saved = gear |> Enum.flat_map(&save/1) |> Map.new()

    starts = fitness |> Path.join("*_summarizedActivities.json") |> read_all() |> start_times()
    activities = Repo.all(Activity)

    linked =
      Enum.count(links, fn {gear_pk, activity_id} ->
        with gear_id when is_integer(gear_id) <- saved[gear_pk],
             %Activity{id: id} <- find_activity(activities, activity_id, starts[activity_id]) do
          Training.link_gear(id, gear_id, "garmin") == :ok
        else
          _unmatched -> false
        end
      end)

    {:ok, %{gear: map_size(saved), links: linked}}
  end

  # Une paire illisible n'interrompt pas l'import des autres.
  defp save(attrs) do
    case Training.upsert_gear(attrs) do
      {:ok, item} ->
        [{attrs.external_id, item.id}]

      {:error, changeset} ->
        Logger.warning("paire #{attrs.external_id} ignoree : #{inspect(changeset.errors)}")
        []
    end
  end

  defp read_all(pattern) do
    pattern
    |> Path.wildcard()
    |> Enum.map(&(&1 |> File.read!() |> Jason.decode!()))
    |> List.flatten()
  end

  # `activityId` -> instant de depart, depuis le resume. Garmin encapsule la
  # liste dans un objet a une cle, et ecrit l'instant en millisecondes
  # flottantes.
  defp start_times(summaries) do
    for wrapper <- summaries,
        {_key, rows} <- (is_map(wrapper) && wrapper) || %{},
        is_list(rows),
        row <- rows,
        is_integer(row["activityId"]),
        is_number(row["startTimeGmt"]),
        into: %{},
        do: {row["activityId"], DateTime.from_unix!(round(row["startTimeGmt"]), :millisecond)}
  end

  # Une seance importee par l'API porte l'identifiant Garmin ; une seance
  # importee d'un fichier FIT se retrouve par son instant de depart.
  defp find_activity(activities, garmin_id, started_at) do
    external = to_string(garmin_id)

    Enum.find(activities, &(&1.external_id == external)) ||
      (started_at &&
         Enum.find(activities, fn activity ->
           activity.started_at &&
             abs(DateTime.diff(activity.started_at, started_at)) <= @tolerance_s
         end))
  end
end
