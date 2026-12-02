defmodule Soleus.Analytics.Workouts do
  @moduledoc """
  Les seances de series qui reviennent, alignees pour suivre la progression
  d'une fois sur l'autre.

  ## Reconnaitre une structure

  Une seance programmee se rejoue a l'identique : la montre en garde les
  tours `active` (voir `Soleus.Training.Lap.work?/1`). Deux familles se
  presentent dans l'historique :

    * **au temps** — huit fois 45 secondes : les durees sont identiques a la
      seconde pres, les distances varient avec l'allure ;
    * **a la distance** — cinq fois 600 metres : c'est l'inverse.

  Le critere qui les separe est donc la regularite : la grandeur prescrite est
  celle qui ne varie pas. Une seance dont ni les durees ni les distances ne
  sont regulieres (pyramide, fartlek) n'a pas de signature et n'est pas
  regroupee — la comparer a une autre n'aurait pas de sens.

  ## Ce qui se compare

  Sur une meme structure, l'allure moyenne des series est la mesure directe de
  la progression. L'ecart entre les dernieres series et les premieres dit si
  l'allure a tenu : une seance commencee trop vite se lit comme une moyenne
  flatteuse et une fin qui s'effondre.
  """

  alias Soleus.Training.Lap

  # Moins de trois series, ce n'est plus une seance de series.
  @min_reps 3

  # Tolerance de regularite, en part de la valeur prescrite. Au temps, la
  # montre coupe a la seconde : 5 % couvrent l'arrondi et l'appui tardif sur
  # le bouton, deux secondes sur 45. A la distance, le GPS mesure 398 ou 405
  # metres pour un tour de piste de 400.
  @time_tolerance 0.05
  @distance_tolerance 0.06

  @type signature :: {:time | :distance, pos_integer(), number()}

  @doc """
  La structure d'une seance : `{:time, 8, 45}`, `{:distance, 6, 400}`, ou
  `nil`.

      iex> laps = for t <- [98.0, 99.0, 101.0, 99.0, 100.0, 98.0],
      ...>   do: %Soleus.Training.Lap{intensity: "active", duration_s: t, distance_m: 400.0}
      iex> Soleus.Analytics.Workouts.signature(laps)
      {:distance, 6, 400}
  """
  @spec signature([Lap.t()]) :: signature() | nil
  def signature(laps) do
    work = Enum.filter(laps, &Lap.work?/1)

    if length(work) >= @min_reps do
      # Une serie de 400 m courue a allure tres reguliere est reguliere sur les
      # deux grandeurs. C'est la moins dispersee, rapportee a sa valeur, qui a
      # ete prescrite : la montre coupe exactement a 400 m ou a 45 s. A
      # egalite, la distance l'emporte : une duree parfaitement constante sur
      # une distance fixe ne se voit qu'a allure de metronome.
      [{:distance, :distance_m, 50}, {:time, :duration_s, 5}]
      |> Enum.map(fn {kind, key, step} -> {kind, key, step, dispersion(work, key)} end)
      |> Enum.filter(fn {kind, _key, _step, d} -> is_number(d) and d <= tolerance(kind) end)
      |> Enum.min_by(&elem(&1, 3), fn -> nil end)
      |> to_signature(work)
    end
  end

  defp to_signature(nil, _work), do: nil

  defp to_signature({kind, key, step, _dispersion}, work),
    do: {kind, length(work), round_to(median(work, key), step)}

  defp tolerance(:time), do: @time_tolerance
  defp tolerance(:distance), do: @distance_tolerance

  # Le plus grand ecart a la mediane, en part de la mediane.
  defp dispersion(work, key) do
    values = Enum.map(work, &Map.get(&1, key))
    middle = median(work, key)

    if Enum.all?(values, &is_number/1) and middle > 0 do
      values |> Enum.map(&abs(&1 - middle)) |> Enum.max() |> Kernel./(middle)
    end
  end

  defp median(work, key) do
    sorted = work |> Enum.map(&Map.get(&1, key)) |> Enum.sort()
    Enum.at(sorted, div(length(sorted), 2))
  end

  defp round_to(value, step), do: max(round(value / step) * step, step)

  @doc """
  Libelle d'une structure.

      iex> Soleus.Analytics.Workouts.label({:time, 8, 45})
      "8 × 45 s"

      iex> Soleus.Analytics.Workouts.label({:time, 5, 180})
      "5 × 3 min"

      iex> Soleus.Analytics.Workouts.label({:distance, 4, 1000})
      "4 × 1 km"
  """
  @spec label(signature()) :: String.t()
  def label({:time, n, s}) when s >= 60 and rem(s, 60) == 0, do: "#{n} × #{div(s, 60)} min"
  def label({:time, n, s}) when s >= 60, do: "#{n} × #{div(s, 60)} min #{rem(s, 60)}"
  def label({:time, n, s}), do: "#{n} × #{s} s"

  def label({:distance, n, m}) when m >= 1000 and rem(m, 1000) == 0,
    do: "#{n} × #{div(m, 1000)} km"

  def label({:distance, n, m}), do: "#{n} × #{m} m"

  @doc """
  Identifiant stable d'une structure, pour l'URL.

      iex> Soleus.Analytics.Workouts.slug({:time, 8, 45})
      "8x45s"
  """
  @spec slug(signature()) :: String.t()
  def slug({:time, n, s}), do: "#{n}x#{s}s"
  def slug({:distance, n, m}), do: "#{n}x#{m}m"

  @doc """
  Mesures d'une seance de series. `nil` si elle n'a pas de structure.
  """
  @spec session(map(), [Lap.t()]) :: map() | nil
  def session(activity, laps) do
    case signature(laps) do
      nil -> nil
      signature -> measure(activity, laps, signature)
    end
  end

  defp measure(activity, laps, signature) do
    work = laps |> Enum.filter(&Lap.work?/1) |> Enum.sort_by(& &1.index)
    speeds = work |> Enum.map(& &1.speed_ms) |> Enum.filter(&is_number/1)
    third = max(div(length(speeds), 3), 1)

    %{
      activity_id: activity.id,
      date: activity.local_date,
      signature: signature,
      speeds: speeds,
      mean_speed_ms: mean(speeds),
      best_speed_ms: Enum.max(speeds, fn -> nil end),
      # Les dernieres series face aux premieres : negatif, l'allure a cede.
      hold: hold(Enum.take(speeds, third), Enum.take(speeds, -third)),
      spread: spread(speeds),
      work_hr: work |> Enum.map(& &1.avg_hr) |> Enum.filter(&is_number/1) |> mean(),
      recovery_hr:
        laps
        |> Enum.filter(&Lap.recovery?/1)
        |> Enum.map(& &1.avg_hr)
        |> Enum.filter(&is_number/1)
        |> mean()
    }
  end

  defp hold(first, last), do: relative(mean(first), mean(last))

  defp relative(a, b) when is_number(a) and is_number(b) and a > 0, do: b / a - 1
  defp relative(_a, _b), do: nil

  # Coefficient de variation des allures : la regularite de la seance.
  defp spread([_, _ | _] = speeds) do
    m = mean(speeds)
    sd = :math.sqrt(Enum.sum(Enum.map(speeds, &((&1 - m) ** 2))) / length(speeds))
    sd / m
  end

  defp spread(_speeds), do: nil

  @doc """
  Regroupe les seances par structure. Seules les structures courues au moins
  deux fois sont rendues : une seance unique n'a rien a quoi se comparer.

  Chaque groupe porte ses seances de la plus ancienne a la plus recente, la
  meilleure, et l'evolution entre la premiere et la derniere.
  """
  @spec group([map()]) :: [map()]
  def group(sessions) do
    sessions
    |> Enum.reject(&is_nil/1)
    |> Enum.group_by(& &1.signature)
    |> Enum.filter(fn {_signature, list} -> length(list) >= 2 end)
    |> Enum.map(fn {signature, list} ->
      list = Enum.sort_by(list, & &1.date, Date)

      ranked =
        list
        |> Enum.filter(&is_number(&1.mean_speed_ms))
        |> Enum.sort_by(& &1.mean_speed_ms, :desc)

      first = List.first(list)
      latest = List.last(list)

      %{
        signature: signature,
        label: label(signature),
        slug: slug(signature),
        sessions: list,
        best: List.first(ranked),
        latest: latest,
        latest_rank: Enum.find_index(ranked, &(&1 == latest)),
        change: relative(first.mean_speed_ms, latest.mean_speed_ms)
      }
    end)
    |> Enum.sort_by(&{-length(&1.sessions), Date.to_gregorian_days(&1.latest.date) * -1})
  end

  defp mean([]), do: nil
  defp mean(values), do: Enum.sum(values) / length(values)
end
