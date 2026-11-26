defmodule Soleus.Coaching.Feasibility do
  @moduledoc """
  Un objectif est-il atteignable dans le temps disponible ?

  ## La methode

  Trois chiffres suffisent a repondre :

    1. la vitesse critique **requise** pour courir la distance dans le temps
       vise — obtenue en inversant la cascade de prediction de
       `Soleus.Analytics` ;
    2. la vitesse critique **actuelle**, mesuree sur la courbe des meilleurs
       efforts ;
    3. le **rythme de progression** credible sur la periode.

  L'ecart divise par le rythme donne le nombre de semaines necessaires. S'il
  depasse le temps disponible, l'objectif ne tient pas, et on le dit.

  ## Le rythme de progression

  C'est le point faible, et il faut le nommer. Quand les douze dernieres
  semaines portent une tendance positive, on l'utilise, amortie : c'est le
  modele de `Soleus.Analytics.progression/1`, le meme que celui de la
  projection d'objectif. Le gain ralentit avec le temps, donc un ecart trop
  grand peut depasser le plateau du modele et devenir hors de portee quelle
  que soit la duree. Quand il n'y a pas de tendance — serie trop courte, ou
  progression nulle — on retombe sur un rythme generique et **l'interface
  doit le dire**, parce qu'une projection batie sur une moyenne de population
  ne vaut pas celle batie sur les donnees de la personne.

  Le rythme generique retenu est volontairement conservateur. Un coureur
  regulier qui ajoute une vraie charge progresse de l'ordre de un a deux pour
  cent de vitesse critique sur deux a trois mois ; on retient le bas de cette
  fourchette. Annoncer large ferait des plans flatteurs et faux.
  """

  alias Soleus.Analytics
  alias Soleus.Analytics.CriticalSpeed
  alias Soleus.Analytics.Endurance

  # Au dela de cette duree, la cascade de prediction quitte le modele de
  # vitesse critique pour Riegel. L'inversion doit suivre la meme frontiere,
  # sinon le plan viserait une vitesse critique qui ne produit pas le temps
  # affiche ailleurs dans l'application.
  @cs_max_duration 1200

  # Progression generique, en fraction de vitesse critique par semaine. Soit
  # environ 1,3 % sur trois mois.
  @generic_weekly_gain 0.001

  @type t :: %{
          model: map(),
          required_cs: float() | nil,
          current_cs: float() | nil,
          weekly_gain: float(),
          gain_source: :personal | :generic,
          weeks_available: number(),
          weeks_needed: float() | :never | nil,
          verdict: :reached | :reachable | :tight | :out_of_reach | :unknown,
          achievable_time_s: float() | nil
        }

  @doc """
  Evalue un objectif.

  `effective_distance_m` inclut deja la correction de denivele.
  """
  @spec assess(float(), pos_integer() | nil, number(), String.t()) :: t()
  def assess(effective_distance_m, target_time_s, weeks_available, sport \\ "run") do
    fit = Analytics.current_fit(sport)
    {model, source} = progression(sport)

    base = %{
      model: model,
      weekly_gain: model.weekly_gain,
      gain_source: source,
      weeks_available: weeks_available,
      current_cs: fit && fit.cs_ms,
      required_cs: nil,
      weeks_needed: nil,
      verdict: :unknown,
      achievable_time_s: nil
    }

    case cs_of(fit) do
      nil -> base
      cs -> evaluate(base, cs, fit, effective_distance_m, target_time_s, weeks_available)
    end
  end

  defp evaluate(base, cs, fit, distance, target_time_s, weeks) do
    exponent = fit.endurance_exponent || 1.06
    projected_cs = cs.cs_ms * (1 + Analytics.cumulative_gain(base.model, weeks))
    achievable = predict(%{cs | cs_ms: projected_cs}, exponent, distance)

    base = %{base | achievable_time_s: achievable}

    case target_time_s do
      nil ->
        # Sans objectif saisi, le temps atteignable **est** l'objectif.
        %{base | verdict: :reachable}

      time ->
        required = required_cs(distance, time, cs.d_prime_m, exponent)
        weeks_needed = weeks_needed(cs.cs_ms, required, base.model)

        %{
          base
          | required_cs: required,
            weeks_needed: weeks_needed,
            verdict: verdict(weeks_needed, weeks)
        }
    end
  end

  @doc """
  Vitesse critique requise pour couvrir `distance` en `time`.

  C'est l'inverse exact de `Soleus.Analytics.predictions/3`, frontiere
  comprise : en dessous de vingt minutes le modele a deux parametres
  s'inverse directement, au dela c'est la relation de Riegel ancree sur la
  performance de reference a vingt minutes qu'il faut retourner.
  """
  @spec required_cs(number(), number(), number(), number()) :: float() | nil
  def required_cs(distance, time, d_prime, exponent) do
    if time <= @cs_max_duration do
      direct = (distance - d_prime) / time
      if direct > 0, do: direct
    else
      # time = 1200 * (distance / anchor)^exponent, avec anchor = cs*1200 + d'
      anchor = distance / :math.pow(time / @cs_max_duration, 1 / exponent)
      cs = (anchor - d_prime) / @cs_max_duration
      if cs > 0, do: cs
    end
  end

  defp predict(cs, exponent, distance) do
    estimate = CriticalSpeed.predict(cs, distance)

    if is_number(estimate) and estimate <= @cs_max_duration do
      estimate
    else
      anchor_distance = cs.cs_ms * @cs_max_duration + cs.d_prime_m
      Endurance.riegel(anchor_distance, @cs_max_duration * 1.0, distance, exponent)
    end
  end

  defp weeks_needed(_current, nil, _model), do: nil
  defp weeks_needed(current, required, _model) when required <= current, do: 0.0

  # `nil` quand l'ecart depasse le plateau du modele amorti : le temps ne
  # suffit pas, quel qu'il soit, et le verdict tombe sur « hors de portee ».
  defp weeks_needed(current, required, model) do
    Analytics.weeks_for_gain(model, required / current - 1) || :never
  end

  # La marge de 15 % separe « atteignable » de « juste » : un plan qui tombe
  # pile le jour de la course ne laisse aucune place a une semaine malade, et
  # l'athlete doit le savoir avant de s'engager.
  defp verdict(nil, _available), do: :unknown
  defp verdict(:never, _available), do: :out_of_reach
  defp verdict(needed, _available) when needed <= 0.0, do: :reached
  defp verdict(needed, available) when needed <= available * 0.85, do: :reachable
  defp verdict(needed, available) when needed <= available, do: :tight
  defp verdict(_needed, _available), do: :out_of_reach

  # Le modele de la projection d'objectif, et pas un second calcul :
  # `Soleus.Analytics.progression/1` est la source unique. Deux rythmes de
  # progression differents affiches dans la meme application seraient un
  # defaut visible — la page Predictions annoncerait « sans tendance » pendant
  # que le plan promettrait des gains. Sans tendance recente, le repli
  # generique progresse en ligne droite.
  defp progression(sport) do
    case Analytics.progression(sport) do
      {:ok, model} -> {model, :personal}
      :error -> {%{weekly_gain: @generic_weekly_gain, tau_weeks: :infinity}, :generic}
    end
  end

  defp cs_of(%{cs_ms: cs, d_prime_m: d}) when is_number(cs) and is_number(d),
    do: %{cs_ms: cs, d_prime_m: d}

  defp cs_of(_fit), do: nil

  @doc "Le rythme generique, pour l'afficher quand il est utilise."
  def generic_weekly_gain, do: @generic_weekly_gain

  @doc "Lecture en clair d'un verdict."
  @spec explain(atom()) :: String.t()
  def explain(:reached), do: "Deja a ta portee aujourd'hui"
  def explain(:reachable), do: "Atteignable avec de la marge"
  def explain(:tight), do: "Juste — aucune semaine perdue"
  def explain(:out_of_reach), do: "Hors de portee dans le temps disponible"
  def explain(_unknown), do: "Pas assez de donnees pour trancher"
end
