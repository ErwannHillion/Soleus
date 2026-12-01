defmodule Soleus.Repo.Migrations.CreateAdoptedPlans do
  use Ecto.Migration

  def change do
    # Le plan que l'athlete a decide de suivre, fige au jour ou il l'a adopte.
    # La page Plan recalcule le sien a chaque visite, a partir de la forme du
    # moment : sans cette copie, il n'existerait aucune version stable a
    # laquelle confronter les seances reellement courues.
    #
    # Les semaines sont un document JSON et non des lignes : elles se lisent
    # toujours en entier, ne se modifient jamais, et leur forme suit celle de
    # `Soleus.Coaching.Plan` sans migration a chaque evolution du plan.
    create table(:adopted_plans) do
      add :adopted_on, :date, null: false
      add :race_date, :date, null: false
      add :distance_m, :float, null: false
      add :elevation_m, :float, null: false, default: 0.0
      add :goal_time_s, :float
      add :weeks, :jsonb, null: false, default: "[]"

      timestamps(type: :utc_datetime)
    end
  end
end
