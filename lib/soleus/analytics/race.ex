defmodule Soleus.Analytics.Race do
  @moduledoc """
  Lecture d'une course : le resultat, ce que le moteur en attendait, et la
  facon dont l'allure a ete geree.

  ## La gestion de l'allure

  Sur une course, la question n'est pas seulement « combien », mais « comment
  » : le meme temps peut cacher une course reguliere ou un depart trop rapide
  paye dans le dernier tiers. Trois mesures, toutes lues sur les portions
  kilometriques :

    * **le split** — la deuxieme moitie rapportee a la premiere, en temps.
      Positif, on a ralenti ; negatif, on a fini plus vite. Au-dela de 2 %,
      le ralentissement n'est plus du bruit de parcours ;
    * **le depart** — le premier kilometre face a l'allure moyenne. Plus de
      3 % plus vite, suivi d'un split positif, c'est le scenario classique du
      depart trop ambitieux ;
    * **la fin** — le dernier cinquieme face a l'allure moyenne.

  ## Ce que le moteur en attendait

  Le temps predit par le modele ajuste **la veille**, comme pour la
  calibration (`Soleus.Analytics.calibration/1`) : la course ne doit pas
  entrer dans le modele qui la juge.

  Ce module est pur : il recoit les portions et la prediction.
  """

  @even_split 0.02
  @negative_split -0.01
  @fast_start 0.03

  @doc """
  Analyse une course a partir de ses portions kilometriques (voir
  `Soleus.Analytics.Splits.per_kilometer/1`).

  `predicted_s` et `previous_best_s` sont facultatifs.
  """
  @spec analyze(map(), [map()], number() | nil, number() | nil) :: map()
  def analyze(activity, splits, predicted_s \\ nil, previous_best_s \\ nil) do
    time = activity.elapsed_time_s || activity.moving_time_s
    distance = activity.distance_m

    pacing = pacing(splits)

    %{
      activity_id: activity.id,
      date: activity.local_date,
      name: activity.name,
      distance_m: distance,
      time_s: time,
      speed_ms: if(is_number(time) and time > 0 and is_number(distance), do: distance / time),
      predicted_s: predicted_s,
      prediction_gap: gap(time, predicted_s),
      previous_best_s: previous_best_s,
      record?: is_number(previous_best_s) and is_number(time) and time < previous_best_s,
      pacing: pacing,
      verdict: verdict(pacing)
    }
  end

  # Meme convention que la calibration : (predit - couru) / couru. Positif,
  # la course a ete plus rapide que ce que le moteur annoncait.
  defp gap(time, predicted) when is_number(time) and is_number(predicted) and time > 0,
    do: (predicted - time) / time

  defp gap(_time, _predicted), do: nil

  defp pacing(splits) do
    total = splits |> Enum.map(& &1.distance_m) |> Enum.sum()

    if total > 0 and length(splits) >= 2 do
      half = total / 2
      first = time_between(splits, 0, half)
      second = time_between(splits, half, total)
      average = total / time_between(splits, 0, total)
      last_fifth = total * 0.2 / time_between(splits, total * 0.8, total)
      [opening | _] = splits

      %{
        split: if(first > 0, do: second / first - 1),
        start: opening.speed_ms && opening.speed_ms / average - 1,
        finish: last_fifth / average - 1,
        hr_drift: hr_drift(splits, half),
        variability: variability(splits)
      }
    end
  end

  # Le temps passe entre deux distances, en repartissant chaque portion au
  # prorata de la distance qui tombe dans l'intervalle : la moitie d'un 10 km
  # tombe au milieu du cinquieme kilometre.
  defp time_between(splits, from, to) do
    splits
    |> Enum.reduce({0.0, 0.0}, fn split, {start, acc} ->
      finish = start + split.distance_m
      overlap = max(min(finish, to) - max(start, from), 0.0)
      share = if split.distance_m > 0, do: overlap / split.distance_m, else: 0.0
      {finish, acc + split.duration_s * share}
    end)
    |> elem(1)
  end

  defp hr_drift(splits, half) do
    {first, second} =
      splits
      |> Enum.reduce({[], [], 0.0}, fn split, {a, b, start} ->
        if start + split.distance_m / 2 <= half,
          do: {[split | a], b, start + split.distance_m},
          else: {a, [split | b], start + split.distance_m}
      end)
      |> then(fn {a, b, _} -> {a, b} end)

    case {mean_hr(first), mean_hr(second)} do
      {a, b} when is_number(a) and is_number(b) and a > 0 -> b / a - 1
      _missing -> nil
    end
  end

  defp mean_hr(splits) do
    case splits |> Enum.map(& &1.avg_hr) |> Enum.filter(&is_number/1) do
      [] -> nil
      values -> Enum.sum(values) / length(values)
    end
  end

  # Ecart-type des allures des kilometres complets, en part de leur moyenne.
  defp variability(splits) do
    speeds =
      splits
      |> Enum.reject(& &1.partial?)
      |> Enum.map(& &1.speed_ms)
      |> Enum.filter(&is_number/1)

    case speeds do
      [_, _ | _] ->
        m = Enum.sum(speeds) / length(speeds)
        :math.sqrt(Enum.sum(Enum.map(speeds, &((&1 - m) ** 2))) / length(speeds)) / m

      _short ->
        nil
    end
  end

  @doc """
  Lecture en clair de la gestion de l'allure.

      iex> Soleus.Analytics.Race.verdict(%{split: 0.05, start: 0.04})
      {:fast_start, "Depart trop rapide, paye en deuxieme moitie"}

      iex> Soleus.Analytics.Race.verdict(%{split: -0.02, start: 0.0})
      {:negative, "Negative split : deuxieme moitie plus rapide"}
  """
  @spec verdict(map() | nil) :: {atom(), String.t()}
  def verdict(nil), do: {:unknown, "Pas de portions pour juger l'allure"}

  def verdict(%{split: split, start: start})
      when is_number(split) and split > @even_split and is_number(start) and start > @fast_start,
      do: {:fast_start, "Depart trop rapide, paye en deuxieme moitie"}

  def verdict(%{split: split}) when is_number(split) and split > @even_split,
    do: {:positive, "Positive split : ralenti en deuxieme moitie"}

  def verdict(%{split: split}) when is_number(split) and split < @negative_split,
    do: {:negative, "Negative split : deuxieme moitie plus rapide"}

  def verdict(%{split: split}) when is_number(split), do: {:even, "Allure reguliere"}
  def verdict(_pacing), do: {:unknown, "Pas de portions pour juger l'allure"}
end
