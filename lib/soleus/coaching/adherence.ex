defmodule Soleus.Coaching.Adherence do
  @moduledoc """
  Le plan suivi confronte aux seances reellement courues.

  Trois questions par semaine, de la plus grossiere a la plus fine :

    * **le volume** — combien de seances, quelle charge, face au prevu ;
    * **la nature** — les seances courues sont-elles celles prescrites ? Un
      fractionne remplace par un footing compte comme une seance faite, mais
      pas comme une seance respectee. Le type vient de
      `Soleus.Analytics.SessionKind`, qui parle la meme langue que le plan ;
    * **l'intensite des footings** — le travers le plus courant d'un plan
      suivi : courir trop vite les sorties faciles, ce qui en fait de la zone
      grise et entame la fraicheur des seances qui comptent.

  Ce module est pur : il recoit les semaines du plan, les seances et leurs
  types, et ne lit rien en base.
  """

  alias Soleus.Analytics.SessionKind

  # Les types tels qu'ecrits dans la colonne JSON. Une table explicite plutot
  # que `String.to_existing_atom/1` : une valeur inattendue en base ne doit pas
  # pouvoir choisir un atome.
  @kinds %{
    "easy" => :easy,
    "long" => :long,
    "threshold" => :threshold,
    "intervals" => :intervals,
    "race_pace" => :threshold
  }

  # Un footing couru 8 % plus vite que l'allure facile prescrite n'est plus un
  # footing : a 5:30/km prescrit, c'est passer sous 5:06.
  @too_fast_margin 1.08

  @doc """
  Bilan semaine par semaine des semaines commencees, et resume des semaines
  terminees.

  `weeks` vient de `Soleus.Coaching.AdoptedPlan`, `kinds` de
  `Soleus.Analytics.session_kinds/1`.
  """
  @spec compute([map()], [map()], map(), Date.t()) :: map()
  def compute(weeks, activities, kinds, today) do
    rows =
      weeks
      |> Enum.map(&week(&1, activities, kinds, today))
      |> Enum.reject(&(&1.status == :upcoming))

    %{
      weeks: rows,
      summary: summary(Enum.filter(rows, &(&1.status == :done))),
      total: length(weeks)
    }
  end

  defp week(week, activities, kinds, today) do
    start = Date.from_iso8601!(week["start"])
    finish = Date.add(start, 6)
    sessions = week["sessions"] || []

    done =
      Enum.filter(activities, fn activity ->
        Date.compare(activity.local_date, start) != :lt and
          Date.compare(activity.local_date, finish) != :gt
      end)

    planned_kinds = Enum.map(sessions, &Map.get(@kinds, &1["kind"], :easy))
    done_kinds = Enum.map(done, &SessionKind.planned_equivalent(kinds[&1.id] || :easy))
    matched = matched(planned_kinds, done_kinds)

    %{
      index: week["index"],
      label: week["label"],
      phase: week["phase"],
      start: start,
      finish: finish,
      status: status(start, finish, today),
      planned_count: length(sessions),
      done_count: length(done),
      planned_load: week["target_load"] || 0.0,
      done_load: done |> Enum.map(&(&1.load || 0.0)) |> Enum.sum(),
      matched: length(matched),
      missing: planned_kinds -- matched,
      too_fast: too_fast(done, kinds, easy_pace(sessions))
    }
  end

  defp status(start, finish, today) do
    cond do
      Date.compare(start, today) == :gt -> :upcoming
      Date.compare(finish, today) == :lt -> :done
      true -> :current
    end
  end

  # Intersection de deux multi-ensembles : chaque seance courue ne valide
  # qu'une seule seance prevue.
  defp matched(planned, done) do
    {matched, _left} =
      Enum.reduce(planned, {[], done}, fn kind, {matched, left} ->
        if kind in left, do: {[kind | matched], List.delete(left, kind)}, else: {matched, left}
      end)

    Enum.reverse(matched)
  end

  defp easy_pace(sessions) do
    Enum.find_value(sessions, fn session ->
      session["kind"] in ["easy", "long"] and is_number(session["pace_ms"]) and session["pace_ms"]
    end)
  end

  defp too_fast(_done, _kinds, nil), do: 0

  defp too_fast(done, kinds, easy_pace) do
    Enum.count(done, fn activity ->
      kinds[activity.id] in [:easy, :long, :recovery] and is_number(activity.avg_speed_ms) and
        activity.avg_speed_ms > easy_pace * @too_fast_margin
    end)
  end

  defp summary([]), do: nil

  defp summary(weeks) do
    planned = weeks |> Enum.map(& &1.planned_count) |> Enum.sum()
    planned_load = weeks |> Enum.map(& &1.planned_load) |> Enum.sum()

    %{
      weeks: length(weeks),
      planned: planned,
      done: weeks |> Enum.map(&min(&1.done_count, &1.planned_count)) |> Enum.sum(),
      matched: weeks |> Enum.map(& &1.matched) |> Enum.sum(),
      load_ratio:
        if(planned_load > 0,
          do: (weeks |> Enum.map(& &1.done_load) |> Enum.sum()) / planned_load
        ),
      too_fast: weeks |> Enum.map(& &1.too_fast) |> Enum.sum()
    }
  end
end
