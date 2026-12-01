defmodule Soleus.Coaching do
  @moduledoc """
  Le plan suivi : l'adopter, l'abandonner, le confronter au realise.

  Les modules voisins construisent un plan (`Coaching.Plan`) et jugent un
  objectif (`Coaching.Feasibility`) sans rien ecrire. Celui-ci est le seul a
  toucher la base : un plan n'existe durablement que si l'athlete decide de le
  suivre.
  """

  import Ecto.Query

  alias Soleus.Analytics
  alias Soleus.Coaching.{Adherence, AdoptedPlan, Plan}
  alias Soleus.Repo
  alias Soleus.Training

  @doc "Le plan suivi, ou `nil`."
  @spec active_plan() :: AdoptedPlan.t() | nil
  def active_plan do
    Repo.one(from p in AdoptedPlan, order_by: [desc: p.inserted_at, desc: p.id], limit: 1)
  end

  @doc """
  Fige un plan produit par `Coaching.Plan.build/1` et le designe comme suivi.

  Un seul plan est suivi a la fois : adopter remplace le precedent, dans la
  meme transaction, plutot que d'empiler des plans dont on ne saurait plus
  lequel compte.
  """
  @spec adopt(map(), map()) :: {:ok, AdoptedPlan.t()} | {:error, Ecto.Changeset.t()}
  def adopt(%{weeks: weeks}, %{date: race_date, distance: distance} = race) do
    total = length(weeks)

    attrs = %{
      adopted_on: Date.utc_today(),
      race_date: race_date,
      distance_m: distance * 1.0,
      elevation_m: (race[:elevation] || 0) * 1.0,
      goal_time_s: race[:goal_time] && race[:goal_time] * 1.0,
      weeks: Enum.map(weeks, &freeze_week(&1, race_date, total))
    }

    Repo.transaction(fn ->
      Repo.delete_all(AdoptedPlan)

      case %AdoptedPlan{} |> AdoptedPlan.changeset(attrs) |> Repo.insert() do
        {:ok, plan} -> plan
        {:error, changeset} -> Repo.rollback(changeset)
      end
    end)
  end

  defp freeze_week(week, race_date, total) do
    %{
      "index" => week.index,
      "phase" => Atom.to_string(week.phase),
      "label" => week.label,
      "start" => race_date |> Plan.week_start(total, week.index) |> Date.to_iso8601(),
      "target_load" => week.target_load,
      "sessions" =>
        Enum.map(week.sessions, fn session ->
          %{
            "kind" => Atom.to_string(session.kind),
            "label" => session.label,
            "duration_s" => session.duration_s,
            "pace_ms" => session.pace_ms,
            "load" => session.load
          }
        end)
    }
  end

  @doc "Cesse de suivre un plan."
  @spec abandon() :: :ok
  def abandon do
    Repo.delete_all(AdoptedPlan)
    :ok
  end

  @doc """
  Le plan suivi confronte aux courses de sa periode. Voir
  `Soleus.Coaching.Adherence`.
  """
  @spec adherence(AdoptedPlan.t()) :: map()
  def adherence(%AdoptedPlan{weeks: []}), do: Adherence.compute([], [], %{}, Date.utc_today())

  def adherence(%AdoptedPlan{weeks: weeks, race_date: race_date}) do
    first = weeks |> hd() |> Map.fetch!("start") |> Date.from_iso8601!()
    activities = Training.activities_between("run", first, race_date)

    Adherence.compute(weeks, activities, Analytics.session_kinds(activities), Date.utc_today())
  end
end
