defmodule Soleus.Analytics.SessionKind do
  @moduledoc """
  Le type d'une seance, deduit de ses mesures et non de son nom.

  Les noms ne disent rien sur cet historique : Garmin les forme a partir de la
  ville — « Paris Course a pied » couvre aussi bien un footing qu'un tempo — et
  « Copie de fractionner » designe un fractionne annule au bout de deux series
  comme un fractionne complet.

  ## Les cinq types

  Ce sont ceux du plan d'entrainement (`Soleus.Coaching.Plan`), plus la
  recuperation, pour que plan et realise se comparent sans table de
  correspondance :

    * `:intervals` — des tours de travail (`active`) courus au-dessus de la
      vitesse critique ;
    * `:threshold` — des tours de travail plus lents que la vitesse critique,
      ou un effort continu proche d'elle (tempo, course) ;
    * `:long` — une sortie d'au moins quatre-vingts minutes ;
    * `:recovery` — courte et franchement lente ;
    * `:easy` — tout le reste : le footing.

  ## Pourquoi la vitesse critique de la seance

  Une allure se juge par rapport a la forme **du moment**. Classer un tempo de
  l'an dernier avec la vitesse critique d'aujourd'hui en ferait un footing des
  que l'athlete a progresse. L'appelant passe donc la vitesse critique ajustee
  a la date de la seance.

  Les seuils sont des choix de terrain, verifies sur l'historique : les series
  de fractionne y tournent entre 1,08 et 1,36 fois la vitesse critique du
  moment, les sorties continues entre 0,81 et 1,03.
  """

  alias Soleus.Training.Lap

  @type kind :: :recovery | :easy | :long | :threshold | :intervals

  # Les series plus rapides que la vitesse critique relevent du fractionne ; en
  # dessous, ce sont des blocs au seuil.
  @interval_ratio 1.0

  # Un effort continu a 97 % de la vitesse critique ou plus, sur au moins
  # vingt minutes, n'est plus un footing : c'est un tempo, ou une course. Le
  # seuil est haut parce que la vitesse critique tiree de l'entrainement est
  # prudente : rapportees a elle, les sorties continues de cet historique
  # s'etalent de 0,81 a 1,03, et 0,94 en classait le tiers en tempo.
  @tempo_ratio 0.97
  @tempo_min_s 1200

  @long_min_s 4800

  @recovery_ratio 0.78
  @recovery_max_s 2700

  @kinds [:easy, :long, :threshold, :intervals, :recovery]

  @doc """
  Classe une seance.

  `activity` porte au moins `moving_time_s` et `avg_speed_ms` ; `laps` sont ses
  tours ; `cs_ms` la vitesse critique du moment, ou `nil` quand aucun modele
  n'etait encore ajuste — on ne classe alors que sur la duree et les tours.

      iex> Soleus.Analytics.SessionKind.classify(%{moving_time_s: 3600, avg_speed_ms: 2.8}, [], 3.4)
      :easy
      iex> Soleus.Analytics.SessionKind.classify(%{moving_time_s: 5400, avg_speed_ms: 2.8}, [], 3.4)
      :long
  """
  @spec classify(map(), [Lap.t()], number() | nil) :: kind()
  def classify(activity, laps, cs_ms) do
    case Enum.filter(laps, &Lap.work?/1) do
      [] -> continuous(activity, cs_ms)
      work -> structured(work, activity, cs_ms)
    end
  end

  defp structured(work, activity, cs_ms) when is_number(cs_ms) and cs_ms > 0 do
    case work |> Enum.map(& &1.speed_ms) |> Enum.reject(&is_nil/1) do
      [] -> continuous(activity, cs_ms)
      speeds -> if mean(speeds) / cs_ms >= @interval_ratio, do: :intervals, else: :threshold
    end
  end

  # Sans modele, des tours de travail suffisent a dire « seance a series » ; on
  # ne peut seulement pas trancher entre fractionne et seuil.
  defp structured(_work, _activity, _cs_ms), do: :intervals

  defp continuous(%{moving_time_s: time} = activity, cs_ms) when is_number(time) do
    ratio = ratio(activity, cs_ms)

    cond do
      is_number(ratio) and ratio >= @tempo_ratio and time >= @tempo_min_s -> :threshold
      time >= @long_min_s -> :long
      is_number(ratio) and ratio < @recovery_ratio and time < @recovery_max_s -> :recovery
      true -> :easy
    end
  end

  defp continuous(_activity, _cs_ms), do: :easy

  defp ratio(%{avg_speed_ms: speed}, cs_ms)
       when is_number(speed) and is_number(cs_ms) and cs_ms > 0,
       do: speed / cs_ms

  defp ratio(_activity, _cs_ms), do: nil

  defp mean(values), do: Enum.sum(values) / length(values)

  @doc "Les types, dans l'ordre d'affichage."
  @spec kinds() :: [kind()]
  def kinds, do: @kinds

  @doc "Libelle lisible d'un type."
  @spec label(kind()) :: String.t()
  def label(:easy), do: "Footing"
  def label(:long), do: "Sortie longue"
  def label(:threshold), do: "Seuil / tempo"
  def label(:intervals), do: "Fractionne"
  def label(:recovery), do: "Recuperation"

  @doc """
  Le type d'une seance, ramene a ceux qu'un plan prescrit.

  Le plan ne prescrit pas de recuperation : un footing tres lent compte pour
  un footing.
  """
  @spec planned_equivalent(kind()) :: kind()
  def planned_equivalent(:recovery), do: :easy
  def planned_equivalent(kind), do: kind
end
