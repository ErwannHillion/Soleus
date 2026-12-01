defmodule Soleus.Signals do
  @moduledoc """
  Ce qui merite d'etre regarde aujourd'hui.

  Un tableau de bord qui se contente d'afficher des chiffres laisse a
  l'athlete tout le travail d'interpretation, et le reporte en pratique a
  jamais. Ce module fait le tour des mesures et ne remonte que ce qui sort de
  l'ordinaire.

  ## Les trois regles de conception

  **Un signal dit ce qu'il a vu, pas ce qu'il faut faire.** « Cinquante-trois
  pour cent du temps au dessus de la zone 2 » est une observation verifiable ;
  « fais plus de footing » est un conseil que ce module n'a pas les moyens de
  donner — il ne sait rien des objectifs ni du calendrier.

  **Chaque seuil a une origine citable**, et elle figure dans le commentaire
  du signal. Un seuil invente aurait l'air aussi serieux que les autres, ce
  qui est precisement le probleme.

  **Le silence est un resultat valable.** Aucun signal veut dire que rien ne
  sort de l'ordinaire, pas que l'analyse a echoue. L'interface doit le dire
  ainsi plutot que d'afficher un panneau vide.
  """

  alias Soleus.Analytics
  alias Soleus.Analytics.Load
  alias Soleus.Analytics.Zones
  alias Soleus.Health
  alias Soleus.Health.DailyWellness
  alias Soleus.Training

  @type level :: :alert | :watch | :info

  @type t :: %{
          key: atom(),
          level: level(),
          title: String.t(),
          detail: String.t(),
          value: String.t() | nil
        }

  @doc "Tous les signaux actifs, du plus preoccupant au moins."
  @spec all(String.t()) :: [t()]
  def all(sport \\ "run") do
    today = Date.utc_today()

    [
      polarisation(sport, today),
      ramp_rate(),
      acwr(),
      hrv_streak(),
      resting_hr(),
      sleep_trend(),
      quality_gap(sport),
      monotony()
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.sort_by(&rank(&1.level))
  end

  defp rank(:alert), do: 0
  defp rank(:watch), do: 1
  defp rank(:info), do: 2

  # -- disponibilite du jour ---------------------------------------------------

  @type readiness_level :: :ready | :moderate | :compromised | :unknown

  @type readiness_component :: %{
          key: atom(),
          label: String.t(),
          status: :in_range | :watch | :low | :unknown,
          value: String.t(),
          note: String.t(),
          weight: float(),
          sub: float()
        }

  @type readiness :: %{
          score: non_neg_integer() | nil,
          level: readiness_level(),
          verdict: String.t(),
          as_of: Date.t() | nil,
          components: [readiness_component()]
        }

  @doc """
  Disponibilite du jour : une lecture composite de l'etat de depart.

  La montre affiche deja une « disponibilite » brute, mais calculee par Garmin
  et souvent absente. Celle-ci recoupe quatre mesures que l'athlete devait
  jusqu'ici croiser de tete, et chacune est situee par rapport a **ses** lignes
  de base, jamais a un seuil universel : variabilite cardiaque et frequence au
  repos de la nuit, qualite du sommeil, et la forme (TSB) du moteur de charge.

  Le score agrege ces composantes par une moyenne ponderee, bornee de 0 a 100.
  La ponderation et les paliers (75, 50) sont le seul choix non cite du module :
  pour qu'aucun drapeau rouge ne se dissolve dans la moyenne, chaque composante
  est rendue a part, avec son etat, et le verdict nomme celle qui tire le score
  vers le bas.

  `readiness/2` est la forme pure, testable sans base ; `readiness/0` lui passe
  l'etat courant reconstitue par `Soleus.Health.snapshot/1` et la derniere
  ligne de charge.
  """
  @spec readiness() :: readiness()
  def readiness do
    {body, as_of} =
      case Health.snapshot() do
        {snapshot, as_of} -> {snapshot, as_of}
        nil -> {%{}, nil}
      end

    %{readiness(body, Analytics.current_form()) | as_of: as_of}
  end

  @spec readiness(map(), map() | nil) :: readiness()
  def readiness(body, form) when is_map(body) do
    components =
      [
        hrv_component(body),
        resting_hr_component(body),
        sleep_component(body),
        form_component(form)
      ]
      |> Enum.reject(&is_nil/1)

    {score, level, verdict} = synthesize(components)

    %{score: score, level: level, verdict: verdict, as_of: nil, components: components}
  end

  # Variabilite cardiaque : plus haute que la normale est bon signe, d'ou la
  # pente positive. Au plancher de la fourchette la composante vaut 0,35, au
  # plafond 0,90 ; une nuit franchement sous la normale descend plus bas.
  defp hrv_component(body) do
    with v when is_number(v) <- Map.get(body, :hrv_overnight),
         low when is_number(low) <- Map.get(body, :hrv_baseline_low),
         high when is_number(high) <- Map.get(body, :hrv_baseline_high) do
      pos = DailyWellness.position(v, low, high) || 0.0
      status = DailyWellness.situate(v, low, high)

      component(
        :hrv,
        "Variabilite cardiaque",
        0.30,
        clamp01(0.35 + 0.55 * pos),
        "#{round(v)} ms",
        band_note(status, :higher_better)
      )
    else
      _absent -> nil
    end
  end

  # Frequence au repos : plus basse est meilleur, d'ou la pente inverse.
  defp resting_hr_component(body) do
    with hr when is_number(hr) <- Map.get(body, :resting_hr),
         low when is_number(low) <- Map.get(body, :hr_baseline_low),
         high when is_number(high) <- Map.get(body, :hr_baseline_high) do
      pos = DailyWellness.position(hr, low, high) || 0.0
      status = DailyWellness.situate(hr, low, high)

      component(
        :resting_hr,
        "Frequence au repos",
        0.20,
        clamp01(0.90 - 0.55 * pos),
        "#{round(hr)} bpm",
        band_note(status, :lower_better)
      )
    else
      _absent -> nil
    end
  end

  # Sommeil : le score Garmin est deja normalise de 0 a 100, on le reprend tel
  # quel. La note cite la duree, plus parlante que le score.
  defp sleep_component(body) do
    case Map.get(body, :sleep_score) do
      score when is_number(score) ->
        component(
          :sleep,
          "Sommeil",
          0.25,
          clamp01(score / 100),
          "#{round(score)}",
          sleep_note(Map.get(body, :sleep_total_s))
        )

      _absent ->
        nil
    end
  end

  # Forme : TSB du modele de Banister. Tres negatif, le corps est encore sous
  # la fatigue de la charge ; autour de zero et au-dessus, il a recupere. Au-
  # dela de +10 la composante plafonne — trop frais ne retire rien a la
  # disponibilite du jour.
  defp form_component(form) do
    case form && Map.get(form, :tsb) do
      tsb when is_number(tsb) ->
        {_state, verdict} = Load.interpret(tsb)
        component(:form, "Forme", 0.25, clamp01((tsb + 30) / 40), signed_tsb(tsb), verdict)

      _absent ->
        nil
    end
  end

  defp component(key, label, weight, sub, value, note) do
    %{
      key: key,
      label: label,
      weight: weight,
      sub: sub,
      status: sub_status(sub),
      value: value,
      note: note
    }
  end

  defp synthesize([]), do: {nil, :unknown, "Pas assez de mesures pour trancher"}

  defp synthesize(components) do
    total_weight = components |> Enum.map(& &1.weight) |> Enum.sum()
    weighted = components |> Enum.map(&(&1.sub * &1.weight)) |> Enum.sum()
    score = round(100 * weighted / total_weight)
    level = band(score)
    {score, level, verdict(level, components)}
  end

  defp band(score) when score >= 75, do: :ready
  defp band(score) when score >= 50, do: :moderate
  defp band(_score), do: :compromised

  defp verdict(:ready, _components), do: "Bonne disponibilite"

  defp verdict(level, components) do
    base = %{moderate: "Disponibilite moyenne", compromised: "Disponibilite reduite"}[level]
    weakest = Enum.min_by(components, & &1.sub)

    if weakest.status in [:low, :watch] do
      "#{base} — limitee par #{String.downcase(weakest.label)}"
    else
      base
    end
  end

  defp sub_status(sub) when sub >= 0.66, do: :in_range
  defp sub_status(sub) when sub >= 0.40, do: :watch
  defp sub_status(_sub), do: :low

  defp band_note(:low, :higher_better), do: "sous ta fourchette normale"
  defp band_note(:high, :higher_better), do: "au-dessus de ta normale"
  defp band_note(:low, :lower_better), do: "basse — bien reposee"
  defp band_note(:high, :lower_better), do: "au-dessus de ta normale"
  defp band_note(:in_range, _sense), do: "dans ta fourchette normale"
  defp band_note(_unknown, _sense), do: "fourchette inconnue"

  defp sleep_note(seconds) when is_number(seconds) do
    whole = trunc(seconds)

    "#{div(whole, 3600)} h #{whole |> rem(3600) |> div(60) |> to_string() |> String.pad_leading(2, "0")} cette nuit"
  end

  defp sleep_note(_absent), do: "score Garmin de la nuit"

  defp signed_tsb(tsb) do
    rounded = Float.round(tsb * 1.0, 1)
    if rounded > 0, do: "+#{rounded}", else: to_string(rounded)
  end

  defp clamp01(x), do: x |> max(0.0) |> min(1.0)

  # -- le score tient-il ? -----------------------------------------------------

  # Fenetre de reference de l'efficacite : six semaines. Assez pour que la
  # mediane tienne sur une poignee de sorties, assez court pour suivre la
  # progression — sinon toutes les seances recentes sortiraient « bonnes ».
  @baseline_days 42
  @baseline_min_points 3

  # Une mesure de sante manquante le jour J reprend celle des trois jours
  # precedents, pas au-dela : une variabilite cardiaque d'il y a une semaine ne
  # dit rien de la nuit derniere.
  @carry_days 3

  @doc """
  Le score de disponibilite annonce-t-il vraiment les bonnes seances ?

  Le score du jour pondere quatre mesures par des poids choisis, et non
  mesures. Ce back-test le confronte a la seule chose qui compte : la seance
  qui a suivi. Pour chaque sortie en endurance, on recalcule le score tel
  qu'il se presentait ce matin-la — mesures de la nuit, forme de la veille — et
  on le rapproche de l'efficacite aerobie de la sortie, rapportee a la mediane
  des six semaines precedentes. Une sortie a +4 % allait plus loin par
  battement que d'habitude.

  Si le score dit vrai, les deux montent ensemble. Le verdict repose sur la
  correlation de Pearson et sur l'ecart moyen par palier de disponibilite.

  `readiness_pairs/3` et `readiness_verdict/1` sont les formes pures.
  """
  @spec readiness_check(String.t()) :: map()
  def readiness_check(sport \\ "run") do
    case Training.first_activity_date() do
      nil ->
        readiness_verdict([])

      first ->
        today = Date.utc_today()
        points = Analytics.aerobic_efficiency(sport, first, today).points
        wellness = Health.range(Date.add(first, -@carry_days), today)
        loads = Analytics.load_series(Date.diff(today, first) + 1)

        points |> readiness_pairs(wellness, loads) |> readiness_verdict()
    end
  end

  @doc false
  @spec readiness_pairs([map()], [map()], [map()]) :: [map()]
  def readiness_pairs(points, wellness, loads) do
    bodies = bodies_by_date(wellness)
    tsb = Map.new(loads, &{&1.date, &1.tsb})

    points
    |> with_residuals()
    |> Enum.flat_map(fn point ->
      body = Map.get(bodies, point.date, %{})
      form = %{tsb: Map.get(tsb, Date.add(point.date, -1))}

      case readiness(body, form) do
        %{score: score, level: level} when is_integer(score) ->
          [Map.merge(point, %{score: score, level: level})]

        _no_score ->
          []
      end
    end)
  end

  # Chaque jour recoit, champ par champ, sa valeur la plus recente des trois
  # derniers jours. Les journees sont parcourues dans l'ordre chronologique.
  defp bodies_by_date(wellness) do
    wellness
    |> Enum.sort_by(& &1.date, Date)
    |> Enum.map_reduce(%{}, fn day, seen ->
      seen = Enum.reduce(DailyWellness.fields(), seen, &remember(day, &1, &2))

      body =
        for {field, {date, value}} <- seen,
            Date.diff(day.date, date) <= @carry_days,
            into: %{},
            do: {field, value}

      {{day.date, body}, seen}
    end)
    |> elem(0)
    |> Map.new()
  end

  defp remember(day, field, seen) do
    case Map.get(day, field) do
      nil -> seen
      value -> Map.put(seen, field, {day.date, value})
    end
  end

  # L'ecart de chaque sortie a la mediane de celles des six semaines
  # precedentes. Les premieres sorties, sans reference, sont ecartees.
  defp with_residuals(points) do
    points
    |> Enum.sort_by(& &1.date, Date)
    |> Enum.flat_map(fn point ->
      reference =
        points
        |> Enum.filter(fn other ->
          gap = Date.diff(point.date, other.date)
          gap > 0 and gap <= @baseline_days
        end)
        |> Enum.map(& &1.ef)

      if length(reference) >= @baseline_min_points do
        [Map.put(point, :residual, point.ef / median(reference) - 1)]
      else
        []
      end
    end)
  end

  defp median(values) do
    sorted = Enum.sort(values)
    count = length(sorted)
    middle = div(count, 2)

    if rem(count, 2) == 1,
      do: Enum.at(sorted, middle),
      else: (Enum.at(sorted, middle - 1) + Enum.at(sorted, middle)) / 2
  end

  # Seuils de lecture d'une correlation, ceux de Cohen pour les sciences du
  # comportement : 0,1 faible, 0,3 moyen. En dessous de 0,1 il n'y a rien a
  # lire ; un coefficient franchement negatif voudrait dire que le score se
  # trompe de sens.
  @doc false
  @spec readiness_verdict([map()]) :: map()
  def readiness_verdict(pairs) do
    correlation = pairs |> Enum.map(&{&1.score * 1.0, &1.residual}) |> Analytics.pearson()

    verdict =
      cond do
        is_nil(correlation) -> :insufficient
        correlation >= 0.3 -> :confirmed
        correlation >= 0.1 -> :weak
        correlation <= -0.1 -> :contradicted
        true -> :none
      end

    %{
      samples: length(pairs),
      correlation: correlation,
      verdict: verdict,
      bands:
        Enum.map([:ready, :moderate, :compromised], fn level ->
          residuals = for pair <- pairs, pair.level == level, do: pair.residual

          %{
            level: level,
            count: length(residuals),
            mean_residual:
              if(residuals == [], do: nil, else: Enum.sum(residuals) / length(residuals))
          }
        end)
    }
  end

  @doc "Lecture d'un verdict de `readiness_check/1`."
  @spec explain_check(atom()) :: String.t()
  def explain_check(:confirmed), do: "Le score annonce bien tes bonnes sorties"
  def explain_check(:weak), do: "Le score annonce tes sorties, mais faiblement"
  def explain_check(:none), do: "Aucun lien mesurable entre le score et tes sorties"
  def explain_check(:contradicted), do: "Sur ton historique, le score va plutot a contre-sens"
  def explain_check(_insufficient), do: "Pas encore assez de sorties a confronter"

  # -- repartition de l'intensite ---------------------------------------------

  # Le modele polarise situe autour de 80 % le temps passe sous le premier
  # seuil. La mesure se fait par l'**allure** et non par la frequence
  # cardiaque.
  #
  # Ce n'etait pas le cas au depart, et le resultat etait faux. Deux raisons
  # se cumulaient. D'une part, le palier zone 2 / zone 3 de Garmin tombe a
  # 70 % de la frequence maximale, nettement sous le premier seuil d'un
  # coureur entraine : des allures franchement faciles etaient comptees comme
  # moderees. D'autre part, la frequence cardiaque met parfois plus de dix
  # minutes a monter, donc elle decrit mal l'effort du debut de seance — on a
  # releve une fenetre de quinze minutes a 5:23/km avec 125 battements.
  #
  # Sur le meme historique, la lecture par allure donne 72 % de temps facile
  # la ou la lecture par zones Garmin en donnait 34. L'allure est immediate ;
  # elle ne se trompe pas de grandeur.
  defp polarisation(_sport, today) do
    bands = Zones.pace_distribution(Date.add(today, -90), today)
    total = Enum.sum(bands)

    if total > 3600 do
      easy = Zones.easy_pace_share(bands)
      grey = Zones.grey_pace_share(bands)

      cond do
        easy >= 70 and grey <= 15 -> nil
        easy >= 70 -> grey_zone_signal(grey)
        easy >= 55 -> polarisation_signal(:watch, easy, "s'ecarte du modele polarise")
        true -> polarisation_signal(:alert, easy, "s'en eloigne nettement")
      end
    end
  end

  defp polarisation_signal(level, easy, verdict) do
    signal(
      :polarisation,
      level,
      "Peu de temps en allure facile",
      "#{pct(easy)} du temps plus lent que l'allure marathon sur 90 jours, contre 80 % dans le modele polarise. La repartition #{verdict}.",
      pct(easy)
    )
  end

  # La zone grise est le reproche classique fait aux plans mal construits :
  # trop dur pour recuperer, trop facile pour developper.
  defp grey_zone_signal(grey) when grey > 15 do
    signal(
      :grey_zone,
      :watch,
      "Temps en zone grise",
      "#{pct(grey)} du temps entre allure marathon et allure seuil. Ni assez facile pour recuperer, ni assez dur pour developper.",
      pct(grey)
    )
  end

  defp grey_zone_signal(_grey), do: nil

  # -- charge -----------------------------------------------------------------

  # Au dela d'environ cinq points de charge chronique gagnes en une semaine,
  # la litterature sur la blessure devient nettement moins amicale.
  defp ramp_rate do
    case Analytics.current_form() do
      %{ramp_rate: rate} when is_number(rate) and rate > 5 ->
        signal(
          :ramp,
          :alert,
          "Montee en charge rapide",
          "La charge chronique a gagne #{one(rate)} points en sept jours. Au dela de cinq, le risque de blessure augmente nettement.",
          "+#{one(rate)}"
        )

      %{ramp_rate: rate} when is_number(rate) and rate < -5 ->
        signal(
          :ramp,
          :info,
          "Charge en baisse",
          "La charge chronique a perdu #{one(abs(rate))} points en sept jours. Normal en affutage ou apres une coupure.",
          one(rate)
        )

      _steady ->
        nil
    end
  end

  # Rapport charge aigue sur charge chronique, tel que Garmin le calcule. La
  # fenetre 0,8-1,3 est celle ou la litterature situe le meilleur compromis
  # entre progression et risque.
  defp acwr do
    case Health.latest() do
      %{garmin_acwr: ratio} when is_number(ratio) and ratio > 1.5 ->
        signal(
          :acwr,
          :alert,
          "Charge aigue elevee",
          "Rapport aigu sur chronique a #{two(ratio)}, contre une fenetre usuelle de 0,8 a 1,3.",
          two(ratio)
        )

      %{garmin_acwr: ratio} when is_number(ratio) and ratio < 0.8 ->
        signal(
          :acwr,
          :info,
          "Charge aigue basse",
          "Rapport aigu sur chronique a #{two(ratio)}. La forme monte, la condition s'erode doucement.",
          two(ratio)
        )

      _in_range ->
        nil
    end
  end

  # -- sante ------------------------------------------------------------------

  # Trois nuits consecutives sous la fourchette personnelle. Une seule nuit
  # basse arrive a tout le monde ; c'est la repetition qui porte un signal.
  @streak_days 3

  defp hrv_streak do
    days = recent_health(10)

    streak =
      days
      |> Enum.take_while(fn d ->
        is_number(d.hrv_overnight) and is_number(d.hrv_baseline_low) and
          d.hrv_overnight < d.hrv_baseline_low
      end)
      |> length()

    if streak >= @streak_days do
      signal(
        :hrv,
        :alert,
        "Variabilite cardiaque basse",
        "#{streak} nuits de suite sous ta fourchette normale. Fatigue, maladie qui couve ou stress — a croiser avec le reste.",
        "#{streak} nuits"
      )
    end
  end

  defp resting_hr do
    case recent_health(2) do
      [%{resting_hr: hr, hr_baseline_high: high} | _]
      when is_number(hr) and is_number(high) and hr > high ->
        signal(
          :resting_hr,
          :watch,
          "Frequence au repos elevee",
          "#{hr} battements ce matin, au dessus de ta fourchette normale qui plafonne a #{high}.",
          "#{hr} bpm"
        )

      _normal ->
        nil
    end
  end

  # Une demi-heure de sommeil en moins sur la semaine par rapport au mois :
  # l'ecart est assez net pour ne pas etre du bruit, et assez courant pour
  # valoir un rappel.
  defp sleep_trend do
    today = Date.utc_today()
    week = Health.averages(Date.add(today, -7), today)[:sleep_total_s]
    month = Health.averages(Date.add(today, -30), today)[:sleep_total_s]

    if is_number(week) and is_number(month) and month - week > 1800 do
      signal(
        :sleep,
        :watch,
        "Sommeil en baisse",
        "#{minutes(month - week)} de moins par nuit cette semaine que sur le mois.",
        "−#{minutes(month - week)}"
      )
    end
  end

  # -- entrainement -----------------------------------------------------------

  defp quality_gap(sport) do
    case Training.days_since_quality(sport) do
      days when is_integer(days) and days >= 14 ->
        signal(
          :quality,
          :watch,
          "Pas de seance de qualite recente",
          "#{days} jours depuis la derniere seance avec plus de dix minutes au dessus de la zone 2.",
          "#{days} j"
        )

      _recent ->
        nil
    end
  end

  # Monotonie de Foster : la moyenne de la charge quotidienne divisee par son
  # ecart-type, sur sept jours. Une monotonie elevee signifie que tous les
  # jours se ressemblent, ce qui prive le corps des creux ou l'adaptation se
  # fait. Foster situe le seuil d'alerte autour de 2.
  defp monotony do
    loads = Analytics.load_series(7) |> Enum.map(&(&1.load || 0.0))

    with 7 <- length(loads),
         mean when mean > 0 <- Enum.sum(loads) / 7,
         sd when sd > 0 <- standard_deviation(loads, mean),
         ratio when ratio > 2.0 <- mean / sd do
      signal(
        :monotony,
        :watch,
        "Semaine monotone",
        "Monotonie a #{two(ratio)} : les sept derniers jours se ressemblent trop. C'est dans les creux que l'adaptation se fait.",
        two(ratio)
      )
    else
      _varied -> nil
    end
  end

  defp standard_deviation(values, mean) do
    values
    |> Enum.map(&((&1 - mean) * (&1 - mean)))
    |> Enum.sum()
    |> Kernel./(length(values))
    |> :math.sqrt()
  end

  # -- primitives -------------------------------------------------------------

  defp recent_health(days) do
    today = Date.utc_today()

    Date.add(today, -days)
    |> Health.range(today)
    |> Enum.reverse()
  end

  defp signal(key, level, title, detail, value),
    do: %{key: key, level: level, title: title, detail: detail, value: value}

  defp pct(value), do: "#{round(value)} %"
  defp one(value), do: value |> Float.round(1) |> to_string()
  defp two(value), do: value |> Float.round(2) |> to_string()
  defp minutes(seconds), do: "#{round(seconds / 60)} min"
end
