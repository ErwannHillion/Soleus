defmodule Soleus.Training.ActivityGear do
  @moduledoc """
  La paire portee pour une seance, et d'ou vient l'information : importee de
  Garmin ou posee a la main. Une seance n'a qu'une paire.
  """

  use Ecto.Schema
  import Ecto.Changeset

  @sources ~w(garmin manual)

  schema "activity_gear" do
    belongs_to :activity, Soleus.Training.Activity
    belongs_to :gear, Soleus.Training.Gear
    field :source, :string

    timestamps(type: :utc_datetime)
  end

  @doc false
  def changeset(link, attrs) do
    link
    |> cast(attrs, [:activity_id, :gear_id, :source])
    |> validate_required([:activity_id, :gear_id, :source])
    |> validate_inclusion(:source, @sources)
  end
end
