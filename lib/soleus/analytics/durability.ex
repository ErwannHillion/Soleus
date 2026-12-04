defmodule Soleus.Analytics.Durability do
  @moduledoc """
  Resistance a la fatigue : ce que l'athlete tient encore apres une heure de
  course.

  La vitesse critique et la courbe des meilleurs efforts decrivent un coureur
  frais : chaque effort record est pris la ou il a ete le plus rapide, souvent
  en debut de seance. Sur semi-marathon et au-dela, ce n'est pas ce coureur-la
  qui finit la course. La litterature parle de **durabilite** (Maunder et al.,
  2021) : la part des capacites fraiches qui reste disponible apres un travail
  prolonge.

  ## La mesure

  Pour chaque sortie de plus d'une heure, on cherche les meilleurs efforts de
  cinq, dix et vingt minutes **commences apres la soixantieme minute**. Le
  meilleur de ces efforts tardifs sur la fenetre glissante est rapporte au
  meilleur effort de meme duree, toutes positions confondues, sur la meme
  fenetre. 97 % signifie que l'athlete a su tenir, apres une heure, 97 % de la
  vitesse qu'il tient frais.

  ## La limite, qui est la meme que pour l'exposant d'endurance

  Un effort tardif n'est maximal que si l'athlete a couru vite en fin de
  sortie : une course, une fin progressive. Une sortie longue courue en
  footing jusqu'au bout donne une valeur basse qui mesure l'allure choisie, pas
  la fatigue. La mesure est donc un **plancher**, et chaque palier dit si
  l'effort retenu etait soutenu — frequence cardiaque a au moins 90 % du seuil
  — ou couru en endurance.
  """

  @after_s 3600
  @durations [300, 600, 1200]

  # Paliers de lecture. Ce ne sont pas des seuils publies — la litterature
  # sur la durabilite en course a pied mesure, elle ne note pas — mais une
  # perte de moins de cinq pour cent apres une heure est celle d'un coureur
  # dont l'allure tient sur semi-marathon.
  @holds 0.95
  @erodes 0.90

  @sustained_hr 0.90

  @doc "Debut de la partie tardive d'une sortie, en secondes."
  def after_s, do: @after_s

  @doc "Paliers de duree mesures."
  def durations, do: @durations

  @doc """
  Meilleurs efforts commences apres `after_s` secondes, pour chaque palier qui
  tient dans la partie tardive. `grid` vient de
  `Soleus.Analytics.MeanMaximal.grid/1`.

      iex> distance = List.to_tuple(for t <- 0..4000, do: if(t < 3600, do: t * 3.0, else: 10_800 + (t - 3600) * 3.5))
      iex> [best] = Soleus.Analytics.Durability.late_bests(%{size: 4001, distance: distance, hr_prefix: nil}, 3600, [300])
      iex> {best.duration_s, Float.round(best.speed_ms, 2)}
      {300, 3.5}
  """
  @spec late_bests(map() | nil, non_neg_integer(), [pos_integer()]) :: [map()]
  def late_bests(nil, _after_s, _durations), do: []

  def late_bests(grid, after_s, durations) do
    durations
    |> Enum.filter(&(after_s + &1 < grid.size))
    |> Enum.map(&best_after(grid, after_s, &1))
    |> Enum.reject(&is_nil/1)
  end

  defp best_after(grid, after_s, duration) do
    {covered, start} =
      Enum.reduce(after_s..(grid.size - 1 - duration), {-1.0, after_s}, fn start,
                                                                           {best, _} = acc ->
        covered = elem(grid.distance, start + duration) - elem(grid.distance, start)
        if covered > best, do: {covered, start}, else: acc
      end)

    if covered > 0 do
      %{
        duration_s: duration,
        speed_ms: covered / duration,
        start_s: start,
        avg_hr: window_hr(grid.hr_prefix, start, duration)
      }
    end
  end

  defp window_hr(nil, _start, _duration), do: nil

  defp window_hr(prefix, start, duration) do
    case {elem(prefix, start + duration), elem(prefix, start)} do
      {finish, begin} when is_number(finish) and is_number(begin) ->
        round((finish - begin) / duration)

      _gap ->
        nil
    end
  end

  @doc """
  Confronte les efforts tardifs aux meilleurs efforts frais.

  `late` est une liste de `%{activity, efforts}` ou `efforts` vient de
  `late_bests/3` ; `fresh` associe chaque duree a sa meilleure vitesse sur la
  fenetre ; `threshold_hr` sert a dire si l'effort retenu etait soutenu.
  """
  @spec compare([map()], %{pos_integer() => float()}, integer() | nil) :: map()
  def compare(late, fresh, threshold_hr) do
    rows =
      Enum.flat_map(@durations, fn duration ->
        candidates =
          for %{activity: activity, efforts: efforts} <- late,
              effort <- efforts,
              effort.duration_s == duration,
              do: Map.put(effort, :activity, activity)

        with [_ | _] <- candidates,
             fresh_speed when is_number(fresh_speed) and fresh_speed > 0 <- fresh[duration] do
          best = Enum.max_by(candidates, & &1.speed_ms)

          [
            %{
              duration_s: duration,
              late_speed_ms: best.speed_ms,
              fresh_speed_ms: fresh_speed,
              ratio: min(best.speed_ms / fresh_speed, 1.0),
              activity: best.activity,
              start_s: best.start_s,
              sustained: sustained?(best.avg_hr, threshold_hr),
              avg_hr: best.avg_hr
            }
          ]
        else
          _none -> []
        end
      end)

    %{
      rows: rows,
      runs: length(late),
      verdict: verdict(rows)
    }
  end

  defp sustained?(hr, threshold) when is_number(hr) and is_number(threshold),
    do: hr >= threshold * @sustained_hr

  defp sustained?(_hr, _threshold), do: nil

  # Le verdict se lit sur le palier le plus long qui ait ete couru soutenu :
  # c'est lui qui ressemble le plus a une fin de course. Faute d'effort
  # soutenu, la mesure n'est qu'un plancher et le verdict le dit.
  defp verdict([]), do: {:unknown, "Aucune sortie de plus d'une heure sur la periode"}

  defp verdict(rows) do
    case rows |> Enum.filter(&(&1.sustained == true)) |> List.last() do
      nil -> {:floor, "Aucune fin de sortie courue vite : la mesure n'est qu'un plancher"}
      %{ratio: ratio} when ratio >= @holds -> {:holds, "L'allure tient apres une heure"}
      %{ratio: ratio} when ratio >= @erodes -> {:erodes, "L'allure s'erode apres une heure"}
      _row -> {:drops, "L'allure chute nettement apres une heure"}
    end
  end
end
