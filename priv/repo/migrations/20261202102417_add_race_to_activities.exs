defmodule Soleus.Repo.Migrations.AddRaceToActivities do
  use Ecto.Migration

  # Schema seulement : les seances existantes prennent `false` par defaut,
  # aucune n'est marquee comme course par la migration.
  def change do
    alter table(:activities) do
      add :race, :boolean, null: false, default: false
    end
  end
end
