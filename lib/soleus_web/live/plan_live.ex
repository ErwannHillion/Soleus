defmodule SoleusWeb.PlanLive do
  @moduledoc """
  Plan d'entrainement vers une course datee.

  Le formulaire se met a jour a chaque frappe plutot qu'a la validation : les
  parametres interagissent — un objectif hors de portee sur douze semaines
  devient atteignable sur seize — et voir le verdict bouger en changeant la
  date vaut mieux que de le decouvrir apres coup.
  """

  use SoleusWeb, :live_view

  import SoleusWeb.Charts, only: [taper_chart: 1]
  import SoleusWeb.Dock
  import SoleusWeb.Viz

  alias Soleus.Analytics
  alias Soleus.Analytics.Pace
  alias Soleus.Analytics.SessionKind
  alias Soleus.Coaching
  alias Soleus.Coaching.{Feasibility, Plan, Taper, Target}

  # Distances proposees, avec leur denivele usuel a titre indicatif. L'athlete
  # reste libre de saisir ce qu'il veut.
  @distances [
    {"5 km", 5_000},
    {"10 km", 10_000},
    {"Semi", 21_097},
    {"Marathon", 42_195}
  ]

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Plan")
     |> assign(:params, default_params())
     |> compute()
     |> load_adopted()}
  end

  # Le plan suivi est relu a chaque adoption ou abandon, jamais modifie en
  # place : c'est une copie figee, pas un etat de la page.
  defp load_adopted(socket) do
    case Coaching.active_plan() do
      nil ->
        assign(socket, adopted: nil, adherence: nil, adopted_form: nil)

      plan ->
        adherence = Coaching.adherence(plan)

        assign(socket,
          adopted: plan,
          adherence: adherence,
          adopted_form: Coaching.race_day_form(plan, adherence),
          form_history: Analytics.load_series(28)
        )
    end
  end

  @impl true
  def handle_event("adopt", _params, %{assigns: %{plan: %{weeks: [_ | _]} = plan}} = socket) do
    race = Map.put(socket.assigns.race, :goal_time, socket.assigns.goal_time)

    case Coaching.adopt(plan, race) do
      {:ok, _adopted} -> {:noreply, load_adopted(socket)}
      {:error, _changeset} -> {:noreply, assign(socket, :error, "Le plan n'a pas pu etre suivi")}
    end
  end

  def handle_event("adopt", _params, socket), do: {:noreply, socket}

  def handle_event("abandon", _params, socket) do
    :ok = Coaching.abandon()
    {:noreply, load_adopted(socket)}
  end

  def handle_event("change", params, socket) do
    merged =
      Map.merge(socket.assigns.params, %{
        date: params["date"] || "",
        distance: params["distance"] || "",
        elevation: params["elevation"] || "",
        target: params["target"] || ""
      })

    {:noreply, socket |> assign(:params, merged) |> compute()}
  end

  def handle_event("preset", %{"distance" => distance}, socket) do
    params = Map.put(socket.assigns.params, :distance, distance)
    {:noreply, socket |> assign(:params, params) |> compute()}
  end

  # -- calcul ------------------------------------------------------------------

  defp default_params do
    %{
      date: Date.utc_today() |> Date.add(84) |> Date.to_iso8601(),
      distance: "10000",
      elevation: "0",
      target: ""
    }
  end

  defp compute(socket) do
    params = socket.assigns.params

    with {:ok, date} <- parse_date(params.date),
         {:ok, distance} <- parse_number(params.distance),
         true <- distance > 0 do
      build(socket, date, distance, parse_number(params.elevation), params.target)
    else
      _invalid ->
        assign(socket,
          assessment: nil,
          plan: nil,
          race_form: nil,
          weeks: 0,
          error: "Renseigne une date et une distance"
        )
    end
  end

  defp build(socket, date, distance, elevation, raw_target) do
    # Arithmetique entiere de bout en bout. La division flottante suivie d'un
    # `max(..., 0)` rendait l'entier 0 pour une date passee, que
    # `Float.floor/2` refuse — la page plantait au lieu de dire simplement
    # qu'il n'y a pas de temps devant.
    weeks = date |> Date.diff(Date.utc_today()) |> div(7) |> max(0)

    elevation =
      case elevation do
        {:ok, value} -> value
        _absent -> nil
      end

    case Target.parse(raw_target) do
      :error ->
        assign(socket,
          assessment: nil,
          plan: nil,
          race_form: nil,
          weeks: weeks,
          error: "Temps cible incomprehensible"
        )

      parsed ->
        target = if parsed == :none, do: nil, else: elem(parsed, 1)
        effective = Target.effective_distance(distance, elevation)
        assessment = Feasibility.assess(effective, target, weeks)

        # L'allure specifique du plan vise le temps **atteignable**, pas le
        # temps souhaite : s'entrainer a une allure qu'on ne tiendra pas le
        # jour J est le meilleur moyen de rater la course et de se blesser
        # avant.
        goal_time = target_or_achievable(target, assessment)
        race_pace = goal_time && distance / goal_time
        plan = Plan.build(%{weeks: weeks, sport: "run", race_pace_ms: race_pace})

        socket
        |> assign(:assessment, assessment)
        |> assign(:plan, plan)
        |> assign(:race_form, Coaching.draft_race_day_form(plan, date))
        |> assign(:weeks, weeks)
        |> assign(:race, %{
          date: date,
          distance: distance,
          elevation: elevation || 0,
          effective: effective
        })
        |> assign(:goal_time, goal_time)
        |> assign(:error, nil)
    end
  end

  defp target_or_achievable(nil, assessment), do: assessment.achievable_time_s

  defp target_or_achievable(target, %{verdict: verdict})
       when verdict in [:reached, :reachable, :tight],
       do: target

  defp target_or_achievable(_target, %{achievable_time_s: achievable}), do: achievable

  defp parse_date(""), do: :error
  defp parse_date(raw), do: Date.from_iso8601(raw)

  defp parse_number(nil), do: :error
  defp parse_number(""), do: :error

  defp parse_number(raw) do
    case Float.parse(raw) do
      {value, _rest} -> {:ok, value}
      :error -> :error
    end
  end

  # -- rendu -------------------------------------------------------------------

  @impl true
  def render(assigns) do
    ~H"""
    <div class="flex h-dvh flex-col overflow-hidden bg-ink">
      <header class="flex shrink-0 items-center justify-between px-5 pb-1 pt-4">
        <div class="flex items-center gap-3">
          <span class="flex h-8 w-8 items-center justify-center rounded-[0.6rem] bg-signal">
            <span class="hero-bolt-solid h-4.5 w-4.5 bg-ink"></span>
          </span>
          <div class="leading-none">
            <h1 class="display text-[1.375rem] uppercase italic tracking-wide text-text">
              Soleus
            </h1>
            <span class="text-[11px] font-medium text-faint">Plan d'entrainement</span>
          </div>
        </div>
        <span :if={@weeks > 0} class="chip">{count(@weeks, "semaine")}</span>
      </header>

      <main class="board flex-1 overflow-y-auto pb-28">
        <.adherence_panel :if={@adopted} adopted={@adopted} adherence={@adherence} />
        <.race_form_panel :if={@adopted_form} form={@adopted_form} history={@form_history} />

        <form id="plan-form" phx-change="change" class="card px-5 py-4">
          <div class="flex flex-wrap items-end gap-x-8 gap-y-4">
            <.field label="Date de course">
              <input type="date" name="date" value={@params.date} class={input_class()} />
            </.field>

            <.field label="Distance (m)">
              <div class="flex items-center gap-2">
                <input type="number" name="distance" value={@params.distance} class={input_class()} />
                <button
                  :for={{label, meters} <- distances()}
                  type="button"
                  phx-click="preset"
                  phx-value-distance={meters}
                  class={[
                    "segment border border-line",
                    @params.distance == to_string(meters) && "segment-active border-signal"
                  ]}
                >
                  {label}
                </button>
              </div>
            </.field>

            <.field label="Denivele positif (m)">
              <input type="number" name="elevation" value={@params.elevation} class={input_class()} />
            </.field>

            <.field label="Temps cible">
              <input
                type="text"
                name="target"
                value={@params.target}
                placeholder="sub 50, 1h45, 22:49..."
                class={[input_class(), "w-40"]}
              />
            </.field>
          </div>

          <p class="mt-3 text-[11px] text-faint">
            Le temps cible est facultatif. Sans lui, l'objectif est deduit de ta
            forme actuelle et du temps disponible.
          </p>
        </form>

        <p :if={@error} class="card px-5 py-8 text-xs text-faint">{@error}</p>

        <.assessment_panel
          :if={@assessment && @weeks > 0}
          assessment={@assessment}
          race={@race}
          goal_time={@goal_time}
          target={@params.target}
        />

        <.plan_table
          :if={@plan && @plan.weeks != []}
          plan={@plan}
          race={@race}
          race_form={@race_form}
          adopted?={not is_nil(@adopted)}
        />
      </main>

      <.dock current={:plan} />
    </div>
    """
  end

  attr :assessment, :map, required: true
  attr :race, :map, required: true
  attr :goal_time, :any, default: nil
  attr :target, :string, default: ""

  defp assessment_panel(assigns) do
    ~H"""
    <section class={["card border-t-[3px]", verdict_bar(@assessment.verdict)]}>
      <div class="grid grid-cols-2 gap-2 px-4 pt-4 md:grid-cols-4">
        <.stat
          label="verdict"
          value={Feasibility.explain(@assessment.verdict)}
          tone={verdict_tone(@assessment.verdict)}
          small
        />
        <.stat label="objectif retenu" value={Pace.format_duration(@goal_time)} tone="signal" />
        <.stat
          label="allure visee"
          value={@goal_time && "#{Pace.format(@race.distance / @goal_time)}/km"}
        />
        <.stat
          label="vitesse critique"
          value={"#{number(@assessment.current_cs, 3)} → #{number(@assessment.required_cs || projected(@assessment), 3)}"}
          note="actuelle vers requise, en m/s"
        />
      </div>

      <div class="grid grid-cols-1 gap-x-8 gap-y-3 px-5 py-4 lg:grid-cols-3">
        <p class="max-w-prose text-[11px] leading-relaxed text-faint">
          <span :if={@race.elevation > 0}>
            Les {round(@race.elevation)} m de denivele sont comptes comme {Float.round(
              @race.elevation * Target.climb_factor() / 1000,
              1
            )} km de plat
            supplementaires, soit une distance equivalente de {Float.round(@race.effective / 1000, 1)} km.
          </span>
          <span :if={@race.elevation == 0}>Parcours considere comme plat.</span>
        </p>

        <p class="max-w-prose text-[11px] leading-relaxed text-faint">
          <span :if={@assessment.gain_source == :personal}>
            Progression estimee a partir de <strong class="text-dim">ta</strong>
            tendance des douze dernieres semaines : {Float.round(@assessment.weekly_gain * 100, 2)} % de vitesse critique par
            semaine au depart, en ralentissant ensuite — une progression
            s'essouffle a mesure qu'on retrouve son niveau.
          </span>
          <span :if={@assessment.gain_source == :generic}>
            Ton historique ne porte pas de tendance exploitable, donc la
            progression retenue est <strong class="text-dim">generique</strong> et
            conservatrice ({Float.round(@assessment.weekly_gain * 100, 2)} % par semaine).
            A prendre comme un ordre de grandeur, pas comme une prevision.
          </span>
        </p>

        <p
          :if={@assessment.verdict == :out_of_reach and @target != ""}
          class="max-w-prose text-[11px] leading-relaxed"
          style="color: var(--color-fatigue)"
        >
          <span :if={is_number(@assessment.weeks_needed)}>
            Il faudrait {count(round(@assessment.weeks_needed), "semaine")} pour atteindre ce
            temps, contre {@assessment.weeks_available} disponibles.
          </span>
          <span :if={@assessment.weeks_needed == :never}>
            Ce temps depasse ce que ta tendance actuelle permet de projeter :
            il faudra une nouvelle phase de progression, mesuree, avant de pouvoir
            le dater.
          </span>
          Le plan ci-dessous
          vise donc {Pace.format_duration(@assessment.achievable_time_s)}, qui est ce
          que la progression permet reellement.
        </p>
      </div>
    </section>
    """
  end

  attr :plan, :map, required: true
  attr :race, :map, required: true
  attr :race_form, :map, default: nil
  attr :adopted?, :boolean, default: false

  defp plan_table(assigns) do
    ~H"""
    <section class="card">
      <div class="flex flex-wrap items-center justify-between gap-4 px-5 pb-3 pt-4">
        <h2 class="text-sm font-semibold text-text">Les seances</h2>
        <div class="flex items-center gap-4">
          <span class="text-[11px] font-medium text-faint">
            {@plan.frequency} par semaine · charge {round(@plan.start_weekly_load)} → {round(
              @plan.peak_weekly_load
            )}
          </span>
          <span :if={@race_form} class="chip" title={cut_advice(@race_form)}>
            {elem(@race_form.verdict, 1)}
          </span>
          <button
            type="button"
            phx-click="adopt"
            data-confirm={@adopted? && "Remplacer le plan suivi par celui-ci ?"}
            class="segment segment-active"
          >
            {if @adopted?, do: "Suivre celui-ci a la place", else: "Suivre ce plan"}
          </button>
        </div>
      </div>

      <div class="px-5 pb-2">
        <.bars bars={load_bars(@plan.weeks)} height="h-32" />
        <div class="mt-3 flex flex-wrap gap-x-5 gap-y-1">
          <span
            :for={{phase, label} <- Plan.phase_labels()}
            class="flex items-center gap-1.5 text-[11px] text-faint"
          >
            <span class="h-2 w-2 rounded-full" style={"background-color: #{phase_color(phase)}"}></span>
            {label}
          </span>
        </div>
      </div>

      <div class="grid grid-cols-1 gap-2 px-4 pb-2 pt-3 lg:grid-cols-2 2xl:grid-cols-3">
        <article
          :for={week <- @plan.weeks}
          class="tile rise overflow-hidden"
          style={"--i: #{min(week.index, 10)}; border-left: 3px solid #{phase_color(week.phase)}"}
        >
          <div class="flex items-baseline justify-between px-4 pb-2 pt-3">
            <span class="flex items-baseline gap-2.5">
              <span class="display text-2xl" style={"color: #{phase_color(week.phase)}"}>
                S{week.index}
              </span>
              <span class="text-[11px] font-semibold uppercase tracking-[0.04em] text-dim">
                {week.label}
              </span>
            </span>
            <span class="num text-[11px] text-faint">
              {week_dates(week, @race, length(@plan.weeks))}
            </span>
          </div>
          <ul class="divide-y divide-line border-t border-line">
            <li :for={session <- week.sessions} class="flex items-baseline gap-3 px-4 py-2">
              <span class="w-24 shrink-0 text-xs font-medium text-text">{session.label}</span>
              <span class="num w-14 shrink-0 text-xs font-semibold text-signal">
                {Pace.format_duration(session.duration_s)}
              </span>
              <span class="min-w-0 text-[11px] leading-snug text-faint">{session.structure}</span>
            </li>
          </ul>
          <div class="num flex justify-between px-4 py-2 text-[11px] text-faint">
            <span>charge {round(week.target_load)}</span>
            <span>{Pace.format_duration(week.total_duration_s)}</span>
          </div>
        </article>
      </div>

      <p class="max-w-prose px-5 py-5 text-[11px] leading-relaxed text-faint">
        Ce plan est une trame deduite de ta charge actuelle, de ton rythme reel
        de seances et de tes allures. Il ne sait rien de ton sommeil a venir, de
        tes contraintes ni de tes antecedents : a adapter, pas a suivre a la
        lettre.
      </p>
    </section>
    """
  end

  attr :adopted, :map, required: true
  attr :adherence, :map, required: true

  # Le plan suivi face au realise. Les semaines a venir n'apparaissent pas :
  # il n'y a rien a confronter, et le plan complet reste lisible plus bas.
  defp adherence_panel(assigns) do
    ~H"""
    <section class="card card-signal">
      <div class="flex flex-wrap items-center justify-between gap-4 px-5 pb-3 pt-4">
        <div>
          <h2 class="text-sm font-semibold text-text">Suivi du plan</h2>
          <span class="text-[11px] font-medium text-faint">
            {Pace.distance_label(@adopted.distance_m)} le {long_date(@adopted.race_date)}
            <span :if={@adopted.goal_time_s}>
              · objectif {Pace.format_duration(@adopted.goal_time_s)}
            </span>
            · suivi depuis le {long_date(@adopted.adopted_on)}
          </span>
        </div>
        <div class="flex items-center gap-2">
          <a href={~p"/plan.ics"} download class="segment border border-line">
            <span class="hero-calendar-days h-3.5 w-3.5"></span> Exporter (.ics)
          </a>
          <button
            type="button"
            phx-click="abandon"
            data-confirm="Ne plus suivre ce plan ?"
            class="segment border border-line"
          >
            Abandonner
          </button>
        </div>
      </div>

      <div :if={@adherence.summary} class="grid grid-cols-2 gap-2 px-4 pb-2 md:grid-cols-4">
        <.stat
          label="seances faites"
          value={"#{@adherence.summary.done} / #{@adherence.summary.planned}"}
          note={"sur " <> count(@adherence.summary.weeks, "semaine terminee", "semaines terminees")}
          tone="signal"
        />
        <.stat
          label="seances respectees"
          value={percent(@adherence.summary.matched, @adherence.summary.planned)}
          note="du type prescrit"
        />
        <.stat
          label="charge realisee"
          value={ratio_text(@adherence.summary.load_ratio)}
          note="de la charge prevue"
          tone={load_tone(@adherence.summary.load_ratio)}
        />
        <.stat
          label="footings trop rapides"
          value={Integer.to_string(@adherence.summary.too_fast)}
          note="plus de 8 % au-dessus de l'allure facile"
          tone={if @adherence.summary.too_fast > 0, do: "fatigue", else: "text"}
        />
      </div>

      <p :if={@adherence.weeks == []} class="px-5 pb-5 text-[11px] text-faint">
        Le plan commence le {long_date(first_start(@adopted))} : rien a confronter pour l'instant.
      </p>

      <ul :if={@adherence.weeks != []} class="divide-y divide-line px-5 pb-3 pt-1">
        <li
          :for={week <- Enum.reverse(@adherence.weeks)}
          class="grid grid-cols-[3rem_1fr] items-center gap-x-4 gap-y-1 py-2.5 md:grid-cols-[3rem_7rem_6rem_minmax(0,1fr)_minmax(0,1.4fr)]"
        >
          <span class="display text-xl text-text">S{week.index}</span>
          <span class="num text-[11px] text-faint">
            {span(week.start, week.finish)}
            <span :if={week.status == :current} class="text-signal">· en cours</span>
          </span>
          <span class="num text-xs text-text">
            {week.done_count} / {week.planned_count} <span class="text-faint">seances</span>
          </span>
          <div class="flex items-center gap-2">
            <.hbar
              percent={load_percent(week)}
              color={
                if week.done_load > week.planned_load * 1.1,
                  do: "var(--color-fatigue)",
                  else: "var(--color-signal)"
              }
              class="h-1.5 flex-1"
            />
            <span class="num w-20 text-right text-[11px] text-faint">
              {round(week.done_load)} / {round(week.planned_load)}
            </span>
          </div>
          <span class="text-[11px] leading-snug text-faint">
            {week_note(week)}
          </span>
        </li>
      </ul>
    </section>
    """
  end

  attr :form, :map, required: true
  attr :history, :list, required: true

  # La forme prevue le jour de course, si le plan suivi est tenu a la lettre
  # a partir d'aujourd'hui.
  defp race_form_panel(assigns) do
    ~H"""
    <section class="card">
      <div class="flex flex-wrap items-baseline justify-between gap-2 px-5 pb-2 pt-4">
        <h2 class="text-sm font-semibold text-text">Forme le jour J</h2>
        <span class="text-[11px] font-medium text-faint">
          si le plan est tenu d'ici la course
        </span>
      </div>

      <div class="grid grid-cols-2 gap-2 px-4 pb-2 md:grid-cols-4">
        <.stat
          label="verdict"
          value={elem(@form.verdict, 1)}
          tone={race_tone(elem(@form.verdict, 0))}
          small
        />
        <.stat
          label="forme prevue"
          value={signed(@form.race.tsb)}
          note={ratio_note(@form.ratio)}
          tone={race_tone(elem(@form.verdict, 0))}
        />
        <.stat
          label="charge chronique"
          value={"#{round(@form.ctl_now)} → #{round(@form.race.ctl)}"}
          note="aujourd'hui, puis le jour J"
        />
        <.stat label="a ajuster" value={cut_value(@form.cut)} note={cut_advice(@form)} small />
      </div>

      <div class="px-5 pb-2">
        <.taper_chart history={@history} projection={@form.days} band={Taper.band()} />
      </div>

      <p class="max-w-prose px-5 pb-5 text-[11px] leading-relaxed text-faint">
        La forme est rapportee a la charge chronique : la zone verte va de {percent_of(
          elem(Taper.band(), 0)
        )} a {percent_of(elem(Taper.band(), 1))} de la condition. Les seances de chaque
        semaine sont reparties a intervalles reguliers, faute de jour prescrit.
      </p>
    </section>
    """
  end

  defp signed(value) when value >= 0, do: "+#{Float.round(value, 1)}"
  defp signed(value), do: "#{Float.round(value, 1)}"

  defp ratio_note(nil), do: nil
  defp ratio_note(ratio), do: "#{percent_of(ratio)} de la condition"

  defp percent_of(ratio), do: "#{round(ratio * 100)} %"

  defp cut_value(nil), do: "rien"
  defp cut_value(:not_enough), do: "toute la fin de cycle"
  defp cut_value(cut), do: "−#{round(cut * 100)} %"

  defp cut_advice(%{cut: nil, verdict: {:stale, _}}),
    do: "L'affutage est long : la condition s'erode avant la course"

  defp cut_advice(%{cut: nil}), do: "L'affutage prevu fait arriver frais"

  defp cut_advice(%{cut: :not_enough}),
    do: "Meme une derniere semaine sans courir ne suffirait pas : alleger les semaines d'avant"

  defp cut_advice(%{cut: cut}),
    do: "Alleger de #{round(cut * 100)} % la charge des sept derniers jours pour arriver frais"

  defp race_tone(:fresh), do: "form"
  defp race_tone(:flat), do: "fatigue"
  defp race_tone(:stale), do: "fatigue"
  defp race_tone(:tired), do: "alert"
  defp race_tone(_unknown), do: "text"

  defp first_start(%{weeks: [first | _]}), do: Date.from_iso8601!(first["start"])
  defp first_start(%{race_date: date}), do: date

  defp percent(_part, 0), do: "—"
  defp percent(part, whole), do: "#{round(part / whole * 100)} %"

  defp ratio_text(nil), do: "—"
  defp ratio_text(ratio), do: "#{round(ratio * 100)} %"

  defp load_tone(ratio) when is_number(ratio) and ratio > 1.15, do: "fatigue"
  defp load_tone(ratio) when is_number(ratio) and ratio < 0.7, do: "alert"
  defp load_tone(_ratio), do: "form"

  defp load_percent(%{planned_load: planned}) when planned <= 0, do: 0
  defp load_percent(%{planned_load: planned, done_load: done}), do: min(done / planned * 100, 100)

  defp week_note(%{missing: [], too_fast: 0, status: :done}), do: "conforme au plan"
  defp week_note(%{missing: [], too_fast: 0}), do: "rien a signaler pour l'instant"

  defp week_note(week) do
    missing =
      case week.missing do
        [] -> nil
        kinds -> "manque : " <> Enum.map_join(kinds, ", ", &SessionKind.label/1)
      end

    fast =
      if week.too_fast > 0,
        do: count(week.too_fast, "footing trop rapide", "footings trop rapides")

    [missing, fast] |> Enum.reject(&is_nil/1) |> Enum.join(" · ")
  end

  @months ~w(janv. fevr. mars avr. mai juin juil. aout sept. oct. nov. dec.)

  defp long_date(date), do: "#{date.day} #{Enum.at(@months, date.month - 1)} #{date.year}"

  # -- briques -----------------------------------------------------------------

  attr :label, :string, required: true
  slot :inner_block, required: true

  defp field(assigns) do
    ~H"""
    <label class="flex flex-col gap-1.5">
      <span class="label">{@label}</span>
      {render_slot(@inner_block)}
    </label>
    """
  end

  attr :label, :string, required: true
  attr :value, :any, required: true
  attr :note, :string, default: nil
  attr :tone, :string, default: "text"
  attr :small, :boolean, default: false

  defp stat(assigns) do
    ~H"""
    <div class="tile px-4 py-3.5">
      <div class="label">{@label}</div>
      <div class={[
        "mt-2",
        if(@small, do: "text-sm font-semibold leading-tight", else: "display text-[2rem]"),
        tone_class(@tone)
      ]}>
        {@value || "—"}
      </div>
      <div :if={@note} class="mt-1.5 text-[10px] text-faint">{@note}</div>
    </div>
    """
  end

  defp input_class,
    do: "num field"

  defp tone_class("signal"), do: "text-signal"
  defp tone_class("form"), do: "text-form"
  defp tone_class("alert"), do: "text-alert"
  defp tone_class("fatigue"), do: "text-fatigue"
  defp tone_class(_other), do: "text-text"

  defp verdict_tone(:reached), do: "form"
  defp verdict_tone(:reachable), do: "form"
  defp verdict_tone(:tight), do: "fatigue"
  defp verdict_tone(:out_of_reach), do: "alert"
  defp verdict_tone(_unknown), do: "text"

  defp verdict_bar(:out_of_reach), do: "border-t-alert"
  defp verdict_bar(:tight), do: "border-t-fatigue"
  defp verdict_bar(_other), do: "border-t-form"

  defp projected(%{current_cs: cs, model: model, weeks_available: weeks})
       when is_number(cs),
       do: cs * (1 + Analytics.cumulative_gain(model, weeks))

  defp projected(_assessment), do: nil

  defp number(nil, _precision), do: "—"
  defp number(value, precision), do: value |> Float.round(precision) |> to_string()

  defp week_dates(week, race, total_weeks) do
    start = Plan.week_start(race.date, total_weeks, week.index)
    span(start, Date.add(start, 6))
  end

  defp span(start, finish), do: "#{start.day}/#{start.month} – #{finish.day}/#{finish.month}"

  defp distances, do: @distances

  defp load_bars(weeks) do
    Enum.map(weeks, fn week ->
      %{
        value: week.target_load,
        label: "S#{week.index}",
        color: phase_color(week.phase),
        title: "S#{week.index} · #{week.label} · charge #{round(week.target_load)}"
      }
    end)
  end

  defp phase_color(:base), do: "var(--color-form)"
  defp phase_color(:build), do: "var(--color-accent)"
  defp phase_color(:peak), do: "var(--color-signal)"
  defp phase_color(:taper), do: "var(--color-fatigue)"
  defp phase_color(_phase), do: "var(--color-dim)"
end
