defmodule Soleus.Training do
  @moduledoc """
  Les seances : ingestion, lecture, et les efforts records qui en decoulent.

  Ce contexte ne calcule aucune metrique physiologique — il en stocke le
  resultat. Les modeles vivent dans `Soleus.Analytics`, qui depend de celui-ci
  et jamais l'inverse.
  """

  import Ecto.Query

  alias Ecto.Multi
  alias Soleus.Analytics.MeanMaximal
  alias Soleus.Ingest.Fit
  alias Soleus.Repo

  alias Soleus.Training.{
    Activity,
    ActivityGear,
    Athlete,
    BestEffort,
    Gear,
    GearUsage,
    Lap,
    Stream
  }

  # -- ingestion --------------------------------------------------------------

  @doc """
  Importe un fichier FIT.

  L'operation est idempotente : l'empreinte du fichier sert de cle, donc
  reimporter le meme export ne cree pas de doublon. Rend
  `{:ok, :already_imported, activity}` dans ce cas, et non une erreur — passer
  deux fois sur un dossier est un geste normal, pas un incident.
  """
  @spec import_fit(Path.t(), keyword()) ::
          {:ok, :imported | :already_imported, Activity.t()} | {:error, term()}
  def import_fit(path, opts \\ []) do
    case Fit.decode(path) do
      {:ok, decoded} -> import_decoded(decoded, path, opts)
      {:error, reason} -> {:error, reason}
    end
  end

  defp import_decoded(decoded, path, opts) do
    case Repo.get_by(Activity, fit_digest: decoded.digest) do
      %Activity{} = existing -> {:ok, :already_imported, existing}
      nil -> persist(decoded, path, opts)
    end
  end

  defp persist(decoded, path, opts) do
    attrs =
      decoded
      |> Map.take([
        :sport,
        :started_at,
        :distance_m,
        :moving_time_s,
        :elapsed_time_s,
        :elevation_gain_m,
        :calories,
        :avg_hr,
        :max_hr,
        :avg_cadence,
        :avg_speed_ms,
        :max_speed_ms
      ])
      |> Map.merge(%{
        source: "fit_import",
        fit_digest: decoded.digest,
        fit_path: path,
        name: Keyword.get(opts, :name)
      })

    # Une transaction unique : une activite sans ses series ni ses efforts
    # records serait invisible du tableau de bord tout en bloquant le
    # reimport, puisque son empreinte serait deja prise.
    Multi.new()
    |> Multi.insert(:activity, Activity.ingest_changeset(%Activity{}, attrs))
    |> Multi.insert(:stream, fn %{activity: activity} ->
      Stream.changeset(%Stream{}, %{activity_id: activity.id, series: decoded.series})
    end)
    |> Multi.run(:best_efforts, fn _repo, %{activity: activity} ->
      {:ok, insert_best_efforts(activity, decoded.series)}
    end)
    |> Multi.run(:laps, fn _repo, %{activity: activity} ->
      {:ok, insert_laps(activity, decoded[:laps] || [])}
    end)
    |> Repo.transaction()
    |> case do
      {:ok, %{activity: activity}} -> {:ok, :imported, activity}
      {:error, _step, reason, _done} -> {:error, reason}
    end
  end

  @doc """
  Calcule et enregistre les efforts records d'une activite.

  Appele a l'ingestion, et reappelable seul si les paliers changent.
  """
  @spec insert_best_efforts(Activity.t(), map()) :: non_neg_integer()
  def insert_best_efforts(%Activity{} = activity, series) do
    grid = MeanMaximal.grid(series)

    rows =
      for {kind, efforts} <- [
            {"duration", MeanMaximal.by_duration(grid)},
            {"distance", MeanMaximal.by_distance(grid)}
          ],
          effort <- efforts do
        effort
        |> Map.merge(%{
          activity_id: activity.id,
          kind: kind,
          started_at: activity.started_at
        })
        |> then(&BestEffort.changeset(%BestEffort{}, &1))
        |> then(&Ecto.Changeset.apply_action!(&1, :insert))
        |> Map.take([
          :activity_id,
          :kind,
          :duration_s,
          :distance_m,
          :speed_ms,
          :avg_hr,
          :started_at
        ])
        |> Map.merge(%{inserted_at: timestamp(), updated_at: timestamp()})
      end

    {count, _} = Repo.insert_all(BestEffort, rows, on_conflict: :nothing)
    count
  end

  @doc """
  Enregistre les tours d'une seance.

  Reappelable : les tours existants sont remplaces. C'est ce qui permet de
  rattraper un historique importe avant que les tours soient lus, sans
  reimporter les fichiers.
  """
  @spec insert_laps(Activity.t(), [map()]) :: non_neg_integer()
  def insert_laps(%Activity{} = activity, laps) do
    Repo.delete_all(from l in Lap, where: l.activity_id == ^activity.id)

    rows =
      laps
      |> Enum.map(fn lap ->
        lap
        |> Map.put(:activity_id, activity.id)
        |> Map.take(Lap.fields())
        |> Map.merge(%{inserted_at: timestamp(), updated_at: timestamp()})
      end)
      |> Enum.reject(&is_nil(&1[:index]))

    {count, _} = Repo.insert_all(Lap, rows)
    count
  end

  @doc """
  Remplace les series d'une seance.

  Sert au rattrapage : quand le decodeur apprend a lire une nouvelle mesure,
  les seances deja en base ne la portent pas. Relire le fichier et remplacer
  le bloc coute moins cher qu'un reimport complet, et ne touche ni aux
  metriques calculees ni aux efforts records.
  """
  @spec replace_series(Activity.t(), map()) :: :ok
  def replace_series(%Activity{id: id}, series) do
    Repo.delete_all(from s in Stream, where: s.activity_id == ^id)

    %Stream{}
    |> Stream.changeset(%{activity_id: id, series: series})
    |> Repo.insert!()

    :ok
  end

  @doc "Les tours d'une seance, dans l'ordre."
  @spec laps(Activity.t() | integer()) :: [Lap.t()]
  def laps(%Activity{id: id}), do: laps(id)

  def laps(activity_id) when is_integer(activity_id) do
    Repo.all(from l in Lap, where: l.activity_id == ^activity_id, order_by: [asc: l.index])
  end

  @doc """
  Les tours de plusieurs seances en une requete, ranges par seance.

  Une seance sans tour est absente de la map : l'appelant lit `[]` par defaut.
  """
  @spec laps_by_activity([integer()]) :: %{integer() => [Lap.t()]}
  def laps_by_activity([]), do: %{}

  def laps_by_activity(ids) when is_list(ids) do
    from(l in Lap, where: l.activity_id in ^ids, order_by: [asc: l.activity_id, asc: l.index])
    |> Repo.all()
    |> Enum.group_by(& &1.activity_id)
  end

  defp timestamp, do: DateTime.utc_now() |> DateTime.truncate(:second)

  # -- lecture ----------------------------------------------------------------

  @doc """
  Applique a une seance le resume que Garmin en donne.

  Deux informations n'existent que la : le **nom** affiche dans Connect, et le
  **temps passe dans chaque zone** de frequence cardiaque. Le fichier FIT ne
  contient que des mesures.

  Partage entre l'import d'un export RGPD et la synchronisation par l'API :
  les deux recoivent le meme objet, puisqu'il vient du meme backend.

  Les champs absents ne sont pas ecrits. Un resume incomplet ne doit pas
  effacer ce qu'un passage precedent avait pose.
  """
  @spec apply_summary(Activity.t() | integer(), map()) :: :ok
  def apply_summary(%Activity{id: id}, summary), do: apply_summary(id, summary)

  def apply_summary(id, summary) when is_integer(id) do
    activity = Repo.get(Activity, id)

    attrs =
      summary
      |> summary_attrs(activity)
      |> Enum.reject(fn {_key, value} -> is_nil(value) end)

    if attrs != [] do
      from(a in Activity, where: a.id == ^id) |> Repo.update_all(set: attrs)
    end

    :ok
  end

  # Tout ce que le resume apporte et que le fichier FIT ne porte pas, ou porte
  # moins commodement. Les altitudes sont en centimetres dans le resume, la
  # ou le reste de Soleus compte en metres.
  defp summary_attrs(summary, activity) do
    %{
      name: summary["activityName"] || summary["name"],
      notes: summary["locationName"],
      hr_zone_s: zone_seconds(summary),
      power_zone_s: power_zone_seconds(summary),
      grade_adjusted_speed_ms: grade_adjusted(summary, activity),
      min_hr: round_or_nil(summary["minHr"]),
      steps: round_or_nil(summary["steps"]),
      min_elevation_m: centimetres(summary["minElevation"]),
      max_elevation_m: centimetres(summary["maxElevation"]),
      garmin_load: summary["activityTrainingLoad"],
      vo2max: summary["vO2MaxValue"],
      training_effect_label: summary["trainingEffectLabel"],
      intensity_moderate_min: round_or_nil(summary["moderateIntensityMinutes"]),
      intensity_vigorous_min: round_or_nil(summary["vigorousIntensityMinutes"]),
      body_battery_delta: round_or_nil(summary["differenceBodyBattery"]),
      bmr_calories: round_or_nil(summary["bmrCalories"]),
      water_ml: round_or_nil(summary["waterEstimated"]),
      race: race_flag(summary)
    }
  end

  # Le type d'evenement pose dans Garmin Connect : 1 dans l'export, `race`
  # dans la recherche de l'API. Seule la marque est importee, jamais son
  # absence : une seance marquee course dans Soleus ne doit pas etre demarquee
  # par un resume ou elle est restee « non categorisee ».
  defp race_flag(%{"eventTypeId" => 1}), do: true
  defp race_flag(%{"eventType" => %{"typeKey" => "race"}}), do: true
  defp race_flag(_summary), do: nil

  @doc """
  Temps par zone de puissance, en secondes.

  Six compartiments, de la zone 0 a la zone 5, la ou les zones cardiaques en
  ont sept. Garmin n'ajoute pas de compartiment « au dela » pour la
  puissance.
  """
  @spec power_zone_seconds(map()) :: [non_neg_integer()] | nil
  def power_zone_seconds(summary) do
    buckets = Enum.map(0..5, &summary["powerTimeInZone_#{&1}"])

    if Enum.any?(buckets, &is_number/1) do
      Enum.map(buckets, fn value -> round((value || 0) / 1000) end)
    end
  end

  # La vitesse corrigee de la pente, ramenee en m/s.
  #
  # Le resume n'emploie pas la meme echelle que le fichier FIT pour les
  # vitesses : une sortie a 2,83 m/s y figure a 0,283. Plutot que de coder en
  # dur un facteur dix qui n'est documente nulle part, on passe par le
  # **rapport** entre la vitesse corrigee et la vitesse brute du meme resume.
  # Ce rapport est sans unite, donc insensible a la convention employee, et on
  # l'applique a la vitesse du fichier FIT, qui est en m/s de facon certaine.
  #
  # Deux conditions avant d'accepter la valeur.
  #
  # La premiere est qu'il y ait un **denivele enregistre**. Sans altimetre
  # actif, Garmin renseigne quand meme le champ, mais avec une valeur qui ne
  # veut rien dire : sur cet historique, les sorties a denivele nul portent
  # des rapports de 0,68 ou 0,90, soit une correction de pente de trente pour
  # cent sur du plat. Les sorties avec denivele, elles, donnent 1,008.
  #
  # La seconde est un garde-fou sur le rapport lui-meme : une correction de
  # pente ne change pas une allure du simple au double.
  defp grade_adjusted(summary, %Activity{avg_speed_ms: speed}) when is_number(speed) do
    with gain when is_number(gain) and gain > 0 <- summary["elevationGain"],
         raw when is_number(raw) and raw > 0 <- summary["avgSpeed"],
         adjusted when is_number(adjusted) <- summary["avgGradeAdjustedSpeed"],
         ratio = adjusted / raw,
         true <- ratio >= 0.85 and ratio <= 1.2 do
      speed * ratio
    else
      _implausible -> nil
    end
  end

  defp grade_adjusted(_summary, _activity), do: nil

  defp centimetres(nil), do: nil
  defp centimetres(value) when is_number(value), do: value / 100

  defp round_or_nil(nil), do: nil
  defp round_or_nil(value) when is_number(value), do: round(value)
  defp round_or_nil(_other), do: nil

  @doc """
  Temps par zone, en secondes, depuis un resume Garmin.

  Garmin publie sept compartiments, de `hrTimeInZone_0` — sous la zone 1 — a
  `hrTimeInZone_6`. Le septieme est au dessus de la zone 5 et vaut zero sur
  tous les exports observes ; on le replie dans la zone 5 plutot que de
  trainer une zone fantome dans toute l'interface.

  Les valeurs sont en **millisecondes**, alors que tout le reste de Soleus
  compte en secondes.
  """
  @spec zone_seconds(map()) :: [non_neg_integer()] | nil
  def zone_seconds(summary) do
    buckets = Enum.map(0..6, &summary["hrTimeInZone_#{&1}"])

    if Enum.any?(buckets, &is_number/1) do
      values = Enum.map(buckets, fn value -> round((value || 0) / 1000) end)
      {main, [above]} = Enum.split(values, 6)
      List.update_at(main, 5, &(&1 + above))
    end
  end

  @doc """
  Les activites les plus recentes, sans leurs series.

  Options : `:sport` (ou `nil` pour tous), `:since`, `:limit`.
  """
  def list_activities(opts \\ []) do
    Activity
    |> order_by(desc: :started_at)
    |> limit(^Keyword.get(opts, :limit, 50))
    |> maybe_sport(Keyword.get(opts, :sport))
    |> maybe_since(Keyword.get(opts, :since))
    |> Repo.all()
  end

  @doc "Les seances d'une plage de dates, bornes comprises, de la plus ancienne a la plus recente."
  @spec activities_between(String.t() | nil, Date.t(), Date.t()) :: [Activity.t()]
  def activities_between(sport, from, to) do
    from(a in Activity,
      where: a.local_date >= ^from and a.local_date <= ^to,
      order_by: [asc: a.started_at]
    )
    |> maybe_sport(sport)
    |> Repo.all()
  end

  def get_activity!(id), do: Repo.get!(Activity, id)

  @doc "Charge les series d'une activite, decompressees."
  @spec load_series(Activity.t() | integer()) :: map() | nil
  def load_series(%Activity{id: id}), do: load_series(id)

  def load_series(activity_id) when is_integer(activity_id) do
    case Repo.get_by(Stream, activity_id: activity_id) do
      nil -> nil
      stream -> Stream.decode(stream)
    end
  end

  @doc """
  Meilleur effort par palier sur une fenetre glissante.

  C'est l'entree de l'ajustement des modeles : pour chaque duree, la vitesse
  la plus elevee atteinte sur la periode, toutes seances confondues.
  """
  @spec best_effort_curve(String.t(), Date.t(), Date.t(), String.t()) :: [map()]
  def best_effort_curve(sport, from, to, kind \\ "duration") do
    key = if kind == "duration", do: :duration_s, else: :distance_m

    from(e in BestEffort,
      join: a in Activity,
      on: a.id == e.activity_id,
      where: e.kind == ^kind and a.sport == ^sport,
      where: a.local_date >= ^from and a.local_date <= ^to,
      group_by: field(e, ^key),
      select: %{
        duration_s: min(e.duration_s),
        distance_m: max(e.distance_m),
        speed_ms: max(e.speed_ms)
      },
      order_by: [asc: field(e, ^key)]
    )
    |> Repo.all()
  end

  @doc """
  Records personnels toutes periodes confondues, par distance de course.

  Rend la ligne complete et l'activite qui la detient, pour pouvoir cliquer
  dessus depuis le tableau de bord.
  """
  @spec personal_bests(String.t()) :: [map()]
  def personal_bests(sport \\ "run") do
    ranked =
      from(e in BestEffort,
        join: a in Activity,
        on: a.id == e.activity_id,
        where: e.kind == "distance" and a.sport == ^sport,
        select: %{
          distance_m: e.distance_m,
          duration_s: e.duration_s,
          speed_ms: e.speed_ms,
          avg_hr: e.avg_hr,
          activity_id: e.activity_id,
          activity_name: a.name,
          started_at: e.started_at,
          rank: row_number() |> over(partition_by: e.distance_m, order_by: [asc: e.duration_s])
        }
      )

    from(r in subquery(ranked), where: r.rank == 1, order_by: [asc: r.distance_m])
    |> Repo.all()
  end

  @doc """
  Tous les efforts records de type « distance », du plus ancien au plus recent.

  Sert au back-test du moteur : parcourus dans l'ordre, ils permettent de
  retrouver quel effort battait le record du moment, donc une performance
  reellement maximale a confronter a la prediction d'alors.
  """
  @spec distance_efforts(String.t()) :: [map()]
  def distance_efforts(sport \\ "run") do
    from(e in BestEffort,
      join: a in Activity,
      on: a.id == e.activity_id,
      where: e.kind == "distance" and a.sport == ^sport,
      order_by: [asc: a.local_date, asc: e.duration_s],
      select: %{
        distance_m: e.distance_m,
        duration_s: e.duration_s,
        local_date: a.local_date,
        activity_id: e.activity_id
      }
    )
    |> Repo.all()
  end

  @doc """
  Dynamiques de course par seance sur une plage, pour en suivre la derive.

  Une seule ligne par seance, sa moyenne telle que la montre l'a enregistree —
  cadence en pas d'un seul pied, a doubler a l'affichage. Seules les seances qui
  portent au moins une de ces mesures sont rendues : elles demandent un capteur
  compatible, souvent absent, et un trou doit rester un trou.
  """
  @spec dynamics_series(String.t(), Date.t(), Date.t()) :: [map()]
  def dynamics_series(sport, from, to) do
    from(a in Activity,
      where: a.sport == ^sport and a.local_date >= ^from and a.local_date <= ^to,
      where:
        not is_nil(a.avg_cadence) or not is_nil(a.vertical_oscillation_mm) or
          not is_nil(a.stance_time_ms) or not is_nil(a.step_length_mm) or
          not is_nil(a.vertical_ratio),
      order_by: [asc: a.local_date, asc: a.started_at],
      select: %{
        date: a.local_date,
        cadence: a.avg_cadence,
        oscillation: a.vertical_oscillation_mm,
        stance: a.stance_time_ms,
        step: a.step_length_mm,
        ratio: a.vertical_ratio
      }
    )
    |> Repo.all()
  end

  @doc """
  Tous les traces GPS d'un sport, simplifies pour une carte d'ensemble.

  Superposer les sorties fait ressortir les parcours habituels par simple
  accumulation de traits : inutile d'une couche de chaleur dediee, donc d'une
  dependance de plus. Chaque trace est sous-echantillonne a environ 120 points
  — au-dela, le navigateur peinerait a dessiner des centaines de sorties, et une
  vue d'ensemble ne gagne rien a la precision metre par metre.
  """
  @spec route_lines(String.t()) :: [[[float()]]]
  def route_lines(sport \\ "run") do
    from(a in Activity,
      join: s in Stream,
      on: s.activity_id == a.id,
      where: a.sport == ^sport,
      select: a.id
    )
    |> Repo.all()
    |> Enum.map(&route_line/1)
    |> Enum.reject(&(length(&1) < 2))
  end

  @doc """
  Identifiant et date des seances d'un sport qui portent des series, de la
  plus ancienne a la plus recente.
  """
  @spec gps_activities(String.t()) :: [{integer(), Date.t()}]
  def gps_activities(sport) do
    from(a in Activity,
      join: s in Stream,
      on: s.activity_id == a.id,
      where: a.sport == ^sport and "lat" in s.available,
      order_by: [asc: a.started_at],
      select: {a.id, a.local_date}
    )
    |> Repo.all()
  end

  defp route_line(activity_id) do
    case load_series(activity_id) do
      %{lat: lat, lon: lon} when is_list(lat) and is_list(lon) ->
        lat
        |> Enum.zip(lon)
        |> Enum.reject(fn {latitude, longitude} -> is_nil(latitude) or is_nil(longitude) end)
        |> downsample(120)
        |> Enum.map(fn {latitude, longitude} -> [latitude, longitude] end)

      _no_gps ->
        []
    end
  end

  # Garde environ `target` points repartis sur tout le trace, en prenant un
  # point sur n.
  defp downsample(points, target) do
    count = length(points)

    if count <= target do
      points
    else
      Enum.take_every(points, div(count, target))
    end
  end

  @doc "Totaux par jour, pour l'agregation de charge."
  @spec daily_totals(Date.t(), Date.t()) :: [map()]
  def daily_totals(from, to) do
    from(a in Activity,
      where: a.local_date >= ^from and a.local_date <= ^to,
      group_by: a.local_date,
      select: %{
        date: a.local_date,
        load: sum(a.load),
        distance_m: sum(a.distance_m),
        moving_time_s: sum(a.moving_time_s),
        activity_count: count(a.id)
      },
      order_by: [asc: a.local_date]
    )
    |> Repo.all()
  end

  @doc """
  Les sports reellement presents en base, avec leur nombre de seances.

  Sert a construire le filtre de la liste : proposer « natation » a quelqu'un
  qui n'a jamais nage est une case qui ne renverra jamais rien.
  """
  @spec sports_present() :: [{String.t(), non_neg_integer()}]
  def sports_present do
    Repo.all(
      from a in Activity,
        group_by: a.sport,
        order_by: [desc: count(a.id)],
        select: {a.sport, count(a.id)}
    )
  end

  @doc """
  Temps cumule par zone de frequence cardiaque sur une periode.

  Rend une liste de six durees en secondes, de la zone 0 — sous la premiere
  zone — a la zone 5. Les seances sans zones sont ignorees plutot que
  comptees comme du temps en zone 0 : une montre sans ceinture ne veut pas
  dire une heure passee au repos.
  """
  @spec zone_distribution(String.t(), Date.t(), Date.t()) :: [non_neg_integer()]
  def zone_distribution(sport, from, to) do
    from(a in Activity,
      where: a.sport == ^sport and a.local_date >= ^from and a.local_date <= ^to,
      where: not is_nil(a.hr_zone_s),
      select: a.hr_zone_s
    )
    |> Repo.all()
    |> sum_zones()
  end

  defp sum_zones([]), do: List.duplicate(0, 6)

  defp sum_zones(rows) do
    Enum.reduce(rows, List.duplicate(0, 6), fn zones, acc ->
      zones
      |> Enum.zip(acc)
      |> Enum.map(fn {a, b} -> (a || 0) + b end)
      |> Enum.take(6)
    end)
  end

  @doc """
  Nombre de jours depuis la derniere seance de qualite.

  « Qualite » se lit sur le temps passe au dessus de la zone 2 : plus de dix
  minutes en zones 3 a 5. Le critere porte sur l'intensite reellement
  soutenue, et non sur le nom de la seance — un fractionne annule au bout de
  deux series reste nomme « fractionne ».
  """
  @spec days_since_quality(String.t()) :: non_neg_integer() | nil
  def days_since_quality(sport \\ "run") do
    from(a in Activity,
      where: a.sport == ^sport and not is_nil(a.hr_zone_s),
      order_by: [desc: a.local_date],
      limit: 60,
      select: {a.local_date, a.hr_zone_s}
    )
    |> Repo.all()
    |> Enum.find(fn {_date, zones} -> hard_seconds(zones) > 600 end)
    |> case do
      {date, _zones} -> Date.diff(Date.utc_today(), date)
      nil -> nil
    end
  end

  @doc "Secondes passees en zones 3 a 5."
  @spec hard_seconds([integer()] | nil) :: non_neg_integer()
  def hard_seconds(nil), do: 0
  def hard_seconds(zones), do: zones |> Enum.drop(3) |> Enum.sum()

  @doc "Secondes passees en zones 0 a 2."
  @spec easy_seconds([integer()] | nil) :: non_neg_integer()
  def easy_seconds(nil), do: 0
  def easy_seconds(zones), do: zones |> Enum.take(3) |> Enum.sum()

  @doc "La date de la premiere activite connue, ou nil si la base est vide."
  def first_activity_date do
    Repo.one(from a in Activity, select: min(a.local_date))
  end

  @doc "Les activites qui n'ont pas encore ete analysees."
  def unanalyzed_activities do
    Repo.all(from a in Activity, where: is_nil(a.analyzed_at), order_by: [asc: a.started_at])
  end

  def update_metrics(%Activity{} = activity, attrs) do
    activity
    |> Activity.metrics_changeset(attrs)
    |> Repo.update()
  end

  @doc """
  Marque une seance comme course, ou retire la marque.

  Ecrit directement la colonne : la marque est un choix de l'athlete, pas une
  mesure, et ne passe donc pas par le changeset des metriques.
  """
  @spec set_race(Activity.t(), boolean()) :: Activity.t()
  def set_race(%Activity{id: id} = activity, race?) when is_boolean(race?) do
    from(a in Activity, where: a.id == ^id) |> Repo.update_all(set: [race: race?])
    %{activity | race: race?}
  end

  @doc """
  Enregistre les conditions meteo d'une seance, et la date de la demande.
  Des conditions vides marquent une seance sans position : elle ne sera pas
  redemandee.
  """
  @spec set_weather(Activity.t(), map()) :: :ok
  def set_weather(%Activity{id: id}, conditions) do
    fields =
      conditions
      |> Map.take([
        :weather_temp_c,
        :weather_dew_point_c,
        :weather_humidity_pct,
        :weather_wind_ms
      ])
      |> Map.put(:weather_fetched_at, now())
      |> Map.to_list()

    from(a in Activity, where: a.id == ^id) |> Repo.update_all(set: fields)
    :ok
  end

  @doc "Les courses d'un sport, de la plus recente a la plus ancienne."
  @spec races(String.t()) :: [Activity.t()]
  def races(sport \\ "run") do
    from(a in Activity, where: a.race and a.sport == ^sport, order_by: [desc: a.started_at])
    |> Repo.all()
  end

  # -- equipement -------------------------------------------------------------

  @doc "Toutes les paires connues."
  @spec list_gear() :: [Gear.t()]
  def list_gear do
    Repo.all(from g in Gear, order_by: [asc: g.status, desc: g.started_on, asc: g.name])
  end

  @doc """
  Enregistre une paire importee. Idempotent sur l'identifiant Garmin :
  reimporter l'export met a jour le nom, l'etat et la duree de vie.
  """
  @spec upsert_gear(map()) :: {:ok, Gear.t()} | {:error, Ecto.Changeset.t()}
  def upsert_gear(attrs) do
    %Gear{}
    |> Gear.changeset(attrs)
    |> Repo.insert(
      on_conflict:
        {:replace, [:name, :kind, :status, :started_on, :retired_on, :max_m, :updated_at]},
      conflict_target: {:unsafe_fragment, "(external_id) WHERE external_id IS NOT NULL"},
      returning: true
    )
  end

  @doc """
  Lie une seance a une paire. Un lien pose a la main remplace tout lien
  existant ; un lien importe de Garmin ne remplace jamais un choix manuel.
  """
  @spec link_gear(integer(), integer(), String.t()) :: :ok
  def link_gear(activity_id, gear_id, source) do
    on_conflict =
      if source == "manual" do
        {:replace, [:gear_id, :source, :updated_at]}
      else
        from(l in ActivityGear,
          where: l.source != "manual",
          update: [set: [gear_id: ^gear_id, updated_at: ^now()]]
        )
      end

    %ActivityGear{}
    |> ActivityGear.changeset(%{activity_id: activity_id, gear_id: gear_id, source: source})
    # Un lien manuel deja pose fait echouer la condition de mise a jour : la
    # ligne n'est pas touchee, ce qui est voulu, et non une erreur.
    |> Repo.insert!(on_conflict: on_conflict, conflict_target: :activity_id, allow_stale: true)

    :ok
  end

  @doc "Retire le lien entre une seance et sa paire."
  @spec unlink_gear(integer()) :: :ok
  def unlink_gear(activity_id) do
    from(l in ActivityGear, where: l.activity_id == ^activity_id) |> Repo.delete_all()
    :ok
  end

  @doc """
  Kilometrage de chaque paire, liens explicites et attribution par date
  separes. Voir `Soleus.Training.GearUsage`.
  """
  @spec gear_usage(String.t()) :: [map()]
  def gear_usage(sport \\ "run") do
    {gear, runs, attribution} = gear_attribution(sport)
    GearUsage.usage(gear, runs, attribution)
  end

  @doc "La paire d'une seance, et d'ou vient l'attribution, ou `nil`."
  @spec gear_of(Activity.t()) :: %{gear: Gear.t(), how: GearUsage.how()} | nil
  def gear_of(%Activity{id: id, local_date: date, sport: sport}) do
    gear = list_gear()

    links =
      Map.new(
        Repo.all(
          from l in ActivityGear, where: l.activity_id == ^id, select: {l.activity_id, l.gear_id}
        )
      )

    with true <- sport == "run",
         {gear_id, how} <-
           Map.get(GearUsage.attribute(gear, [%{id: id, local_date: date}], links), id) do
      %{gear: Enum.find(gear, &(&1.id == gear_id)), how: how}
    else
      _none -> nil
    end
  end

  defp gear_attribution(sport) do
    gear = list_gear()
    runs = Repo.all(from a in Activity, where: a.sport == ^sport, order_by: [asc: a.started_at])
    links = Map.new(Repo.all(from l in ActivityGear, select: {l.activity_id, l.gear_id}))

    {gear, runs, GearUsage.attribute(gear, runs, links)}
  end

  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second)

  defp maybe_sport(query, nil), do: query
  defp maybe_sport(query, sport), do: where(query, [a], a.sport == ^sport)

  defp maybe_since(query, nil), do: query
  defp maybe_since(query, %Date{} = since), do: where(query, [a], a.local_date >= ^since)

  # -- athlete ----------------------------------------------------------------

  @doc """
  L'athlete, avec ses reperes cardiaques completes depuis l'historique.

  La FC max observee sur l'ensemble des seances est une meilleure estimation
  que `220 - age`, qui a une erreur type de plus de dix battements. La valeur
  saisie a la main reste prioritaire quand elle existe.
  """
  @spec athlete() :: Athlete.t()
  def athlete do
    athlete = Repo.get!(Athlete, 1)

    %{
      athlete
      | hr_max: athlete.hr_max || observed_hr_max(),
        hr_rest: athlete.hr_rest || 50
    }
  end

  def update_athlete(attrs) do
    Repo.get!(Athlete, 1)
    |> Athlete.changeset(attrs)
    |> Repo.update()
  end

  defp observed_hr_max do
    Repo.one(from a in Activity, select: max(a.max_hr))
  end
end
