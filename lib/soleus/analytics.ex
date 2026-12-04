defmodule Soleus.Analytics do
  @moduledoc """
  Le moteur : metriques par seance, charge quotidienne, modeles, projections.

  Le decoupage suit trois echelles de temps, et chacune est materialisee parce
  qu'elle depend de la precedente :

    1. **par seance** — TRIMP, charge, decouplage. Depend du fichier seul.
    2. **par jour** — Banister. Depend de la veille, donc se deroule en serie.
    3. **par periode** — vitesse critique, endurance, VDOT. Depend d'une
       fenetre glissante d'efforts records.

  La projection se lit au dessus du niveau 3 : c'est la pente de la vitesse
  critique dans le temps.
  """

  import Ecto.Query

  alias Soleus.Analytics.{
    CriticalSpeed,
    DailyLoad,
    Decoupling,
    Durability,
    Endurance,
    Load,
    MeanMaximal,
    ModelFit,
    Pace,
    Race,
    Regression,
    Risk,
    Segments,
    SessionKind,
    Splits,
    Vdot,
    Workouts,
    Zones
  }

  alias Soleus.Repo
  alias Soleus.Training

  # Fenetre d'ajustement des modeles. 90 jours est le compromis d'usage : plus
  # court, le nuage d'efforts records est trop maigre pour ajuster deux
  # parametres ; plus long, on melange deux etats de forme differents et
  # l'ajustement decrit un athlete qui n'existe plus.
  @fit_window_days 90

  # Fenetre de la tendance de vitesse critique. Douze semaines plutot qu'un an :
  # chez un coureur dont le volume varie d'un mois a l'autre, une droite sur
  # douze mois additionne montees et creux et conclut a une progression nulle
  # — c'est ce qui faisait annoncer 62 semaines pour un 10 km sous 50 minutes.
  @trend_window_days 84

  # Plafond du rythme de depart, en fraction de vitesse critique par semaine.
  # Au dela, la pente mesure une reprise apres une coupure plutot qu'une
  # progression, et l'extrapoler promettrait des gains qui ne viendront pas.
  @max_weekly_gain 0.01

  # Les distances pour lesquelles on publie une prediction.
  @race_distances [1500.0, 3000.0, 5000.0, 10_000.0, 21_097.5, 42_195.0]

  # Colonnes reecrites par la reconstruction de la serie de charge. La date est
  # la cle du conflit et reste donc en dehors.
  @daily_load_columns [
    :load,
    :distance_m,
    :moving_time_s,
    :activity_count,
    :ctl,
    :atl,
    :tsb,
    :ramp_rate,
    :updated_at
  ]

  def fit_window_days, do: @fit_window_days
  def race_distances, do: @race_distances

  # -- niveau 1 : par seance --------------------------------------------------

  @doc """
  Calcule et enregistre les metriques derivees d'une seance.

  La vitesse critique du moment est passee en argument plutot que relue ici :
  analyser un lot de 500 activites importees ne doit pas refaire la meme
  requete 500 fois.
  """
  @spec analyze_activity(map(), map(), CriticalSpeed.t() | nil) :: {:ok, map()} | {:error, term()}
  def analyze_activity(activity, athlete, cs_fit) do
    series = Training.load_series(activity)

    {load, _source} = Load.score(activity, athlete, cs_fit) || {nil, nil}

    Training.update_metrics(activity, %{
      trimp: Load.trimp(activity, athlete),
      load: load,
      intensity_factor: Load.intensity_factor(activity, cs_fit && cs_fit.cs_ms),
      decoupling: series && Decoupling.compute(series),
      analyzed_at: DateTime.utc_now() |> DateTime.truncate(:second)
    })
  end

  @doc "Analyse toutes les seances en attente, puis recalcule la charge."
  @spec analyze_pending() :: {:ok, non_neg_integer()}
  def analyze_pending do
    athlete = Training.athlete()
    cs_fit = current_cs_fit("run")

    count =
      Training.unanalyzed_activities()
      |> Enum.reduce(0, fn activity, done ->
        case analyze_activity(activity, athlete, cs_fit) do
          {:ok, _} -> done + 1
          _ -> done
        end
      end)

    if count > 0, do: rebuild_daily_loads()

    {:ok, count}
  end

  # -- niveau 2 : par jour ----------------------------------------------------

  @doc """
  Recalcule la serie de charge quotidienne depuis la premiere activite.

  La serie est reconstruite en entier et non mise a jour en place. C'est
  volontaire : les moyennes exponentielles se propagent, donc un import qui
  ajoute une seance d'il y a trois mois invalide tout ce qui suit. Recalculer
  quelques milliers de jours coute quelques millisecondes, la ou une mise a
  jour incrementale serait une source de divergence silencieuse.
  """
  @spec rebuild_daily_loads() :: {:ok, non_neg_integer()} | {:ok, :empty}
  def rebuild_daily_loads do
    case Training.first_activity_date() do
      nil ->
        {:ok, :empty}

      first ->
        today = Date.utc_today()
        totals = Training.daily_totals(first, today) |> Map.new(&{&1.date, &1})

        rows =
          first
          |> Date.range(today)
          # Les jours de repos doivent figurer dans la serie avec une charge
          # nulle. Sans eux, la fatigue aigue ne redescendrait jamais et la
          # forme serait structurellement sous-estimee.
          |> Enum.map(fn date ->
            totals
            |> Map.get(date, %{})
            |> then(
              &%{
                date: date,
                load: to_float(&1[:load]),
                distance_m: to_float(&1[:distance_m]),
                moving_time_s: &1[:moving_time_s] || 0,
                activity_count: &1[:activity_count] || 0
              }
            )
          end)
          |> Load.banister()
          |> Enum.map(fn row ->
            row
            |> Map.put(:inserted_at, timestamp())
            |> Map.put(:updated_at, timestamp())
          end)

        {count, _} =
          Repo.insert_all(DailyLoad, rows,
            on_conflict: {:replace, @daily_load_columns},
            conflict_target: [:date]
          )

        {:ok, count}
    end
  end

  @doc "La serie de charge des `days` derniers jours."
  @spec load_series(pos_integer()) :: [DailyLoad.t()]
  def load_series(days \\ 180) do
    since = Date.add(Date.utc_today(), -days)

    Repo.all(from d in DailyLoad, where: d.date >= ^since, order_by: [asc: d.date])
  end

  # Les moyennes exponentielles du rapport aigu sur chronique ont besoin d'un
  # amorcage : quatre constantes chroniques avant la periode affichee.
  @risk_warmup_days 112

  @doc """
  Indicateurs de risque de blessure sur les `days` derniers jours. Voir
  `Soleus.Analytics.Risk`.
  """
  @spec injury_risk(pos_integer()) :: %{days: [Risk.day()], summary: map()}
  def injury_risk(days \\ 90) do
    since = Date.add(Date.utc_today(), -days)

    rows =
      (days + @risk_warmup_days)
      |> load_series()
      |> Risk.series()
      |> Enum.filter(&(Date.compare(&1.date, since) != :lt))

    %{days: rows, summary: Risk.summary(rows)}
  end

  @doc """
  Resistance a la fatigue sur la fenetre glissante des modeles : les meilleurs
  efforts commences apres une heure, rapportes aux meilleurs efforts frais.
  Voir `Soleus.Analytics.Durability`.
  """
  @spec durability(String.t(), Date.t()) :: map()
  def durability(sport \\ "run", on \\ Date.utc_today()) do
    from = Date.add(on, -@fit_window_days)
    min_elapsed = Durability.after_s() + Enum.min(Durability.durations())

    late =
      sport
      |> Training.activities_between(from, on)
      |> Enum.filter(&((&1.elapsed_time_s || 0) > min_elapsed))
      |> Enum.map(fn activity ->
        efforts =
          activity.id
          |> Training.load_series()
          |> then(&(&1 && MeanMaximal.grid(&1)))
          |> Durability.late_bests(Durability.after_s(), Durability.durations())

        %{activity: activity, efforts: efforts}
      end)

    fresh =
      sport |> Training.best_effort_curve(from, on) |> Map.new(&{&1.duration_s, &1.speed_ms})

    {threshold, _samples} = Zones.threshold_hr(sport)

    Durability.compare(late, fresh, threshold)
  end

  @doc "L'etat de forme le plus recent."
  @spec current_form() :: DailyLoad.t() | nil
  def current_form do
    Repo.one(from d in DailyLoad, order_by: [desc: d.date], limit: 1)
  end

  # -- niveau 3 : modeles -----------------------------------------------------

  @doc """
  Ajuste les modeles sur la fenetre glissante et enregistre le resultat.

  Un enregistrement par jour : c'est l'historique de ces ajustements qui rend
  la projection possible, puisque c'est la derive de la vitesse critique qu'on
  extrapole.
  """
  @spec fit_models(String.t(), Date.t()) :: {:ok, ModelFit.t()} | {:error, term()}
  def fit_models(sport \\ "run", on \\ Date.utc_today()) do
    from_date = Date.add(on, -@fit_window_days)
    curve = Training.best_effort_curve(sport, from_date, on)

    cs = CriticalSpeed.fit(curve) |> ok_or_nil()
    endurance = Endurance.fit(curve) |> ok_or_nil()
    {predictions, exponent, source} = predictions(cs, endurance, curve)

    attrs = %{
      fitted_on: on,
      sport: sport,
      window_days: @fit_window_days,
      cs_ms: cs && cs.cs_ms,
      d_prime_m: cs && cs.d_prime_m,
      r2: cs && cs.r2,
      # Le nombre de points sur lesquels **le modele** a ete ajuste, et non la
      # longueur de la courbe. Les deux different beaucoup : une courbe de 20
      # paliers n'en a que 8 dans la plage de validite de la vitesse critique,
      # et afficher 20 a cote d'un R2 donnerait une confiance usurpee.
      sample_count: (cs && cs.sample_count) || length(curve),
      vdot: vdot_from(predictions),
      endurance_exponent: exponent,
      exponent_source: source,
      predictions: predictions
    }

    %ModelFit{}
    |> ModelFit.changeset(attrs)
    |> Repo.insert(
      on_conflict:
        {:replace,
         [
           :cs_ms,
           :d_prime_m,
           :r2,
           :sample_count,
           :vdot,
           :endurance_exponent,
           :exponent_source,
           :predictions,
           :updated_at
         ]},
      conflict_target: [:fitted_on, :sport, :window_days]
    )
  end

  @doc "Le dernier ajustement enregistre pour un sport."
  @spec current_fit(String.t()) :: ModelFit.t() | nil
  def current_fit(sport \\ "run") do
    Repo.one(
      from f in ModelFit,
        where: f.sport == ^sport and f.window_days == @fit_window_days,
        order_by: [desc: f.fitted_on],
        limit: 1
    )
  end

  @doc "L'historique des ajustements, pour les graphes de progression."
  @spec fit_history(String.t(), pos_integer()) :: [ModelFit.t()]
  def fit_history(sport \\ "run", days \\ 365) do
    since = Date.add(Date.utc_today(), -days)

    Repo.all(
      from f in ModelFit,
        where: f.sport == ^sport and f.window_days == @fit_window_days and f.fitted_on >= ^since,
        where: not is_nil(f.cs_ms),
        order_by: [asc: f.fitted_on]
    )
  end

  defp current_cs_fit(sport) do
    case current_fit(sport) do
      %ModelFit{cs_ms: cs, d_prime_m: d} when is_number(cs) and is_number(d) ->
        %{cs_ms: cs, d_prime_m: d, r2: 1.0, sample_count: 0}

      _ ->
        nil
    end
  end

  # -- predictions ------------------------------------------------------------

  # Au dela de cette duree, le modele a deux parametres devient optimiste : il
  # ignore la fatigue, qui est precisement ce qui domine sur un semi.
  @cs_max_duration 1200

  # Exposant de Riegel publie, mesure sur une population. Le repli quand la
  # courbe de l'athlete ne permet pas d'en ajuster un personnel.
  @literature_exponent 1.06

  # Ecart tolere entre la loi de puissance et le modele de vitesse critique au
  # sommet de la plage ou les deux sont censes concorder.
  @consistency_tolerance 0.03

  @doc """
  Temps predits par distance, en secondes.

  Rend `{predictions, exponent, source}` : l'exposant et son origine comptent
  autant que les temps, puisqu'ils disent si les predictions longues sont
  calees sur l'athlete ou sur une moyenne de population.

  ## Comment le modele est choisi

  Le modele de vitesse critique sert jusqu'a vingt minutes, ou sa linearite est
  etablie. Au dela, on extrapole par Riegel depuis une performance de reference
  prise au sommet de cette plage.

  ## Pourquoi pas la loi de puissance directement

  Parce qu'une courbe de meilleurs efforts tiree de l'entrainement n'est
  maximale que la ou l'athlete a reellement couru fort. Les paliers de deux a
  vingt minutes sont couverts par le fractionne et le seuil ; ceux d'une heure
  ne le sont que par les sorties longues, courues en footing. Ajuster un
  exposant d'endurance sur ces points-la mesure la lenteur des footings, pas
  l'endurance.

  C'est l'erreur qui donnait un 5 000 m predit trois minutes plus lent que ce
  que le modele de vitesse critique annoncait sur la meme base. D'ou le test de
  coherence `consistent?/2` : l'exposant personnel n'est retenu que si les deux
  modeles se rejoignent la ou ils se chevauchent.
  """
  @spec predictions(CriticalSpeed.t() | nil, Endurance.t() | nil, [map()]) ::
          {map(), float(), String.t()}
  def predictions(cs, endurance, curve \\ []) do
    {exponent, source} = endurance_exponent(cs, endurance)

    predictions =
      @race_distances
      |> Enum.map(&{&1, predict_distance(&1, cs, exponent, curve)})
      |> Enum.reject(fn {_d, t} -> is_nil(t) or t <= 0 end)
      |> Map.new(fn {d, t} -> {format_key(d), Float.round(t, 1)} end)

    {predictions, exponent, source}
  end

  defp endurance_exponent(cs, endurance) do
    if cs && endurance && consistent?(cs, endurance) do
      {endurance.riegel_exponent, "personal"}
    else
      {@literature_exponent, "literature"}
    end
  end

  # Les deux modeles sont confrontes a vingt minutes, la seule duree ou ils sont
  # tous les deux dans leur domaine de validite. Un ecart de plus de 3 % sur la
  # vitesse signifie que le haut de la courbe est mou, et que l'exposant
  # ajuste dessus ne decrit pas l'endurance de l'athlete.
  defp consistent?(cs, endurance) do
    with from_cs when is_number(from_cs) <- CriticalSpeed.speed_for(cs, @cs_max_duration),
         distance when is_number(distance) <- power_law_distance(endurance, @cs_max_duration),
         true <- from_cs > 0 do
      abs(distance / @cs_max_duration - from_cs) / from_cs < @consistency_tolerance
    else
      _ -> false
    end
  end

  defp power_law_distance(%{log_a: log_a, b: b}, duration) do
    :math.exp(log_a + b * :math.log(duration))
  end

  defp predict_distance(distance, cs, exponent, curve) do
    cs_estimate = cs && CriticalSpeed.predict(cs, distance)

    cond do
      is_number(cs_estimate) and cs_estimate <= @cs_max_duration -> cs_estimate
      cs -> riegel_from_cs(cs, distance, exponent)
      true -> riegel_fallback(distance, curve)
    end
  end

  # L'ancrage se fait sur la performance que le modele de vitesse critique
  # predit au sommet de sa plage, et non sur un effort brut de la courbe : cette
  # valeur est lissee par l'ajustement, donc moins sensible a une seule seance
  # exceptionnelle ou a un GPS fantaisiste.
  defp riegel_from_cs(cs, distance, exponent) do
    anchor_distance = cs.cs_ms * @cs_max_duration + cs.d_prime_m

    Endurance.riegel(anchor_distance, @cs_max_duration * 1.0, distance, exponent)
  end

  defp riegel_fallback(distance, curve) do
    # Sans aucun ajustement, on s'ancre sur l'effort le plus long disponible :
    # Riegel extrapole mieux vers le haut depuis une base longue que depuis un
    # sprint. C'est le cas du premier import, ou il vaut mieux une estimation
    # grossiere qu'un tableau vide.
    case Enum.max_by(curve, & &1.duration_s, fn -> nil end) do
      nil -> nil
      anchor -> Endurance.riegel(anchor.distance_m, anchor.duration_s, distance)
    end
  end

  defp vdot_from(predictions) do
    # Le VDOT se lit sur le 5 000 m : c'est la distance ou la formule de
    # Daniels est la mieux calee, et la plus souvent couverte a l'entrainement.
    case Map.get(predictions, "5000") do
      time when is_number(time) -> Vdot.from_performance(5000, time)
      _ -> nil
    end
  end

  # -- calibration ------------------------------------------------------------

  @doc """
  Back-test du moteur : sa prediction d'alors contre l'effort reel.

  Le projet corrige deja ses contradictions internes (projection contre
  prediction, plan contre projection). Restait la confrontation la plus directe
  : le moteur dit-il vrai face a la realite ? Chaque fois que l'athlete a battu
  son record sur une distance, on reprend le modele ajuste **la veille** — donc
  avant que la performance n'entre dans sa fenetre — et on lit le temps qu'il
  predisait. L'ecart au temps couru est l'erreur du moteur ce jour-la.

  On ne retient que les efforts qui etaient des records a l'instant ou ils ont
  ete courus : une prediction se juge contre une performance maximale, pas
  contre un kilometre tranquille au milieu d'une sortie longue. Les efforts
  anterieurs au premier ajustement sont ignores, faute de modele a confronter.

  `backtest/2` est la forme pure, testable sans base.
  """
  @spec calibration(String.t()) :: [map()]
  def calibration(sport \\ "run") do
    backtest(Training.distance_efforts(sport), model_fits_desc(sport))
  end

  @doc false
  @spec backtest([map()], [map()]) :: [map()]
  def backtest(efforts, fits) do
    efforts
    |> progressive_bests()
    |> Enum.map(&backtest_point(&1, fits))
    |> Enum.reject(&is_nil/1)
    |> Enum.reverse()
  end

  # Parcours chronologique : un effort n'est garde que s'il bat le meilleur
  # temps vu jusque-la sur sa distance. Les efforts sont deja ordonnes par date
  # puis par duree, donc le plus rapide d'une meme journee passe en premier.
  # Chaque record garde le temps qu'il a battu, `nil` pour le tout premier.
  defp progressive_bests(efforts) do
    efforts
    |> Enum.reduce({%{}, []}, fn effort, {best, kept} ->
      case Map.get(best, effort.distance_m) do
        previous when is_integer(previous) and previous <= effort.duration_s ->
          {best, kept}

        previous ->
          {Map.put(best, effort.distance_m, effort.duration_s),
           [Map.put(effort, :previous_s, previous) | kept]}
      end
    end)
    |> elem(1)
    |> Enum.reverse()
  end

  defp backtest_point(effort, fits) do
    key = format_key(effort.distance_m)
    cutoff = Date.add(effort.local_date, -1)

    fit =
      Enum.find(fits, fn fit ->
        Date.compare(fit.fitted_on, cutoff) != :gt and is_number(fit.predictions[key])
      end)

    case fit do
      nil ->
        nil

      %{predictions: predictions, fitted_on: fitted_on} ->
        predicted = predictions[key] * 1.0
        actual = effort.duration_s * 1.0

        %{
          date: effort.local_date,
          distance_m: effort.distance_m,
          actual_s: actual,
          predicted_s: predicted,
          error: (predicted - actual) / actual,
          fitted_on: fitted_on,
          activity_id: effort.activity_id
        }
    end
  end

  defp model_fits_desc(sport) do
    Repo.all(
      from f in ModelFit,
        where: f.sport == ^sport and f.window_days == @fit_window_days,
        order_by: [desc: f.fitted_on],
        select: %{fitted_on: f.fitted_on, predictions: f.predictions}
    )
  end

  @doc """
  Les records battus sur une plage de dates, avec le temps qu'ils ont battu.

  Meme definition que la calibration : un effort compte s'il etait le meilleur
  sur sa distance **au moment ou il a ete couru**. `previous_s` vaut `nil`
  pour une distance courue pour la premiere fois.
  """
  @spec records_between(String.t(), Date.t(), Date.t()) :: [map()]
  def records_between(sport, from, to) do
    sport
    |> Training.distance_efforts()
    |> progressive_bests()
    |> Enum.filter(fn effort ->
      Date.compare(effort.local_date, from) != :lt and Date.compare(effort.local_date, to) != :gt
    end)
    |> Enum.sort_by(& &1.distance_m)
  end

  @doc "Le dernier ajustement anterieur ou egal a une date."
  @spec fit_on(String.t(), Date.t()) :: ModelFit.t() | nil
  def fit_on(sport, date) do
    Repo.one(
      from f in ModelFit,
        where: f.sport == ^sport and f.window_days == @fit_window_days,
        where: f.fitted_on <= ^date and not is_nil(f.cs_ms),
        order_by: [desc: f.fitted_on],
        limit: 1
    )
  end

  # -- courses ----------------------------------------------------------------

  # Un effort record compte comme meilleur temps anterieur sur la distance
  # d'une course s'il en est a moins de 3 % : un 10 km officiel mesure 10,1 km
  # au GPS.
  @race_distance_tolerance 0.03

  @doc """
  Le temps que le moteur predisait pour une distance, avec le modele ajuste
  la veille d'une date. Meme cascade que `predictions/3`.
  """
  @spec predicted_time(String.t(), number(), Date.t()) :: float() | nil
  def predicted_time(sport, distance_m, date) do
    case fit_on(sport, Date.add(date, -1)) do
      nil ->
        nil

      fit ->
        exponent = fit.endurance_exponent || @literature_exponent
        predict_distance(distance_m, cs_of(fit), exponent, [])
    end
  end

  @doc """
  Analyse d'une course. Voir `Soleus.Analytics.Race`.

  Decode les series de la seance, sauf si l'appelant passe deja ses portions
  kilometriques : a n'appeler que pour une course affichee.
  """
  @spec race_analysis(Training.Activity.t(), [map()] | nil) :: map()
  def race_analysis(activity, splits \\ nil) do
    splits = splits || race_splits(activity)

    Race.analyze(
      activity,
      splits,
      activity.distance_m &&
        predicted_time(activity.sport, activity.distance_m, activity.local_date),
      previous_best(activity)
    )
  end

  @doc "Toutes les courses d'un sport, analysees, de la plus recente a la plus ancienne."
  @spec races(String.t()) :: [map()]
  def races(sport \\ "run") do
    sport |> Training.races() |> Enum.map(&race_analysis/1)
  end

  defp race_splits(activity) do
    case Training.load_series(activity) do
      nil -> []
      series -> Splits.per_kilometer(series)
    end
  end

  defp previous_best(%{distance_m: distance} = activity) when is_number(distance) do
    activity.sport
    |> Training.distance_efforts()
    |> Enum.filter(fn effort ->
      Date.before?(effort.local_date, activity.local_date) and
        abs(effort.distance_m - distance) / distance <= @race_distance_tolerance
    end)
    |> Enum.map(& &1.duration_s)
    |> Enum.min(fn -> nil end)
  end

  defp previous_best(_activity), do: nil

  # -- types de seance --------------------------------------------------------

  @doc """
  Le type de chaque course d'une liste, indexe par identifiant.

  Chaque seance est classee avec la vitesse critique ajustee **a sa date**
  (voir `Soleus.Analytics.SessionKind`). Les autres sports sont absents de la
  map : la classification repose sur la vitesse critique de course a pied, et
  n'a pas de sens pour un velo.
  """
  @spec session_kinds([map()]) :: %{integer() => SessionKind.kind()}
  def session_kinds(activities) do
    runs = Enum.filter(activities, &(&1.sport == "run"))

    case runs do
      [] ->
        %{}

      runs ->
        laps = Training.laps_by_activity(Enum.map(runs, & &1.id))
        history = cs_history("run")

        Map.new(runs, fn activity ->
          kind =
            SessionKind.classify(
              activity,
              Map.get(laps, activity.id, []),
              cs_on(history, activity.local_date)
            )

          {activity.id, kind}
        end)
    end
  end

  @doc "Historique `{date, vitesse critique}` des ajustements, trie."
  @spec cs_history(String.t()) :: [{Date.t(), float()}]
  def cs_history(sport) do
    Repo.all(
      from f in ModelFit,
        where: f.sport == ^sport and f.window_days == @fit_window_days and not is_nil(f.cs_ms),
        order_by: [asc: f.fitted_on],
        select: {f.fitted_on, f.cs_ms}
    )
  end

  @doc """
  La vitesse critique en vigueur a une date, dans un historique trie.

  Une seance anterieure au premier ajustement prend celui-ci : mieux vaut une
  forme legerement posterieure que pas de repere du tout.
  """
  @spec cs_on([{Date.t(), float()}], Date.t()) :: float() | nil
  def cs_on([], _date), do: nil

  def cs_on([{_first_date, first_cs} | _rest] = history, date) do
    history
    |> Enum.take_while(fn {fitted_on, _cs} -> Date.compare(fitted_on, date) != :gt end)
    |> List.last()
    |> case do
      {_fitted_on, cs} -> cs
      nil -> first_cs
    end
  end

  @doc """
  Repartition d'une liste de seances par type : nombre, distance, temps, et
  part du temps en mouvement.
  """
  @spec kind_breakdown([map()], %{integer() => SessionKind.kind()}) :: [map()]
  def kind_breakdown(activities, kinds) do
    classified = Enum.filter(activities, &Map.has_key?(kinds, &1.id))
    total = classified |> Enum.map(&(&1.moving_time_s || 0)) |> Enum.sum()

    Enum.map(SessionKind.kinds(), fn kind ->
      group = Enum.filter(classified, &(kinds[&1.id] == kind))
      time = group |> Enum.map(&(&1.moving_time_s || 0)) |> Enum.sum()

      %{
        kind: kind,
        label: SessionKind.label(kind),
        count: length(group),
        distance_m: group |> Enum.map(&(&1.distance_m || 0.0)) |> Enum.sum(),
        moving_time_s: time,
        share: if(total > 0, do: time / total * 100, else: 0.0)
      }
    end)
  end

  # -- segments ---------------------------------------------------------------

  @doc """
  Les segments personnels d'un sport, detectes sur tous les traces GPS.

  Decode toutes les series de l'historique : a n'appeler qu'en arrivant sur
  la page qui les affiche. Voir `Soleus.Analytics.Segments`.
  """
  @spec segments(String.t()) :: [map()]
  def segments(sport \\ "run") do
    sport
    |> Training.gps_activities()
    |> Enum.flat_map(fn {id, date} ->
      case Training.load_series(id) do
        nil -> []
        series -> id |> Segments.track(date, series) |> List.wrap()
      end
    end)
    |> Segments.detect()
  end

  # -- seances repetees -------------------------------------------------------

  @doc """
  Les seances de series qui reviennent, regroupees par structure. Voir
  `Soleus.Analytics.Workouts`.
  """
  @spec workouts(String.t()) :: [map()]
  def workouts(sport \\ "run") do
    activities = Training.activities_between(sport, ~D[1970-01-01], Date.utc_today())
    laps = activities |> Enum.map(& &1.id) |> Training.laps_by_activity()

    activities
    |> Enum.map(&Workouts.session(&1, Map.get(laps, &1.id, [])))
    |> Workouts.group()
  end

  @doc """
  La structure d'une seance et sa place parmi celles qui la rejouent, ou
  `nil` si elle n'a pas de structure reconnue ou qu'elle est la seule.
  """
  @spec workout_of(Training.Activity.t()) :: map() | nil
  def workout_of(activity) do
    laps = activity.id |> List.wrap() |> Training.laps_by_activity() |> Map.get(activity.id, [])

    case Workouts.signature(laps) do
      nil -> nil
      signature -> activity.sport |> workouts() |> Enum.find(&(&1.signature == signature))
    end
  end

  # -- efficacite aerobie -----------------------------------------------------

  # Seules les sorties regulieres renseignent l'efficacite : sur un fractionne,
  # la frequence moyenne melange series et recuperations, et le rapport ne
  # mesure plus rien. Vingt minutes au moins, pour que l'inertie cardiaque du
  # debut ne pese pas sur toute la moyenne.
  @efficiency_kinds [:easy, :long, :recovery]
  @efficiency_min_s 1200

  @doc """
  Efficacite aerobie sur une plage : la distance parcourue par battement de
  coeur sur les sorties en endurance, et sa tendance.

  C'est le premier indicateur a bouger quand l'endurance progresse — avant la
  vitesse critique, qui ne se mesure que sur des efforts maximaux. A frequence
  egale, on court plus vite ; a allure egale, le coeur bat moins.

  L'allure retenue est celle corrigee de la pente quand Garmin la fournit, pour
  qu'une sortie vallonnee ne passe pas pour une contre-performance.

  Rend les points et un resume : la frequence de reference (mediane des
  sorties), l'allure qu'elle donnait en debut et en fin de periode selon la
  droite de tendance, et la mediane de la derive cardiaque.
  """
  @spec aerobic_efficiency(String.t(), Date.t(), Date.t()) :: map()
  def aerobic_efficiency(sport, from, to) do
    activities = Training.activities_between(sport, from, to)

    activities
    |> efficiency_points(session_kinds(activities))
    |> efficiency_summary()
  end

  @doc false
  @spec efficiency_points([map()], map()) :: [map()]
  def efficiency_points(activities, kinds) do
    activities
    |> Enum.filter(&efficiency_candidate?(&1, kinds))
    |> Enum.map(fn activity ->
      speed = activity.grade_adjusted_speed_ms || activity.avg_speed_ms

      %{
        date: activity.local_date,
        activity_id: activity.id,
        ef: speed * 60 / activity.avg_hr,
        avg_hr: activity.avg_hr,
        speed_ms: speed,
        decoupling: activity.decoupling
      }
    end)
    |> Enum.sort_by(& &1.date, Date)
  end

  defp efficiency_candidate?(activity, kinds) do
    kinds[activity.id] in @efficiency_kinds and
      is_integer(activity.avg_hr) and activity.avg_hr > 0 and
      is_number(activity.avg_speed_ms) and activity.avg_speed_ms > 0 and
      (activity.moving_time_s || 0) >= @efficiency_min_s
  end

  @doc false
  @spec efficiency_summary([map()]) :: map()
  def efficiency_summary(points) do
    base = %{
      points: points,
      ref_hr: points |> Enum.map(& &1.avg_hr) |> median_of() |> round_or_nil(),
      decoupling: points |> Enum.map(& &1.decoupling) |> Enum.reject(&is_nil/1) |> median_of(),
      start_speed_ms: nil,
      end_speed_ms: nil,
      change_pct: nil,
      r2: nil
    }

    case efficiency_trend(points) do
      {:ok, %{start_ef: start_ef, end_ef: end_ef, r2: r2}} ->
        %{
          base
          | start_speed_ms: start_ef * base.ref_hr / 60,
            end_speed_ms: end_ef * base.ref_hr / 60,
            change_pct: (end_ef - start_ef) / start_ef * 100,
            r2: r2
        }

      :error ->
        base
    end
  end

  # Six sorties sur trois semaines au moins : en dessous, la pente se lit sur
  # deux ou trois seances et dit surtout la meteo du jour.
  defp efficiency_trend(points) when length(points) < 6, do: :error

  defp efficiency_trend(points) do
    first = hd(points).date
    span = Date.diff(List.last(points).date, first)

    with true <- span >= 21,
         {:ok, reg} <-
           points |> Enum.map(&{Date.diff(&1.date, first) * 1.0, &1.ef}) |> Regression.ols(),
         start_ef = reg.intercept,
         true <- start_ef > 0 do
      {:ok, %{start_ef: start_ef, end_ef: reg.intercept + reg.slope * span, r2: reg.r2}}
    else
      _no_trend -> :error
    end
  end

  defp median_of([]), do: nil

  defp median_of(values) do
    sorted = Enum.sort(values)
    count = length(sorted)
    middle = div(count, 2)

    if rem(count, 2) == 1,
      do: Enum.at(sorted, middle) * 1.0,
      else: (Enum.at(sorted, middle - 1) + Enum.at(sorted, middle)) / 2
  end

  defp round_or_nil(nil), do: nil
  defp round_or_nil(value), do: round(value)

  # -- projection -------------------------------------------------------------

  @doc """
  Projette la progression de la vitesse critique et date un objectif.

  La methode, et ses limites, en clair : on mesure la tendance recente de la
  vitesse critique (voir `progression/1`), on la prolonge en l'amortissant, et
  on recalcule le temps predit en gardant la reserve anaerobie et l'exposant
  d'endurance a leur valeur actuelle.

  Le resultat se lit comme une tendance, pas comme une promesse. Au dela de
  six mois, `horizon_days` cesse d'etre credible et la fonction refuse de
  repondre.
  """
  @spec project(number(), number(), keyword()) :: {:ok, map()} | {:error, atom()}
  def project(distance_m, goal_time_s, opts \\ []) do
    sport = Keyword.get(opts, :sport, "run")
    horizon = Keyword.get(opts, :horizon_days, 180)
    history = fit_history(sport, Keyword.get(opts, :lookback_days, @trend_window_days))

    with {:ok, trend} <- trend_of(history),
         %ModelFit{} = latest <- current_fit(sport),
         true <- is_number(latest.d_prime_m) do
      resolve_goal(trend, latest, distance_m, goal_time_s, horizon)
    else
      :error -> {:error, :not_enough_history}
      nil -> {:error, :no_model}
      false -> {:error, :no_model}
      other -> other
    end
  end

  @doc """
  Tendance de la vitesse critique, en m/s par jour.

  Expose publiquement parce que deux fonctionnalites en dependent — la
  projection d'objectif et le plan d'entrainement — et que les laisser
  calculer chacune la leur produirait deux rythmes de progression differents
  affiches dans la meme application.

  La pente vient des moindres carres sur la fenetre, et non de l'ecart entre
  le premier et le dernier point : deux extremites bruitees suffiraient a
  inventer une progression que le nuage ne montre pas.
  """
  @spec cs_trend(String.t(), pos_integer()) :: {:ok, map()} | :error
  def cs_trend(sport \\ "run", lookback_days \\ @trend_window_days) do
    sport |> fit_history(lookback_days) |> trend_of()
  end

  @doc """
  Modele de progression de la vitesse critique, partage par la projection
  d'objectif et par le plan d'entrainement.

  Le rythme de depart est la tendance des douze dernieres semaines, ramenee en
  fraction de vitesse critique par semaine et plafonnee a 1 %. Il n'est pas
  prolonge en ligne droite : le gain ralentit de facon exponentielle, avec une
  constante de temps egale a la fenetre mesuree. Une tendance ne vaut que sur
  la duree ou on l'a observee, et une remise en forme s'essouffle a mesure
  qu'on retrouve son niveau. Le gain cumule est donc borne par
  `weekly_gain * tau_weeks`, au lieu de croitre sans fin.

  Rend `:error` quand la tendance recente est absente ou nulle : l'appelant
  decide alors s'il retombe sur un rythme generique.
  """
  @spec progression(String.t()) :: {:ok, map()} | :error
  def progression(sport \\ "run") do
    with {:ok, trend} <- cs_trend(sport),
         %ModelFit{cs_ms: cs} when is_number(cs) and cs > 0 <- current_fit(sport),
         {:ok, model} <- progression_of(trend, cs) do
      {:ok, model}
    else
      _no_progression -> :error
    end
  end

  defp progression_of(%{slope: slope} = trend, cs) when slope > 0 do
    {:ok,
     %{
       weekly_gain: min(slope * 7 / cs, @max_weekly_gain),
       tau_weeks: @trend_window_days / 7,
       trend: trend
     }}
  end

  defp progression_of(_trend, _cs), do: :error

  @doc """
  Gain cumule de vitesse critique, en fraction, apres `weeks` semaines.

  Un modele dont `tau_weeks` vaut `:infinity` progresse en ligne droite :
  c'est la forme du rythme generique de repli.
  """
  @spec cumulative_gain(map(), number()) :: float()
  def cumulative_gain(_model, weeks) when weeks <= 0, do: 0.0
  def cumulative_gain(%{weekly_gain: rate, tau_weeks: :infinity}, weeks), do: rate * weeks

  def cumulative_gain(%{weekly_gain: rate, tau_weeks: tau}, weeks),
    do: rate * tau * (1 - :math.exp(-weeks / tau))

  @doc """
  Semaines necessaires pour un gain cumule `gain`, ou `nil` s'il depasse le
  plateau du modele.
  """
  @spec weeks_for_gain(map(), number()) :: float() | nil
  def weeks_for_gain(_model, gain) when gain <= 0, do: 0.0
  def weeks_for_gain(%{weekly_gain: rate}, _gain) when rate <= 0, do: nil
  def weeks_for_gain(%{weekly_gain: rate, tau_weeks: :infinity}, gain), do: gain / rate

  def weeks_for_gain(%{weekly_gain: rate, tau_weeks: tau}, gain) do
    ceiling = rate * tau
    if gain < ceiling, do: -tau * :math.log(1 - gain / ceiling)
  end

  # Au moins six ajustements etales sur quatre semaines. En dessous, la pente
  # se calcule sur du bruit : deux semaines d'affilee avec une seule seance de
  # qualite suffisent a faire croire a une progression fulgurante.
  defp trend_of(history) when length(history) < 6, do: :error

  defp trend_of(history) do
    first = hd(history).fitted_on

    if Date.diff(List.last(history).fitted_on, first) < 28 do
      :error
    else
      points = Enum.map(history, &{Date.diff(&1.fitted_on, first) * 1.0, &1.cs_ms})

      case Regression.ols(points) do
        {:ok, reg} -> {:ok, Map.put(reg, :origin, first)}
        :error -> :error
      end
    end
  end

  defp resolve_goal(trend, latest, distance_m, goal_time_s, horizon) do
    model =
      case progression_of(trend, latest.cs_ms) do
        {:ok, model} -> model
        :error -> nil
      end

    goal = %{
      trend: trend,
      model: model,
      distance_m: distance_m,
      goal_time_s: goal_time_s,
      cs_at: cs_at(latest.cs_ms, model),
      time_at: time_at(latest, distance_m)
    }

    current = goal.time_at.(goal.cs_at.(0))

    cond do
      is_nil(current) -> {:error, :no_model}
      current <= goal_time_s -> {:ok, built(:already_reached, 0, goal)}
      is_nil(model) -> {:error, :no_progression}
      true -> project_goal(goal, horizon)
    end
  end

  defp project_goal(goal, horizon) do
    case first_day_reaching(horizon, goal.cs_at, goal.time_at, goal.goal_time_s) do
      nil -> {:error, :beyond_horizon}
      days -> {:ok, built(:projected, days, goal)}
    end
  end

  # Le jour 0 vaut exactement la vitesse critique du dernier ajustement, et non
  # la valeur que la droite de tendance prend aujourd'hui. La tendance ne sert
  # qu'a fournir le rythme.
  #
  # Sans cet ancrage, la droite passe legerement a cote du dernier point et la
  # projection annonce "deja atteint" un objectif que le tableau des
  # predictions, juste a cote, affiche comme non atteint. Deux chiffres qui se
  # contredisent a l'ecran coutent plus cher que la precision theorique gagnee
  # en gardant l'ordonnee de la regression.
  defp cs_at(cs, nil), do: fn _days -> cs end
  defp cs_at(cs, model), do: fn days -> cs * (1 + cumulative_gain(model, days / 7)) end

  # Exactement la meme cascade que `predictions/3`, et non le modele de vitesse
  # critique brut. Les faire diverger est ce qui faisait annoncer "10 km sous
  # 50 minutes deja atteint" pendant que le tableau des predictions affichait
  # 51:14 sur la meme ligne.
  defp time_at(latest, distance_m) do
    exponent = latest.endurance_exponent || @literature_exponent

    fn cs ->
      if cs > 0 do
        predict_distance(distance_m, %{cs_ms: cs, d_prime_m: latest.d_prime_m}, exponent, [])
      end
    end
  end

  # Balayage jour par jour plutot qu'une inversion analytique : la cascade de
  # prediction n'est pas inversible en forme fermee, puisqu'elle change de
  # modele selon la duree obtenue.
  defp first_day_reaching(horizon, cs_at, time_at, goal_time_s) do
    Enum.find(1..horizon, fn day -> time_at.(cs_at.(day)) <= goal_time_s end)
  end

  defp built(status, days, goal) do
    cs = goal.cs_at.(days)

    %{
      status: status,
      days: days,
      date: Date.add(Date.utc_today(), days),
      distance_m: goal.distance_m,
      goal_time_s: goal.goal_time_s,
      predicted_time_s: goal.time_at.(cs),
      cs_ms: cs,
      # La pente en m/s par jour est illisible. Ramenee a la semaine et
      # exprimee en secondes d'allure au kilometre, elle devient une phrase :
      # "tu gagnes trois secondes au kilometre par semaine". C'est le rythme
      # de depart du modele, celui de cette semaine : il ralentit ensuite.
      weekly_pace_gain_s: goal.model && weekly_pace_gain(goal.model.weekly_gain * cs / 7, cs),
      confidence: confidence(goal.trend),
      r2: goal.trend.r2,
      sample_count: goal.trend.n
    }
  end

  defp weekly_pace_gain(slope, cs) when is_number(cs) and cs > 0 do
    Pace.per_km(cs) - Pace.per_km(cs + slope * 7)
  end

  defp weekly_pace_gain(_slope, _cs), do: nil

  # L'ecart-type residuel de la droite, rapporte a la vitesse critique. Plus la
  # serie est dispersee autour de sa tendance, moins la date projetee vaut.
  defp confidence(%{residual_sd: nil}), do: :low

  defp confidence(%{residual_sd: sd, r2: r2}) do
    cond do
      r2 > 0.8 and sd < 0.05 -> :high
      r2 > 0.5 -> :medium
      true -> :low
    end
  end

  @doc """
  Objectifs ronds juste sous les performances actuellement predites, dates.

  Plutot que de demander a l'athlete de saisir un objectif pour decouvrir une
  date, on prend le prochain palier rond de chaque distance et on le date
  directement. "Dix kilometres sous cinquante minutes" est la question que les
  gens se posent vraiment, et elle se deduit des predictions.
  """
  @spec next_goals(String.t()) :: [map()]
  def next_goals(sport \\ "run") do
    case current_fit(sport) do
      %ModelFit{predictions: predictions} when map_size(predictions) > 0 ->
        predictions
        |> Enum.sort_by(fn {d, _} -> String.to_integer(d) end)
        |> Enum.map(fn {distance, predicted} ->
          target = round_down(predicted)

          {String.to_integer(distance) * 1.0, target,
           project(String.to_integer(distance) * 1.0, target, sport: sport)}
        end)
        |> Enum.map(fn {distance, target, result} ->
          %{distance_m: distance, goal_time_s: target, result: result}
        end)

      _ ->
        []
    end
  end

  # Paliers ronds, cales sur la facon dont les coureurs parlent : la demi-minute
  # sur un 5 000 m, la minute sur un 10 km, cinq minutes sur un semi. Un
  # objectif a 51:07 ne veut rien dire pour personne, mais un palier trop large
  # non plus : viser 20:00 quand on predit 24:34 n'est pas un objectif, c'est
  # une autre saison.
  defp round_down(seconds) do
    step =
      cond do
        seconds < 1200 -> 30
        seconds < 3600 -> 60
        seconds < 7200 -> 300
        true -> 600
      end

    floor(seconds / step) * step * 1.0
  end

  @doc "Raison lisible d'une projection impossible."
  def explain_error(:not_enough_history),
    do: "Pas encore assez d'historique — il faut environ un mois d'ajustements."

  def explain_error(:no_model), do: "Les modeles ne sont pas encore ajustes."
  def explain_error(:no_progression), do: "Aucune progression mesurable sur la periode."
  def explain_error(:beyond_horizon), do: "L'objectif est hors de portee a six mois."
  def explain_error(_other), do: "Projection indisponible."

  # -- assemblage pour l'interface ---------------------------------------------

  @doc """
  Rassemble en une passe tout ce qu'affiche le tableau de bord.

  Regroupe ici plutot que dans la vue : une dizaine de requetes dispersees dans
  un `mount` rendrait impossible de voir ce que coute l'affichage, et la vue
  n'a pas a connaitre la forme du schema.
  """
  @spec dashboard(String.t(), keyword()) :: map()
  def dashboard(sport \\ "run", opts \\ []) do
    today = Date.utc_today()
    fit = current_fit(sport)
    days = Keyword.get(opts, :days, 180)

    %{
      sport: sport,
      today: today,
      period_days: days,
      form: current_form(),
      load_days: load_series(days),
      fit: fit,
      cs: cs_of(fit),
      fits: fit_history(sport, 365),
      curve: Training.best_effort_curve(sport, Date.add(today, -@fit_window_days), today),
      bests: Training.personal_bests(sport),
      recent: Training.list_activities(sport: sport, limit: 40),
      sports: Training.sports_present(),
      goals: next_goals(sport),
      weeks: week_summary(),
      paces: fit && fit.vdot && Vdot.training_speeds(fit.vdot)
    }
  end

  @doc "Volume des deux dernieres semaines, pour les comparer."
  @spec week_summary() :: %{current: map(), previous: map()}
  def week_summary do
    today = Date.utc_today()
    # Lundi de la semaine en cours : `day_of_week/1` rend 1 pour lundi.
    monday = Date.add(today, -(Date.day_of_week(today) - 1))

    %{
      current: totals_between(monday, today),
      previous: totals_between(Date.add(monday, -7), Date.add(monday, -1))
    }
  end

  defp totals_between(from, to) do
    Repo.one(
      from d in DailyLoad,
        where: d.date >= ^from and d.date <= ^to,
        select: %{
          distance_m: coalesce(sum(d.distance_m), 0.0),
          moving_time_s: coalesce(sum(d.moving_time_s), 0),
          load: coalesce(sum(d.load), 0.0),
          activity_count: coalesce(sum(d.activity_count), 0)
        }
    ) || %{distance_m: 0.0, moving_time_s: 0, load: 0.0, activity_count: 0}
  end

  defp cs_of(%ModelFit{cs_ms: cs, d_prime_m: d, r2: r2}) when is_number(cs) and is_number(d),
    do: %{cs_ms: cs, d_prime_m: d, r2: r2 || 1.0, sample_count: 0}

  defp cs_of(_fit), do: nil

  @doc """
  Totaux d'entrainement d'une plage, pour comparer deux periodes.

  `ctl_end` est la charge chronique au dernier jour de la plage, et non une
  moyenne : c'est un etat, pas un cumul, et le moyenner sur six mois de
  montee en charge ne voudrait rien dire.
  """
  @spec training_totals(Date.t(), Date.t()) :: map()
  def training_totals(from, to) do
    totals =
      Repo.one(
        from d in DailyLoad,
          where: d.date >= ^from and d.date <= ^to,
          select: %{
            days: count(d.date),
            distance_m: coalesce(sum(d.distance_m), 0.0),
            moving_time_s: coalesce(sum(d.moving_time_s), 0),
            load: coalesce(sum(d.load), 0.0),
            activity_count: coalesce(sum(d.activity_count), 0)
          }
      ) || %{days: 0, distance_m: 0.0, moving_time_s: 0, load: 0.0, activity_count: 0}

    last =
      Repo.one(
        from d in DailyLoad,
          where: d.date >= ^from and d.date <= ^to,
          order_by: [desc: d.date],
          limit: 1
      )

    totals
    |> decimals_to_floats()
    |> Map.merge(%{
      ctl_end: last && last.ctl,
      tsb_end: last && last.tsb,
      weeks: max(Date.diff(to, from) / 7, 1.0)
    })
  end

  @doc """
  Coefficient de correlation de Pearson entre deux series datees.

  Sert a confronter la charge de Soleus a celle de Garmin. Les deux n'ont pas
  la meme echelle — un score rapporte a la vitesse critique contre un EPOC
  estime — donc leurs valeurs ne se comparent pas. Leur **forme**, si : si les
  deux modeles decrivent la meme realite physiologique, ils doivent monter et
  redescendre ensemble.

  Seules les dates presentes dans les deux series sont retenues. Rend `nil`
  en dessous de dix points communs, ou quand une serie est constante.
  """
  @spec correlation([{Date.t(), number()}], [{Date.t(), number()}]) :: float() | nil
  def correlation(left, right) do
    right_by_date = Map.new(right)

    pairs =
      left
      |> Enum.flat_map(fn {date, value} ->
        case Map.get(right_by_date, date) do
          nil -> []
          other -> [{value * 1.0, other * 1.0}]
        end
      end)

    pearson(pairs)
  end

  @doc """
  Coefficient de Pearson sur des couples `{x, y}`.

  Rend `nil` en dessous de dix couples, ou quand une des deux series est
  constante : un coefficient sur trois points se lit comme une certitude et
  n'en est pas une.
  """
  @spec pearson([{number(), number()}]) :: float() | nil
  def pearson(pairs) when length(pairs) < 10, do: nil

  def pearson(pairs) do
    n = length(pairs)
    mx = pairs |> Enum.map(&elem(&1, 0)) |> Enum.sum() |> Kernel./(n)
    my = pairs |> Enum.map(&elem(&1, 1)) |> Enum.sum() |> Kernel./(n)

    {cov, var_x, var_y} =
      Enum.reduce(pairs, {0.0, 0.0, 0.0}, fn {x, y}, {c, vx, vy} ->
        dx = x - mx
        dy = y - my
        {c + dx * dy, vx + dx * dx, vy + dy * dy}
      end)

    denominator = :math.sqrt(var_x * var_y)

    if denominator > 0, do: cov / denominator
  end

  @doc """
  La charge quotidienne de Soleus sur une plage, pour la confronter a Garmin.
  """
  @spec load_points(Date.t(), Date.t()) :: [{Date.t(), float()}]
  def load_points(from, to) do
    Repo.all(
      from d in DailyLoad,
        where: d.date >= ^from and d.date <= ^to,
        order_by: [asc: d.date],
        select: {d.date, d.ctl}
    )
  end

  # -- utilitaires ------------------------------------------------------------

  defp ok_or_nil({:ok, value}), do: value
  defp ok_or_nil(_), do: nil

  # Les agregats SQL rendent des `Decimal`. Les ramener en flottants ici evite
  # que chaque appelant ait a y penser pour afficher un chiffre.
  defp decimals_to_floats(map) do
    Map.new(map, fn
      {k, %Decimal{} = d} -> {k, Decimal.to_float(d)}
      {k, v} -> {k, v}
    end)
  end

  defp to_float(nil), do: 0.0
  defp to_float(%Decimal{} = d), do: Decimal.to_float(d)
  defp to_float(n) when is_number(n), do: n * 1.0

  defp format_key(distance), do: distance |> round() |> Integer.to_string()

  defp timestamp, do: DateTime.utc_now() |> DateTime.truncate(:second)
end
