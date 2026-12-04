defmodule Soleus.Coaching.Today do
  @moduledoc """
  La seance du jour : celle du plan suivi, ajustee a l'etat du matin.

  Le plan a ete fige le jour de son adoption ; la disponibilite et le rapport
  aigu sur chronique se lisent chaque matin. Ce module croise les deux, avec
  une regle simple et dite en clair plutot qu'un score de plus.

  ## La regle

  **Disponibilite bonne** : la seance telle que prevue.

  **Disponibilite moyenne** : on garde l'intensite et on retire du volume — un
  quart du travail pour une seance de qualite, un cinquieme d'une sortie
  longue. Les footings restent tels quels. C'est l'ajustement usuel quand le
  corps n'est qu'a moitie pret : la seance garde son effet, la fatigue
  ajoutee baisse.

  **Disponibilite reduite** : la qualite cede la place a un footing court, la
  sortie longue est ramenee a un footing, et le footing est raccourci. Une
  seance dure sur un corps qui n'a pas recupere coute plus qu'elle ne
  rapporte.

  Un rapport aigu sur chronique en zone a risque abaisse la disponibilite d'un
  cran : bonne devient moyenne, moyenne devient reduite. Sans mesure de
  disponibilite, la seance reste telle que prevue et la carte le dit.

  Les allures sont recalculees sur la vitesse critique du jour, sauf l'allure
  course, qui vient de l'objectif.
  """

  alias Soleus.Coaching.Plan

  @quality [:threshold, :intervals, :race_pace]

  # Bornes du footing de remplacement : assez pour faire circuler, pas assez
  # pour ajouter de la fatigue.
  @swap_max_s 40 * 60
  @short_easy_s 30 * 60

  @type suggestion :: %{
          status: :as_planned | :trimmed | :swapped | :unknown,
          kind: atom(),
          label: String.t(),
          duration_s: integer(),
          pace_ms: float() | nil,
          structure: String.t(),
          reason: String.t() | nil,
          planned: map()
        }

  @doc """
  Ajuste une seance prevue (`Soleus.Coaching.Calendar.entry/0`) a l'etat du
  matin.

  `readiness` est le niveau de `Soleus.Signals.readiness/0`, `risk` la zone
  du rapport aigu sur chronique, `paces` les allures du jour
  (`Soleus.Coaching.Plan.training_paces/1`).
  """
  @spec adjust(map(), atom(), atom(), map()) :: suggestion()
  def adjust(entry, readiness, risk, paces) do
    level = effective(readiness, risk)
    {status, kind, duration} = rule(entry.kind, entry.duration_s, level)
    race_pace = if entry.kind == :race_pace, do: entry.pace_ms
    paces = with_planned_pace(paces, entry)
    pace = Plan.target_pace(kind, paces, race_pace)

    %{
      status: status,
      kind: kind,
      label: Plan.kind_label(kind),
      duration_s: duration,
      pace_ms: pace,
      structure: Plan.describe(kind, duration, paces, race_pace, entry.phase),
      reason: reason(status, entry.kind, readiness, risk),
      planned: entry
    }
  end

  @doc """
  Complete les allures du jour par celle que le plan avait figee pour la
  seance : faute d'ajustement du modele, on la reprend plutot que d'afficher
  « allure libre ».
  """
  @spec with_planned_pace(map(), map()) :: map()
  def with_planned_pace(paces, %{kind: kind, pace_ms: pace}) when is_number(pace) do
    case pace_key(kind) do
      nil -> paces
      key -> Map.put_new(paces, key, pace)
    end
  end

  def with_planned_pace(paces, _entry), do: paces

  defp pace_key(kind) when kind in [:easy, :long], do: :easy
  defp pace_key(:threshold), do: :threshold
  defp pace_key(:intervals), do: :interval
  defp pace_key(_kind), do: nil

  @doc """
  Le niveau retenu : la disponibilite, abaissee d'un cran en zone a risque.

      iex> Soleus.Coaching.Today.effective(:ready, :danger)
      :moderate
      iex> Soleus.Coaching.Today.effective(:unknown, :danger)
      :moderate
      iex> Soleus.Coaching.Today.effective(:moderate, :sweet)
      :moderate
  """
  @spec effective(atom(), atom()) :: atom()
  def effective(:ready, :danger), do: :moderate
  def effective(:moderate, :danger), do: :compromised
  def effective(:unknown, :danger), do: :moderate
  def effective(level, _risk), do: level

  defp rule(kind, duration, :ready), do: {:as_planned, kind, duration}
  defp rule(kind, duration, :unknown), do: {:unknown, kind, duration}

  defp rule(kind, duration, :moderate) when kind in @quality,
    do: {:trimmed, kind, trim(duration, 0.75)}

  defp rule(:long, duration, :moderate), do: {:trimmed, :long, trim(duration, 0.80)}
  defp rule(kind, duration, :moderate), do: {:as_planned, kind, duration}

  defp rule(kind, duration, :compromised) when kind in @quality or kind == :long,
    do: {:swapped, :easy, min(duration, @swap_max_s)}

  defp rule(kind, duration, :compromised) when duration > @short_easy_s,
    do: {:trimmed, kind, @short_easy_s}

  defp rule(kind, duration, :compromised), do: {:as_planned, kind, duration}

  # Arrondi a la minute : une duree a la seconde pres laisserait croire a une
  # precision que la regle n'a pas.
  defp trim(duration, factor), do: round(duration * factor / 60) * 60

  defp reason(:as_planned, _kind, _readiness, _risk), do: nil

  defp reason(:unknown, _kind, _readiness, _risk),
    do: "Pas de mesure de disponibilite ce matin : la seance reste telle que prevue."

  defp reason(status, kind, readiness, risk) do
    cause = cause(readiness, risk)

    case {status, kind} do
      {:trimmed, kind} when kind in @quality ->
        "#{cause} : garde l'intensite, retire un quart du travail."

      {:trimmed, :long} ->
        "#{cause} : sortie longue raccourcie d'un cinquieme."

      {:trimmed, _easy} ->
        "#{cause} : footing raccourci, ou repos."

      {:swapped, _kind} ->
        "#{cause} : la seance prevue attendra, un footing court a la place."
    end
  end

  defp cause(_readiness, :danger), do: "Charge aigue en zone a risque"
  defp cause(:compromised, _risk), do: "Disponibilite reduite"
  defp cause(_readiness, _risk), do: "Disponibilite moyenne"

  @doc """
  Sans plan suivi : une indication tiree de la disponibilite seule.
  """
  @spec without_plan(atom(), atom()) :: %{title: String.t(), detail: String.t()}
  def without_plan(readiness, risk) do
    case effective(readiness, risk) do
      :ready ->
        %{
          title: "Feu vert pour une seance de qualite",
          detail: "Le corps a recupere : c'est un bon jour pour du seuil ou du fractionne."
        }

      :moderate ->
        %{
          title: "Plutot un footing",
          detail: "Disponibilite moyenne : une sortie facile entretient sans creuser."
        }

      :compromised ->
        %{
          title: "Repos ou footing tres court",
          detail: "Disponibilite reduite : trente minutes tres faciles au plus."
        }

      :unknown ->
        %{
          title: "Pas de mesure ce matin",
          detail: "Sans sommeil ni variabilite cardiaque, rien ne permet de trancher."
        }
    end
  end
end
