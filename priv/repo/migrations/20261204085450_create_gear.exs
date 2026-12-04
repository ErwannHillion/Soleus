defmodule Soleus.Repo.Migrations.CreateGear do
  use Ecto.Migration

  def change do
    create table(:gear) do
      # `gearPk` de Garmin pour une paire importee, nul pour une saisie.
      add :external_id, :string
      add :name, :string, null: false
      add :kind, :string, null: false, default: "shoes"
      add :status, :string, null: false, default: "active"
      add :started_on, :date
      add :retired_on, :date
      add :max_m, :float

      timestamps(type: :utc_datetime)
    end

    create unique_index(:gear, [:external_id], where: "external_id IS NOT NULL")

    # Une seance, une paire. Le lien porte sa source : celui pose a la main
    # prime sur celui importe de Garmin.
    create table(:activity_gear) do
      add :activity_id, references(:activities, on_delete: :delete_all), null: false
      add :gear_id, references(:gear, on_delete: :delete_all), null: false
      add :source, :string, null: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:activity_gear, [:activity_id])
    create index(:activity_gear, [:gear_id])
  end
end
