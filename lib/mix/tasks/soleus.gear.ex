defmodule Mix.Tasks.Soleus.Gear do
  @shortdoc "Importe les chaussures et leurs seances depuis l'export RGPD Garmin"

  @moduledoc """
  Importe l'equipement suivi dans Garmin Connect.

      mix soleus.gear chemin/vers/DI_CONNECT

  Lit `DI-Connect-Fitness/*_gear.json` pour les paires et leurs seances liees,
  et `*_summarizedActivities.json` pour retrouver ces seances parmi celles
  importees. Idempotent : relancer met a jour les paires sans dupliquer, et ne
  remplace jamais une paire choisie a la main sur la page d'une seance.
  """

  use Mix.Task

  require Logger

  alias Soleus.Ingest.Gear

  @requirements ["app.start"]

  @impl Mix.Task
  def run(args) do
    Logger.configure(level: :warning)

    dir = List.first(args) || Mix.raise("Usage : mix soleus.gear <dossier DI_CONNECT>")

    {:ok, %{gear: gear, links: links}} = Gear.import_dir(dir)
    Mix.shell().info("#{gear} paire(s), #{links} seance(s) liee(s)")
  end
end
