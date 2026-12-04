defmodule Soleus.Training.GearUsage do
  @moduledoc """
  Quelle paire pour quelle seance, et combien de kilometres chacune porte.

  ## Deux sources, dites comme telles

  Garmin ne lie une seance a une paire que si l'athlete l'a fait dans Connect,
  ou si une paire par defaut etait reglee pour le type d'activite — et cette
  regle ne figure pas dans l'export. Sur l'historique present, la seule paire
  connue n'est liee qu'a trois seances sur des dizaines courues depuis sa mise
  en service.

  Une seance sans lien est donc attribuee **par date** quand une seule paire
  etait en service ce jour-la : c'est forcement elle. Quand deux paires se
  chevauchent, rien ne permet de trancher et la seance reste sans paire.
  L'interface distingue les deux sources, pour qu'un kilometrage en partie
  deduit ne passe pas pour un releve.

  Ce module est pur : il recoit les paires, les seances et les liens.
  """

  @type how :: :linked | :dated

  @doc """
  Attribue a chaque seance sa paire. Rend `%{activity_id => {gear_id, how}}`.

      iex> gear = [%{id: 1, kind: "shoes", started_on: ~D[2026-04-16], retired_on: nil}]
      iex> runs = [%{id: 10, local_date: ~D[2026-04-01]}, %{id: 11, local_date: ~D[2026-05-01]}, %{id: 12, local_date: ~D[2026-05-03]}]
      iex> Soleus.Training.GearUsage.attribute(gear, runs, %{12 => 1})
      %{11 => {1, :dated}, 12 => {1, :linked}}
  """
  @spec attribute([map()], [map()], %{integer() => integer()}) :: %{
          integer() => {integer(), how()}
        }
  def attribute(gear, activities, links) do
    shoes = Enum.filter(gear, &(&1.kind == "shoes"))

    Enum.reduce(activities, %{}, fn activity, acc ->
      case Map.fetch(links, activity.id) do
        {:ok, gear_id} -> Map.put(acc, activity.id, {gear_id, :linked})
        :error -> by_date(acc, activity, shoes)
      end
    end)
  end

  defp by_date(acc, activity, shoes) do
    case Enum.filter(shoes, &in_service?(&1, activity.local_date)) do
      [only] -> Map.put(acc, activity.id, {only.id, :dated})
      _none_or_ambiguous -> acc
    end
  end

  defp in_service?(%{started_on: nil}, _date), do: false

  defp in_service?(%{started_on: from, retired_on: to}, date) do
    Date.compare(date, from) != :lt and (is_nil(to) or Date.compare(date, to) != :gt)
  end

  @doc """
  Kilometrage de chaque paire, a partir de l'attribution.
  """
  @spec usage([map()], [map()], map()) :: [map()]
  def usage(gear, activities, attribution) do
    by_gear =
      Enum.group_by(
        for(activity <- activities, Map.has_key?(attribution, activity.id), do: activity),
        fn activity -> attribution |> Map.fetch!(activity.id) |> elem(0) end
      )

    gear
    |> Enum.map(fn item ->
      runs = Map.get(by_gear, item.id, [])
      distance = runs |> Enum.map(&(&1.distance_m || 0.0)) |> Enum.sum()

      linked =
        Enum.count(runs, fn run -> match?({_, :linked}, Map.fetch!(attribution, run.id)) end)

      %{
        gear: item,
        distance_m: distance,
        count: length(runs),
        linked: linked,
        dated: length(runs) - linked,
        last_used: runs |> Enum.map(& &1.local_date) |> Enum.max(Date, fn -> nil end),
        share: if(is_number(item.max_m) and item.max_m > 0, do: distance / item.max_m)
      }
    end)
    |> Enum.sort_by(&{&1.gear.status != "active", -&1.distance_m})
  end
end
