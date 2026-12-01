defmodule Soleus.Coaching.AdoptedPlan do
  @moduledoc """
  Le plan que l'athlete suit, fige au jour de son adoption.

  `Soleus.Coaching.Plan` recalcule un plan a chaque visite, depuis la forme du
  moment. Pour confronter le plan au realise, il faut au contraire une version
  qui ne bouge plus : c'est celle-ci. Ses semaines sont stockees telles que le
  plan les a produites, datees, avec des cles en chaines — la forme qu'elles
  reprennent de toute facon en revenant de la colonne JSON.
  """

  use Ecto.Schema
  import Ecto.Changeset

  schema "adopted_plans" do
    field :adopted_on, :date
    field :race_date, :date
    field :distance_m, :float
    field :elevation_m, :float, default: 0.0
    field :goal_time_s, :float
    field :weeks, {:array, :map}, default: []

    timestamps(type: :utc_datetime)
  end

  @type t :: %__MODULE__{}

  def changeset(plan, attrs) do
    plan
    |> cast(attrs, [:adopted_on, :race_date, :distance_m, :elevation_m, :goal_time_s, :weeks])
    |> validate_required([:adopted_on, :race_date, :distance_m, :weeks])
    |> validate_number(:distance_m, greater_than: 0)
  end
end
