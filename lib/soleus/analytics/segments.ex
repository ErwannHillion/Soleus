defmodule Soleus.Analytics.Segments do
  @moduledoc """
  Les portions de parcours que l'athlete court souvent, et ses temps dessus.

  Strava fait dessiner ses segments a la main. Ici ils se trouvent seuls : un
  coureur qui part toujours de chez lui repasse par les memes rues, et ce sont
  precisement ces kilometres-la qui permettent de comparer deux sorties sans
  dependre du parcours entier.

  ## La detection

  Chaque trace est reechantillonne tous les dix metres le long de sa distance.
  Tous les cinquante metres, on considere le kilometre qui commence la, et on
  le resume par trois cases d'une grille d'environ cent metres : celles de son
  depart, de son milieu et de son arrivee. Deux sorties qui empruntent le meme
  kilometre dans le meme sens produisent la meme cle, aux bords de case pres.

  Les cles partagees par le plus de sorties deviennent des segments, a
  condition de ne pas recouvrir un segment deja retenu : sans ce garde-fou, la
  meme rue sortirait dix fois, decalee de cinquante metres a chaque fois.

  ## Le chronometrage

  La grille ne sert qu'a trouver les segments. Les passages, eux, se mesurent
  au plus pres : une sortie passe sur un segment si elle approche son depart,
  son milieu et son arrivee a moins de 35 metres, dans cet ordre, sur une
  distance proche du kilometre. Une boucle courue trois fois donne trois
  passages.

  Le temps est celui de la montre entre les deux points, pauses comprises : un
  feu rouge pese sur un passage, comme il pese sur la course reelle.
  """

  @step_m 10.0
  @length_m 1000.0
  @stride 5

  # Environ cent metres de cote a la latitude de Paris : un degre de longitude
  # y vaut 73 km, un degre de latitude 111.
  @cell_lat 0.001
  @cell_lon 0.0015

  @min_activities 3
  @max_segments 12
  @match_radius_m 35.0
  @overlap_radius_m 100.0

  @type point :: {float(), number(), float(), float()}
  @type track :: %{activity_id: integer(), date: Date.t(), points: tuple()}

  @doc """
  Prepare le trace d'une seance : un point tous les dix metres de distance,
  sous la forme `{distance, temps, latitude, longitude}`.

  Rend `nil` sans GPS, sans distance ou sur une sortie trop courte pour
  contenir un segment.
  """
  @spec track(integer(), Date.t(), map()) :: track() | nil
  def track(activity_id, date, %{t: t, distance_m: d, lat: lat, lon: lon})
      when is_list(t) and is_list(d) and is_list(lat) and is_list(lon) do
    points =
      [d, t, lat, lon]
      |> Enum.zip()
      |> Enum.reject(fn {dist, time, la, lo} ->
        is_nil(dist) or is_nil(time) or is_nil(la) or is_nil(lo)
      end)
      |> resample()

    if length(points) > round(@length_m / @step_m) do
      %{activity_id: activity_id, date: date, points: List.to_tuple(points)}
    end
  end

  def track(_activity_id, _date, _series), do: nil

  # Le premier point qui franchit chaque marque de dix metres. Les series de
  # la montre sont assez denses — un point par seconde, soit trois metres —
  # pour qu'une interpolation n'ajoute rien.
  defp resample(samples) do
    samples
    |> Enum.reduce({0.0, []}, fn {dist, time, la, lo}, {mark, acc} ->
      if dist >= mark do
        {(Float.floor(dist / @step_m) + 1) * @step_m, [{dist * 1.0, time, la, lo} | acc]}
      else
        {mark, acc}
      end
    end)
    |> elem(1)
    |> Enum.reverse()
  end

  @doc """
  Trouve les segments communs a plusieurs traces et chronometre chaque
  passage. Les segments sont rendus du plus frequente au moins frequente.
  """
  @spec detect([track()]) :: [map()]
  def detect(tracks) do
    span = round(@length_m / @step_m)
    indexed = List.to_tuple(tracks)

    # Chaque cle ne garde qu'une reference — quel trace, quel indice — vers
    # son premier exemple, et non sa geometrie : copier cent points pour des
    # dizaines de milliers de candidats couterait des centaines de megaoctets
    # pour n'en retenir qu'une douzaine.
    {counts, origins} =
      tracks
      |> Enum.with_index()
      |> Enum.reduce({%{}, %{}}, fn {track, t_index}, {counts, origins} ->
        candidates = candidates(track, span)

        counts =
          candidates
          |> Enum.map(&elem(&1, 0))
          |> Enum.uniq()
          |> Enum.reduce(counts, &Map.update(&2, &1, 1, fn n -> n + 1 end))

        origins =
          Enum.reduce(candidates, origins, fn {key, i}, acc ->
            Map.put_new(acc, key, {t_index, i})
          end)

        {counts, origins}
      end)

    counts
    |> Enum.filter(fn {_key, count} -> count >= @min_activities end)
    |> Enum.sort_by(fn {_key, count} -> -count end)
    |> Enum.reduce_while([], fn {key, _count}, accepted ->
      slice = slice(indexed, origins[key], span)

      cond do
        length(accepted) >= @max_segments -> {:halt, accepted}
        overlaps?(slice, accepted) -> {:cont, accepted}
        true -> {:cont, [slice | accepted]}
      end
    end)
    |> Enum.reverse()
    |> Enum.map(&measure(&1, tracks))
    |> Enum.filter(&(&1.activity_count >= @min_activities))
    |> Enum.sort_by(&(-&1.count))
    |> Enum.with_index(1)
    |> Enum.map(fn {segment, id} -> Map.put(segment, :id, id) end)
  end

  defp candidates(%{points: points}, span) do
    last = tuple_size(points) - span - 1

    if last < 0 do
      []
    else
      # Un trou de GPS fait sauter des marques de dix metres : cent points
      # peuvent alors couvrir bien plus d'un kilometre. Ces fenetres-la ne
      # sont pas des candidats.
      for i <- 0..last//@stride,
          start = elem(points, i),
          finish = elem(points, i + span),
          along(start, finish) <= @length_m * 1.02 do
        middle = elem(points, i + div(span, 2))

        {{cell(start), cell(middle), cell(finish)}, i}
      end
    end
  end

  defp along({d0, _t0, _la0, _lo0}, {d1, _t1, _la1, _lo1}), do: d1 - d0

  defp slice(indexed, {t_index, i}, span) do
    points = elem(indexed, t_index).points
    for k <- i..(i + span), do: coordinates(elem(points, k))
  end

  defp cell({_d, _t, lat, lon}), do: {round(lat / @cell_lat), round(lon / @cell_lon)}

  defp coordinates({_d, _t, lat, lon}), do: {lat, lon}

  # Un candidat recouvre un segment retenu quand plus de la moitie de ses
  # points passent a moins de cent metres de lui.
  defp overlaps?(slice, accepted) do
    sampled = Enum.take_every(slice, 10)

    Enum.any?(accepted, fn other ->
      other_sampled = Enum.take_every(other, 5)

      close =
        Enum.count(sampled, fn point ->
          Enum.any?(other_sampled, &(distance(point, &1) <= @overlap_radius_m))
        end)

      close * 2 > length(sampled)
    end)
  end

  defp measure(slice, tracks) do
    start = hd(slice)
    middle = Enum.at(slice, div(length(slice), 2))
    finish = List.last(slice)

    efforts =
      tracks
      |> Enum.flat_map(&passes(&1, start, middle, finish))
      |> Enum.sort_by(& &1.date, Date)

    %{
      geometry: slice |> Enum.take_every(4) |> Enum.map(&Tuple.to_list/1),
      length_m: @length_m,
      heading: heading(start, finish),
      efforts: efforts,
      count: length(efforts),
      activity_count: efforts |> Enum.map(& &1.activity_id) |> Enum.uniq() |> length(),
      best: Enum.min_by(efforts, & &1.time_s, fn -> nil end),
      latest: List.last(efforts)
    }
  end

  # Parcourt le trace a la recherche des approches du depart ; pour chacune,
  # cherche l'arrivee a une distance plausible, en passant par le milieu.
  defp passes(%{points: points} = track, start, middle, finish) do
    size = tuple_size(points)
    scan(points, size, 0, start, middle, finish, track, [])
  end

  defp scan(_points, size, i, _start, _middle, _finish, _track, acc) when i >= size,
    do: Enum.reverse(acc)

  defp scan(points, size, i, start, middle, finish, track, acc) do
    if near?(elem(points, i), start) do
      from = closest(points, size, i, start)

      case arrival(points, size, from, middle, finish) do
        {:ok, to} ->
          {d0, t0, _, _} = elem(points, from)
          {d1, t1, _, _} = elem(points, to)

          effort = %{
            activity_id: track.activity_id,
            date: track.date,
            time_s: t1 - t0,
            distance_m: d1 - d0
          }

          scan(points, size, to + 1, start, middle, finish, track, [effort | acc])

        :none ->
          scan(points, size, from + 1, start, middle, finish, track, acc)
      end
    else
      scan(points, size, i + 1, start, middle, finish, track, acc)
    end
  end

  # Tant que le trace reste dans le rayon du depart, on garde le point le plus
  # proche : c'est la que le chronometre part.
  defp closest(points, size, i, target) do
    i
    |> Stream.iterate(&(&1 + 1))
    |> Stream.take_while(&(&1 < size and near?(elem(points, &1), target)))
    |> Enum.min_by(&distance(coordinates(elem(points, &1)), target))
  end

  # L'arrivee doit tomber entre 85 % et 120 % du kilometre, en distance
  # parcourue : une sortie qui coupe par une autre rue et revient sur
  # l'arrivee n'a pas couru le segment, et un trou de GPS ne doit pas en
  # fabriquer un passage.
  defp arrival(points, size, from, middle, finish) do
    origin = elem(points, from)

    window =
      (from + 1)
      |> Stream.iterate(&(&1 + 1))
      |> Stream.take_while(&(&1 < size and along(origin, elem(points, &1)) <= @length_m * 1.2))
      |> Enum.to_list()

    {before, reachable} =
      Enum.split_with(window, &(along(origin, elem(points, &1)) < @length_m * 0.85))

    with true <- Enum.any?(before, &near?(elem(points, &1), middle)),
         [_ | _] = candidates <- Enum.filter(reachable, &near?(elem(points, &1), finish)) do
      {:ok, Enum.min_by(candidates, &distance(coordinates(elem(points, &1)), finish))}
    else
      _no_arrival -> :none
    end
  end

  defp near?(point, target), do: distance(coordinates(point), target) <= @match_radius_m

  @doc """
  Distance en metres entre deux points, en projection equirectangulaire.

  Exacte a quelques millimetres pres sur un kilometre, ce qui suffit
  largement : la formule de haversine n'apporte rien a cette echelle.
  """
  @spec distance({number(), number()}, {number(), number()}) :: float()
  def distance({lat1, lon1}, {lat2, lon2}) do
    x = (lon2 - lon1) * :math.cos((lat1 + lat2) / 2 * :math.pi() / 180) * 111_320
    y = (lat2 - lat1) * 110_540
    :math.sqrt(x * x + y * y)
  end

  @headings ~w(nord nord-est est sud-est sud sud-ouest ouest nord-ouest)

  defp heading({lat1, lon1}, {lat2, lon2}) do
    x = (lon2 - lon1) * :math.cos(lat1 * :math.pi() / 180)
    y = lat2 - lat1
    degrees = :math.atan2(x, y) * 180 / :math.pi()
    index = round(Float.floor(rem_float(degrees + 22.5, 360.0) / 45)) |> rem(8)
    Enum.at(@headings, index)
  end

  defp rem_float(value, modulus) do
    result = value - Float.floor(value / modulus) * modulus
    if result < 0, do: result + modulus, else: result
  end
end
