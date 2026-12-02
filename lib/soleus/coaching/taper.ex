defmodule Soleus.Coaching.Taper do
  @moduledoc """
  La forme du jour de course, prevue en deroulant le modele de Banister sur
  les charges du plan.

  Le plan fixe une charge par seance, et le moteur sait deja transformer une
  suite de charges quotidiennes en condition, fatigue et forme. Rien de plus
  n'est necessaire pour savoir, des aujourd'hui, si l'affutage prevu fera
  arriver frais : on part de l'etat du jour et on joue les seances restantes.

  ## Ce que le plan ne dit pas : le jour de chaque seance

  Une semaine du plan liste des seances, pas des jours. Elles sont donc
  reparties a intervalles reguliers dans la semaine. L'erreur est faible : la
  forme du jour J depend de la charge des derniers jours a travers une
  constante de sept jours, et deplacer une seance d'un jour la change de
  quelques points au plus.

  ## Le verdict se lit en proportion de la condition

  Les seuils usuels de la forme (+5 a +20) sont des points absolus, penses
  pour des charges chroniques de cinquante a cent. A une charge chronique de
  huit — celle de cet athlete, a deux ou trois sorties par semaine — meme une
  derniere semaine sans courir ne fait pas monter la forme a +5 : le verdict
  absolu condamnerait tout affutage. La forme est donc rapportee a la charge
  chronique, ce qui juge pareil un athlete a 10 et un autre a 100.
  """

  alias Soleus.Analytics.Load

  # Forme visee le jour J, en part de la charge chronique : un dixieme. Une
  # derniere semaine a moitie de charge, l'affutage du plan, donne environ un
  # quart ; une semaine sans courir, pres des deux tiers.
  @fresh_floor 0.10
  @stale_above 0.40
  @tired_below -0.10

  # Sous ce niveau de charge chronique, le rapport n'a plus de sens : il
  # divise par presque rien.
  @min_ctl 1.0

  # L'allegement propose porte sur les sept derniers jours : c'est la que se
  # joue la fatigue aigue, de constante sept jours.
  @last_days 7

  @type week :: %{start: Date.t(), loads: [number()], done: non_neg_integer()}

  @doc """
  Repartit les seances restantes du plan sur les jours a venir.

  `done` est le nombre de seances deja courues dans la semaine en cours : ce
  sont les premieres seances de la semaine qui sont considerees comme faites,
  les suivantes sont reparties sur les jours qui restent. Le jour de course
  n'en recoit aucune — la forme du jour J se lit le matin, avant la course.

      iex> weeks = [%{start: ~D[2026-12-07], loads: [30.0, 40.0], done: 0}]
      iex> Soleus.Coaching.Taper.schedule(weeks, ~D[2026-12-06], ~D[2026-12-31])
      %{~D[2026-12-07] => 30.0, ~D[2026-12-10] => 40.0}
  """
  @spec schedule([week()], Date.t(), Date.t()) :: %{Date.t() => float()}
  def schedule(weeks, today, race_date) do
    Enum.reduce(weeks, %{}, fn week, acc ->
      days =
        week.start
        |> Date.range(Date.add(week.start, 6))
        |> Enum.filter(&(Date.after?(&1, today) and Date.before?(&1, race_date)))

      loads =
        if Date.after?(week.start, today), do: week.loads, else: Enum.drop(week.loads, week.done)

      spread(loads, days, acc)
    end)
  end

  defp spread([], _days, acc), do: acc
  defp spread(_loads, [], acc), do: acc

  defp spread(loads, days, acc) do
    n = length(loads)
    k = length(days)

    loads
    |> Enum.with_index()
    |> Enum.reduce(acc, fn {load, i}, acc ->
      day = Enum.at(days, div(i * k, n))
      Map.update(acc, day, load * 1.0, &(&1 + load))
    end)
  end

  @doc """
  Deroule le modele de l'etat `seed` jusqu'au jour de course.

  `seed` est la derniere ligne de charge connue (`date`, `ctl`, `atl`) ; les
  jours qui la suivent sans seance prevue comptent pour zero. Rend `nil` si
  la course est deja passee ou s'il n'y a pas d'etat de depart.
  """
  @spec project(map() | nil, %{Date.t() => number()}, Date.t()) :: map() | nil
  def project(nil, _planned, _race_date), do: nil

  def project(%{date: from} = seed, planned, race_date) do
    if Date.after?(race_date, from), do: run(seed, planned, race_date)
  end

  defp run(seed, planned, race_date) do
    days = roll(seed, planned, race_date)
    race = List.last(days)

    %{
      days: days,
      race: race,
      ratio: ratio(race),
      verdict: verdict(ratio(race)),
      ctl_now: seed.ctl,
      cut: cut_to_fresh(seed, planned, race_date, ratio(race))
    }
  end

  # La forme du matin rapportee a la charge chronique de la veille, celle dont
  # elle est tiree.
  defp ratio(%{tsb: tsb, ctl: ctl, load: load}) do
    k_ctl = 1.0 - :math.exp(-1.0 / Load.ctl_days())
    previous_ctl = (ctl - load * k_ctl) / (1.0 - k_ctl)

    if previous_ctl >= @min_ctl, do: tsb / previous_ctl
  end

  @doc "Lecture en clair de la forme relative du jour de course."
  @spec verdict(float() | nil) :: {atom(), String.t()}
  def verdict(nil), do: {:unknown, "Pas assez de charge pour juger"}
  def verdict(ratio) when ratio < @tired_below, do: {:tired, "Encore fatigue le jour J"}
  def verdict(ratio) when ratio < @fresh_floor, do: {:flat, "Pas assez frais"}
  def verdict(ratio) when ratio <= @stale_above, do: {:fresh, "Frais le jour J"}
  def verdict(_ratio), do: {:stale, "Trop frais — la condition retombe"}

  defp roll(%{date: from, ctl: ctl, atl: atl}, planned, race_date) do
    from
    |> Date.add(1)
    |> Date.range(race_date)
    |> Enum.map(&%{date: &1, load: Map.get(planned, &1, 0.0)})
    |> Load.banister(%{ctl: ctl, atl: atl})
  end

  # Part de la charge des sept derniers jours a retirer pour arriver frais.
  # `nil` quand ce n'est pas necessaire ; `:not_enough` quand meme une
  # derniere semaine sans aucune seance ne suffit pas — c'est alors toute la
  # fin de cycle qui est trop chargee.
  defp cut_to_fresh(_seed, _planned, _race_date, nil), do: nil
  defp cut_to_fresh(_seed, _planned, _race_date, ratio) when ratio >= @fresh_floor, do: nil

  defp cut_to_fresh(seed, planned, race_date, _tsb) do
    if race_ratio(seed, planned, race_date, 0.0) < @fresh_floor do
      :not_enough
    else
      bisect(seed, planned, race_date, 0.0, 1.0, 20)
    end
  end

  # Le facteur de charge conserve sur les derniers jours, par dichotomie : la
  # forme decroit avec la charge, la fonction est monotone.
  defp bisect(_seed, _planned, _race_date, keep_ok, _keep_ko, 0), do: 1.0 - keep_ok

  defp bisect(seed, planned, race_date, keep_ok, keep_ko, steps) do
    middle = (keep_ok + keep_ko) / 2

    if race_ratio(seed, planned, race_date, middle) >= @fresh_floor,
      do: bisect(seed, planned, race_date, middle, keep_ko, steps - 1),
      else: bisect(seed, planned, race_date, keep_ok, middle, steps - 1)
  end

  defp race_ratio(seed, planned, race_date, keep) do
    window_start = Date.add(race_date, -@last_days)

    scaled =
      Map.new(planned, fn {date, load} ->
        if Date.before?(date, window_start), do: {date, load}, else: {date, load * keep}
      end)

    seed |> roll(scaled, race_date) |> List.last() |> ratio() || 0.0
  end

  @doc "Zone « frais » du jour de course, en part de la charge chronique."
  @spec band() :: {float(), float()}
  def band, do: {@fresh_floor, @stale_above}
end
