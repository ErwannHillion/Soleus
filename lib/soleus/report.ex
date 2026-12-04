defmodule Soleus.Report do
  @moduledoc """
  Le bilan d'une semaine, d'un mois ou d'une annee : ce qui a ete fait, ce
  qui a change.

  Chaque page du tableau de bord repond a une question sur une periode
  glissante. Le bilan prend le decoupage du calendrier — la semaine du lundi
  au dimanche, le mois civil, l'annee — parce que c'est celui dans lequel on se
  raconte son entrainement, et met chaque chiffre en regard de la periode
  precedente de meme longueur.

  Il ne calcule rien qui lui soit propre : il rassemble ce que les autres
  contextes savent deja, borne a la periode.
  """

  alias Soleus.Analytics
  alias Soleus.Health
  alias Soleus.Training

  @type scope :: :week | :month | :year

  @doc """
  Bornes de la periode qui contient `anchor`, premier et dernier jour inclus.

      iex> Soleus.Report.bounds(:week, ~D[2026-11-26])
      {~D[2026-11-23], ~D[2026-11-29]}
      iex> Soleus.Report.bounds(:month, ~D[2026-02-10])
      {~D[2026-02-01], ~D[2026-02-28]}
      iex> Soleus.Report.bounds(:year, ~D[2026-02-10])
      {~D[2026-01-01], ~D[2026-12-31]}
  """
  @spec bounds(scope(), Date.t()) :: {Date.t(), Date.t()}
  def bounds(:week, anchor) do
    monday = Date.add(anchor, 1 - Date.day_of_week(anchor))
    {monday, Date.add(monday, 6)}
  end

  def bounds(:month, anchor), do: {Date.beginning_of_month(anchor), Date.end_of_month(anchor)}
  def bounds(:year, anchor), do: {Date.new!(anchor.year, 1, 1), Date.new!(anchor.year, 12, 31)}

  @doc """
  Une date de la periode voisine, `step` valant -1 ou 1.

      iex> Soleus.Report.shift(:month, ~D[2026-03-31], -1)
      ~D[2026-02-01]
  """
  @spec shift(scope(), Date.t(), -1 | 1) :: Date.t()
  def shift(:week, anchor, step), do: anchor |> bounds_start(:week) |> Date.add(7 * step)

  def shift(:month, anchor, -1),
    do: anchor |> Date.beginning_of_month() |> Date.add(-1) |> Date.beginning_of_month()

  def shift(:month, anchor, 1), do: anchor |> Date.end_of_month() |> Date.add(1)
  def shift(:year, anchor, step), do: Date.new!(anchor.year + step, 1, 1)

  defp bounds_start(anchor, scope), do: scope |> bounds(anchor) |> elem(0)

  @doc "Rassemble le bilan de la periode qui contient `anchor`."
  @spec build(String.t(), scope(), Date.t()) :: map()
  def build(sport, scope, anchor) do
    {from, to} = bounds(scope, anchor)
    {prev_from, prev_to} = bounds(scope, shift(scope, anchor, -1))
    today = Date.utc_today()

    activities = Training.activities_between(sport, from, to)
    previous = Training.activities_between(sport, prev_from, prev_to)
    kinds = Analytics.session_kinds(activities)

    %{
      scope: scope,
      from: from,
      to: to,
      current?: Date.compare(to, today) != :lt,
      future?: Date.compare(from, today) == :gt,
      activities: activities,
      kinds: kinds,
      totals: totals(activities),
      previous_totals: totals(previous),
      breakdown: Analytics.kind_breakdown(activities, kinds),
      records: Analytics.records_between(sport, from, to),
      model: model(sport, from, Enum.min([to, today], Date)),
      efficiency: %{
        current: mean_efficiency(sport, from, to),
        previous: mean_efficiency(sport, prev_from, prev_to)
      },
      form: Analytics.training_totals(from, to),
      health: Health.averages(from, to),
      previous_health: Health.averages(prev_from, prev_to),
      months: if(scope == :year, do: months(activities, from.year), else: [])
    }
  end

  @doc """
  Les douze mois d'une annee, avec leurs totaux. Un mois sans seance reste
  dans la liste : un creux dans l'annee doit se voir comme un creux.
  """
  @spec months([map()], integer()) :: [map()]
  def months(activities, year) do
    by_month = Enum.group_by(activities, & &1.local_date.month)

    for month <- 1..12 do
      Map.put(totals(Map.get(by_month, month, [])), :month, Date.new!(year, month, 1))
    end
  end

  @doc false
  @spec totals([map()]) :: map()
  def totals(activities) do
    %{
      count: length(activities),
      distance_m: sum(activities, :distance_m),
      moving_time_s: sum(activities, :moving_time_s),
      load: sum(activities, :load),
      elevation_m: sum(activities, :elevation_gain_m)
    }
  end

  defp sum(activities, field) do
    activities |> Enum.map(&(Map.get(&1, field) || 0)) |> Enum.sum()
  end

  # La vitesse critique a l'entree et a la sortie de la periode : la veille du
  # premier jour, et le dernier jour ecoule.
  defp model(sport, from, last) do
    %{
      start: Analytics.fit_on(sport, Date.add(from, -1)),
      finish: Analytics.fit_on(sport, last)
    }
  end

  defp mean_efficiency(sport, from, to) do
    case Analytics.aerobic_efficiency(sport, from, to).points do
      [] -> nil
      points -> points |> Enum.map(& &1.ef) |> Enum.sum() |> Kernel./(length(points))
    end
  end
end
