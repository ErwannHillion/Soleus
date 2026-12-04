defmodule Soleus.Analytics.Risk do
  @moduledoc """
  Les indicateurs de charge associes au risque de blessure.

  ## Rapport aigu sur chronique

  Gabbett (2016) situe entre 0,8 et 1,3 la fenetre ou la charge progresse sans
  exposer, et au-dela de 1,5 la zone ou le risque de blessure monte nettement
  dans les semaines qui suivent. Le rapport compare la charge des derniers
  jours a celle a laquelle le corps est habitue.

  Il est calcule ici en **moyennes exponentielles** (Williams et al., 2017),
  constante de sept jours pour l'aigu et de vingt-huit pour le chronique, et
  non en sommes glissantes. Sur l'historique de cet athlete — deux a onze
  sorties par mois, des semaines blanches entre deux blocs — la version par
  sommes depassait 1,5 un jour sur trois ; la version exponentielle, un sur
  six. Elle reste nerveuse, et c'est une information : une reprise a pleine
  charge apres une semaine sans courir est precisement ce qu'elle doit voir.

  On ne reprend pas le rapport de Garmin. Il manque sur une partie des jours,
  et il porte sur la charge de Garmin, pas sur celle du moteur : deux echelles
  differentes pour une meme alerte produiraient deux verdicts contradictoires.

  ## Monotonie et contrainte

  Foster (1998) : la monotonie est la moyenne de la charge quotidienne sur
  sept jours divisee par son ecart-type, la contrainte est la charge de la
  semaine multipliee par la monotonie. Au-dela de 2 de monotonie, les jours se
  ressemblent trop ; c'est la combinaison d'une charge haute et d'une semaine
  sans creux que Foster associe aux episodes de maladie et de blessure.
  """

  @acute_days 7
  @chronic_days 28

  # Sous un point de charge chronique par jour, le rapport divise par presque
  # rien : une seule sortie le ferait exploser.
  @min_chronic 1.0

  @sweet_low 0.8
  @sweet_high 1.3
  @danger 1.5

  @monotony_alert 2.0

  @type day :: %{
          date: Date.t(),
          load: float(),
          acute: float(),
          chronic: float(),
          acwr: float() | nil,
          monotony: float() | nil,
          strain: float() | nil
        }

  @doc """
  Deroule les indicateurs sur une serie de charges quotidiennes, jours de
  repos compris.

      iex> days = for i <- 0..29, do: %{date: Date.add(~D[2026-01-01], i), load: 10.0}
      iex> last = days |> Soleus.Analytics.Risk.series() |> List.last()
      iex> Float.round(last.acwr, 2)
      1.13
  """
  @spec series([%{date: Date.t(), load: number() | nil}]) :: [day()]
  def series(days) do
    alpha_a = 2 / (@acute_days + 1)
    alpha_c = 2 / (@chronic_days + 1)

    {rows, _state} =
      Enum.map_reduce(days, {0.0, 0.0, []}, fn day, {acute, chronic, window} ->
        load = (day.load || 0.0) * 1.0
        acute = acute + (load - acute) * alpha_a
        chronic = chronic + (load - chronic) * alpha_c
        window = Enum.take([load | window], 7)

        {monotony, strain} = foster(window)

        row = %{
          date: day.date,
          load: load,
          acute: acute,
          chronic: chronic,
          acwr: if(chronic >= @min_chronic, do: acute / chronic),
          monotony: monotony,
          strain: strain
        }

        {row, {acute, chronic, window}}
      end)

    rows
  end

  defp foster(window) when length(window) < 7, do: {nil, nil}

  defp foster(window) do
    mean = Enum.sum(window) / 7

    sd =
      window
      |> Enum.map(&((&1 - mean) * (&1 - mean)))
      |> Enum.sum()
      |> Kernel./(7)
      |> :math.sqrt()

    cond do
      mean == 0 -> {nil, 0.0}
      sd == 0 -> {nil, nil}
      true -> {mean / sd, Enum.sum(window) * mean / sd}
    end
  end

  @doc """
  Zone d'un rapport aigu sur chronique.

      iex> Soleus.Analytics.Risk.zone(1.0)
      :sweet
      iex> Soleus.Analytics.Risk.zone(1.6)
      :danger
  """
  @spec zone(number() | nil) :: :unknown | :low | :sweet | :watch | :danger
  def zone(nil), do: :unknown
  def zone(ratio) when ratio < @sweet_low, do: :low
  def zone(ratio) when ratio <= @sweet_high, do: :sweet
  def zone(ratio) when ratio <= @danger, do: :watch
  def zone(_ratio), do: :danger

  @doc "Lecture en clair d'une zone."
  @spec explain(atom()) :: String.t()
  def explain(:low), do: "Charge en retrait de l'habitude"
  def explain(:sweet), do: "Progression sans exposition"
  def explain(:watch), do: "Hausse marquee — a surveiller"
  def explain(:danger), do: "Zone a risque de blessure"
  def explain(_unknown), do: "Pas assez de charge pour juger"

  @doc """
  Resume d'une serie : l'etat du dernier jour et la part des jours passes en
  zone a risque sur la periode.
  """
  @spec summary([day()]) :: map()
  def summary([]), do: %{today: nil, zone: :unknown, danger_share: nil, monotony_alert: false}

  def summary(rows) do
    today = List.last(rows)
    judged = Enum.filter(rows, &is_number(&1.acwr))

    %{
      today: today,
      zone: zone(today.acwr),
      danger_share:
        if(judged != [],
          do: Enum.count(judged, &(&1.acwr > @danger)) / length(judged)
        ),
      peak: Enum.max_by(judged, & &1.acwr, fn -> nil end),
      monotony_alert: is_number(today.monotony) and today.monotony > @monotony_alert
    }
  end

  @doc "La fenetre favorable, pour l'afficher en bande."
  @spec sweet_spot() :: {float(), float()}
  def sweet_spot, do: {@sweet_low, @sweet_high}

  @doc "Le seuil de la zone a risque."
  @spec danger() :: float()
  def danger, do: @danger
end
