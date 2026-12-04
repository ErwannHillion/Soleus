defmodule Soleus.Coaching.Calendar do
  @moduledoc """
  Le plan suivi pose sur un calendrier.

  Une semaine du plan liste des seances, pas des jours. Elles sont reparties a
  intervalles reguliers sur les sept jours de la semaine, dans l'ordre du
  plan, et le jour de course n'en recoit aucune. C'est la regle qu'emploie
  `Soleus.Coaching.Taper` pour prevoir la forme du jour J : la seance du jour
  et l'export du calendrier s'y tiennent, pour que les trois lectures parlent
  des memes jours.
  """

  # Les types tels qu'ecrits dans la colonne JSON. Une table explicite plutot
  # que `String.to_existing_atom/1` : une valeur inattendue en base ne doit pas
  # pouvoir choisir un atome.
  @kinds %{
    "easy" => :easy,
    "long" => :long,
    "threshold" => :threshold,
    "intervals" => :intervals,
    "race_pace" => :race_pace
  }

  @phases %{"base" => :base, "build" => :build, "peak" => :peak, "taper" => :taper}

  @type entry :: %{
          date: Date.t(),
          week: pos_integer(),
          week_start: Date.t(),
          position: non_neg_integer(),
          phase: atom(),
          kind: atom(),
          duration_s: integer(),
          pace_ms: float() | nil,
          load: float()
        }

  @doc """
  Repartit `items` sur `days`, dans l'ordre : le i-eme de n tombe sur le jour
  `div(i * k, n)` des k jours disponibles.

      iex> Soleus.Coaching.Calendar.spread([:a, :b], [~D[2026-12-07], ~D[2026-12-08], ~D[2026-12-09], ~D[2026-12-10]])
      [{~D[2026-12-07], :a}, {~D[2026-12-09], :b}]
  """
  @spec spread([term()], [Date.t()]) :: [{Date.t(), term()}]
  def spread([], _days), do: []
  def spread(_items, []), do: []

  def spread(items, days) do
    n = length(items)
    k = length(days)

    items
    |> Enum.with_index()
    |> Enum.map(fn {item, i} -> {Enum.at(days, div(i * k, n)), item} end)
  end

  @doc """
  Toutes les seances du plan suivi, datees. `weeks` est la colonne JSON de
  `Soleus.Coaching.AdoptedPlan`.
  """
  @spec entries([map()], Date.t()) :: [entry()]
  def entries(weeks, race_date) do
    Enum.flat_map(weeks, fn week ->
      start = Date.from_iso8601!(week["start"])

      days =
        start
        |> Date.range(Date.add(start, 6))
        |> Enum.filter(&Date.before?(&1, race_date))

      (week["sessions"] || [])
      |> Enum.with_index()
      |> spread(days)
      |> Enum.map(fn {date, {session, position}} ->
        entry(date, week, start, position, session)
      end)
    end)
  end

  defp entry(date, week, start, position, session) do
    %{
      date: date,
      week: week["index"],
      week_start: start,
      position: position,
      phase: Map.get(@phases, week["phase"], :build),
      kind: Map.get(@kinds, session["kind"], :easy),
      duration_s: session["duration_s"] || 0,
      pace_ms: session["pace_ms"],
      load: session["load"] || 0.0
    }
  end

  @doc """
  La prochaine seance a courir, a partir de `today`.

  Dans la semaine en cours, les `done` premieres seances sont considerees
  comme faites, quel que soit le jour ou elles l'ont ete. Une seance dont le
  jour est passe sans avoir ete courue reste due : elle revient aujourd'hui
  plutot que de disparaitre. Rend `{:today, entry}`, `{:later, entry}` ou
  `:none` quand le plan est termine.
  """
  @spec next([entry()], Date.t(), %{pos_integer() => non_neg_integer()}) ::
          {:today, entry()} | {:later, entry()} | :none
  def next(entries, today, done_by_week) do
    pending =
      Enum.reject(entries, fn entry ->
        if Date.diff(today, entry.week_start) in 0..6,
          do: entry.position < Map.get(done_by_week, entry.week, 0),
          else: Date.before?(entry.date, today)
      end)

    case pending do
      [] -> :none
      [first | _] -> if Date.after?(first.date, today), do: {:later, first}, else: {:today, first}
    end
  end
end
