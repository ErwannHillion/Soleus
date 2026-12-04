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
  alias Soleus.Coaching.{Adherence, AdoptedPlan, Calendar, Plan, Taper, Today}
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

  @doc """
  Forme prevue le jour de course du plan suivi, seances deja courues de la
  semaine en cours deduites. Voir `Soleus.Coaching.Taper`.
  """
  @spec race_day_form(AdoptedPlan.t(), map()) :: map() | nil
  def race_day_form(%AdoptedPlan{weeks: weeks, race_date: race_date}, adherence) do
    done =
      Map.new(adherence.weeks, fn row -> {row.index, row.done_count} end)

    weeks
    |> Enum.map(fn week ->
      %{
        start: Date.from_iso8601!(week["start"]),
        loads: Enum.map(week["sessions"] || [], &(&1["load"] || 0.0)),
        done: Map.get(done, week["index"], 0)
      }
    end)
    |> forecast(race_date)
  end

  @doc """
  Forme prevue le jour de course d'un plan pas encore suivi, tel que
  `Coaching.Plan.build/1` le produit.
  """
  @spec draft_race_day_form(map(), Date.t()) :: map() | nil
  def draft_race_day_form(%{weeks: []}, _race_date), do: nil

  def draft_race_day_form(%{weeks: weeks}, race_date) do
    total = length(weeks)

    weeks
    |> Enum.map(fn week ->
      %{
        start: Plan.week_start(race_date, total, week.index),
        loads: Enum.map(week.sessions, & &1.load),
        done: 0
      }
    end)
    |> forecast(race_date)
  end

  defp forecast(weeks, race_date) do
    seed = Analytics.current_form()
    today = Date.utc_today()
    planned = Taper.schedule(weeks, today, race_date)

    Taper.project(seed, planned, race_date)
  end

  @doc """
  La seance du jour, pour un niveau de disponibilite donne. Voir
  `Soleus.Coaching.Today`.

  Rend une carte a un des cinq etats : `:no_plan` (indication tiree de la
  disponibilite seule), `:session` (la seance du jour, ajustee), `:rest`
  (rien de prevu aujourd'hui, avec la prochaine seance), `:race_day` et
  `:finished`.
  """
  @spec today(atom()) :: map()
  def today(readiness_level) do
    risk = Analytics.injury_risk(28).summary.zone
    base = %{readiness: readiness_level, risk: risk}

    case active_plan() do
      nil ->
        Map.merge(base, %{state: :no_plan, advice: Today.without_plan(readiness_level, risk)})

      plan ->
        Map.merge(base, plan_day(plan, readiness_level, risk, Date.utc_today()))
    end
  end

  defp plan_day(%AdoptedPlan{race_date: race_date}, _level, _risk, today)
       when race_date == today,
       do: %{state: :race_day}

  defp plan_day(%AdoptedPlan{} = plan, level, risk, today) do
    done = Map.new(adherence(plan).weeks, &{&1.index, &1.done_count})

    case plan |> calendar() |> Calendar.next(today, done) do
      {:today, entry} ->
        paces = Plan.training_paces(Analytics.current_fit())
        %{state: :session, session: Today.adjust(entry, level, risk, paces), plan: plan}

      {:later, entry} ->
        %{state: :rest, next: entry, plan: plan}

      :none ->
        %{state: :finished, plan: plan}
    end
  end

  @doc "Les seances du plan suivi, datees. Voir `Soleus.Coaching.Calendar`."
  @spec calendar(AdoptedPlan.t()) :: [Calendar.entry()]
  def calendar(%AdoptedPlan{weeks: weeks, race_date: race_date}),
    do: Calendar.entries(weeks, race_date)
end
