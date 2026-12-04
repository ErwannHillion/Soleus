defmodule Soleus.Training.Gear do
  @moduledoc """
  Une paire de chaussures, ou tout autre equipement que Garmin suit.

  Garmin en connait le nom, la date de mise en service, la duree de vie
  annoncee et, parfois, les seances courues avec. Le kilometrage n'est pas
  stocke : il se recalcule a chaque lecture depuis les seances, voir
  `Soleus.Training.gear_usage/1`.
  """

  use Ecto.Schema
  import Ecto.Changeset

  @statuses ~w(active retired)

  @type t :: %__MODULE__{}

  schema "gear" do
    field :external_id, :string
    field :name, :string
    field :kind, :string, default: "shoes"
    field :status, :string, default: "active"
    field :started_on, :date
    field :retired_on, :date
    field :max_m, :float

    timestamps(type: :utc_datetime)
  end

  @doc false
  def changeset(gear, attrs) do
    gear
    |> cast(attrs, [:external_id, :name, :kind, :status, :started_on, :retired_on, :max_m])
    |> validate_required([:name, :kind, :status])
    |> validate_inclusion(:status, @statuses)
  end
end
