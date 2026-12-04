defmodule SoleusWeb.DashboardLive do
  @moduledoc """
  Le tableau de bord.

  Tout est charge en une passe dans `mount/3` via `Soleus.Analytics.dashboard/1`
  : la page est un instrument de lecture, pas une application interactive, et
  la recharger entierement coute moins cher qu'entretenir un etat partiel.
  """

  use SoleusWeb, :live_view

  import SoleusWeb.Charts
  import SoleusWeb.BodyFigure
  import SoleusWeb.Dock
  import SoleusWeb.Kinds, only: [kind_chip: 1, kind_breakdown: 1]
  import SoleusWeb.Viz

  alias Phoenix.LiveView.JS
  alias Soleus.Analytics
  alias Soleus.Analytics.{Decoupling, Load, Pace, Risk}
  alias Soleus.Analytics.Zones
  alias Soleus.Coaching
  alias Soleus.Coaching.Plan
  alias Soleus.Config
  alias Soleus.Health
  alias Soleus.Ingest.Garmin.Token
  alias Soleus.Signals
  alias Soleus.Sync
  alias Soleus.Training

  # Les periodes proposees, en jours. « Tout » vaut `nil` : la borne est alors
  # la premiere donnee connue, qui n'est pas la meme pour les seances et pour
  # les mesures de sante.
  @periods [{"30 j", 30}, {"90 j", 90}, {"6 mois", 182}, {"1 an", 365}, {"Tout", nil}]

  @months ~w(janv. fevr. mars avr. mai juin juil. aout sept. oct. nov. dec.)

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Sync.subscribe()

    {:ok,
     socket
     |> assign(period: 182, sport_filter: "run", selection: nil)
     |> assign(compare: default_compare())
     |> assign(sync: initial_sync_state())
     |> assign(
       routes: [],
       readiness_check: nil,
       races: [],
       durability: nil,
       threshold: nil,
       gear: []
     )
     |> load_data()}
  end

  # L'etat initial est lu dans l'historique d'Oban : si une synchronisation
  # est deja en cours — celle du demarrage, par exemple — le bouton doit le
  # montrer des l'ouverture de la page plutot qu'apres le premier evenement.
  defp initial_sync_state do
    last = Sync.last_sync()

    cond do
      # Sans cle, aucune synchronisation n'a pu aboutir, quoi qu'en dise
      # l'historique d'Oban. Le verifier ici plutot que de se fier a l'etat du
      # job evite d'afficher « il y a quatre minutes » apres une execution qui
      # s'est arretee faute de cle — c'etait le cas, et c'etait trompeur.
      is_nil(Config.garmin_api_key()) ->
        %{state: :idle, label: "cle a configurer"}

      Sync.running?() ->
        %{state: :running, label: "en cours"}

      last && last.state in ["cancelled", "discarded"] ->
        %{state: :failed, label: "cle a verifier"}

      last && last.state == "completed" ->
        %{state: :idle, label: sync_age(last)}

      true ->
        %{state: :idle, label: "jamais"}
    end
  end

  # Le Pruner d'Oban efface les jobs apres une semaine : l'absence de
  # resultat ne veut donc pas dire « jamais », mais « rien depuis au moins
  # sept jours ».
  defp sync_age(%{completed_at: nil}), do: "date inconnue"

  defp sync_age(%{completed_at: at}) do
    case DateTime.diff(DateTime.utc_now(), DateTime.from_naive!(at, "Etc/UTC"), :minute) do
      minutes when minutes < 2 -> "a l'instant"
      minutes when minutes < 60 -> "il y a #{minutes} min"
      minutes when minutes < 1440 -> "il y a #{div(minutes, 60)} h"
      minutes -> "il y a #{div(minutes, 1440)} j"
    end
  end

  # -- synchronisation Garmin --------------------------------------------------

  @impl true
  def handle_info({:sync, :started, _info}, socket) do
    {:noreply, assign(socket, sync: %{state: :running, label: "connexion..."})}
  end

  def handle_info({:sync, :found, %{total: total}}, socket) do
    {:noreply, assign(socket, sync: %{state: :running, label: "#{total} activites a verifier"})}
  end

  def handle_info({:sync, :progress, %{index: index, total: total}}, socket) do
    {:noreply, assign(socket, sync: %{state: :running, label: "#{index} / #{total}"})}
  end

  # Les donnees ont change : on recharge la page plutot que de patcher des
  # assigns un par un. Une seance importee touche la charge, les modeles, les
  # records et la liste — enumerer ce qui bouge serait une liste a tenir a
  # jour a chaque nouvelle metrique.
  def handle_info({:sync, :done, %{imported: imported}}, socket) do
    label = if imported > 0, do: count(imported, "nouvelle"), else: "deja a jour"

    {:noreply,
     socket
     |> assign(sync: %{state: :done, label: label})
     |> load_data()}
  end

  def handle_info({:sync, :wellness_started, _info}, socket) do
    {:noreply, assign(socket, sync: %{state: :running, label: "sommeil, HRV..."})}
  end

  # Les donnees de sante arrivent apres les seances, dans un job distinct.
  # Elles touchent la page Corps et les signaux, d'ou le rechargement.
  def handle_info({:sync, :wellness_done, %{days: days}}, socket) do
    {:noreply,
     socket
     |> assign(sync: %{state: :done, label: count(days, "jour") <> " de sante"})
     |> load_data()}
  end

  def handle_info({:sync, :failed, %{reason: reason}}, socket) do
    {:noreply, assign(socket, sync: %{state: :failed, label: Token.explain(reason)})}
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  # Quelques vues demandent un calcul lourd qu'on ne fait qu'en arrivant sur
  # leur page, pas a chaque chargement des autres : la carte decode toutes les
  # series GPS, le back-test de la disponibilite rejoue tout l'historique, la
  # resistance a la fatigue relit les sorties de plus d'une heure.
  @impl true
  def handle_params(_params, _uri, socket), do: {:noreply, refresh_routes(socket)}

  defp refresh_routes(%{assigns: %{live_action: :map}} = socket) do
    assign(socket, :routes, Training.route_lines(socket.assigns.sport_filter || "run"))
  end

  defp refresh_routes(%{assigns: %{live_action: :body}} = socket) do
    assign(socket, :readiness_check, Signals.readiness_check())
  end

  defp refresh_routes(%{assigns: %{live_action: :form}} = socket) do
    sport = socket.assigns.sport_filter || "run"

    assign(socket, :threshold, %{
      history: Zones.threshold_history(sport),
      all_time: Zones.threshold_hr(sport),
      floors: socket.assigns.derived_zones.floors
    })
  end

  defp refresh_routes(%{assigns: %{live_action: :sessions}} = socket) do
    assign(socket, :gear, Training.gear_usage())
  end

  defp refresh_routes(%{assigns: %{live_action: :curve}} = socket) do
    assign(socket, :durability, Analytics.durability(socket.assigns.sport_filter || "run"))
  end

  defp refresh_routes(%{assigns: %{live_action: :predictions}} = socket) do
    assign(socket, :races, Analytics.races(socket.assigns.sport_filter || "run"))
  end

  defp refresh_routes(socket), do: socket

  @impl true
  def handle_event("set_period", %{"days" => raw}, socket) do
    {:noreply,
     socket
     |> assign(period: parse_period(raw), selection: nil)
     |> load_data()}
  end

  # Zone tracee au curseur sur le graphique de charge. Elle prend le pas sur
  # la periode choisie aux boutons, jusqu'a ce qu'on en rechoisisse une.
  def handle_event("select_range", %{"from" => from, "to" => to}, socket) do
    with {:ok, from} <- Date.from_iso8601(from),
         {:ok, to} <- Date.from_iso8601(to),
         # Moins de sept jours, le graphe de charge n'a plus rien a montrer :
         # la charge chronique est une moyenne sur six semaines.
         true <- Date.diff(to, from) >= 7 do
      {:noreply, socket |> assign(selection: {from, to}) |> load_data()}
    else
      _too_small -> {:noreply, socket}
    end
  end

  def handle_event("sync", _params, socket) do
    case Sync.trigger() do
      {:ok, _job} ->
        {:noreply, assign(socket, sync: %{state: :running, label: "demarrage..."})}

      {:error, reason} ->
        {:noreply, assign(socket, sync: %{state: :failed, label: Token.explain(reason)})}
    end
  end

  def handle_event("clear_selection", _params, socket) do
    {:noreply, socket |> assign(selection: nil) |> load_data()}
  end

  def handle_event("set_compare", params, socket) do
    compare =
      Enum.reduce(~w(a_from a_to b_from b_to)a, socket.assigns.compare, fn key, acc ->
        case Date.from_iso8601(params[Atom.to_string(key)] || "") do
          {:ok, date} -> Map.put(acc, key, date)
          _invalid -> acc
        end
      end)

    {:noreply, socket |> assign(compare: compare) |> load_compare()}
  end

  def handle_event("set_sport", %{"sport" => raw}, socket) do
    sport = if raw in ["", "all"], do: nil, else: raw
    {:noreply, socket |> assign(sport_filter: sport) |> load_data() |> refresh_routes()}
  end

  defp parse_period("all"), do: nil

  defp parse_period(raw) do
    case Integer.parse(raw) do
      {days, ""} when days > 0 -> days
      _invalid -> 182
    end
  end

  # Par defaut, le mois en cours contre le precedent : c'est la comparaison
  # qu'on fait spontanement, et elle donne un point de depart a ajuster plutot
  # qu'un formulaire vide.
  defp default_compare do
    today = Date.utc_today()

    %{
      a_from: Date.add(today, -30),
      a_to: today,
      b_from: Date.add(today, -60),
      b_to: Date.add(today, -31)
    }
  end

  defp load_compare(socket) do
    %{a_from: a_from, a_to: a_to, b_from: b_from, b_to: b_to} = socket.assigns.compare

    assign(socket,
      compare_a: period_summary(a_from, a_to),
      compare_b: period_summary(b_from, b_to)
    )
  end

  defp period_summary(from, to) do
    %{
      from: from,
      to: to,
      training: Analytics.training_totals(from, to),
      health: Health.averages(from, to)
    }
  end

  # Une seule fonction de chargement, appelee au montage et apres chaque
  # changement de filtre. La page est un instrument de lecture : recharger
  # l'ensemble coute moins cher a maintenir qu'un etat partiel a invalider.
  defp load_data(socket) do
    sport = socket.assigns.sport_filter || "run"
    today = Date.utc_today()

    {since, until} =
      case socket.assigns.selection do
        {from, to} -> {from, to}
        nil -> {Date.add(today, -(socket.assigns.period || 3650)), today}
      end

    days = max(Date.diff(until, since), 1)

    socket
    |> assign(Analytics.dashboard(sport, days: Date.diff(today, since)))
    |> assign(:sport_filter, socket.assigns.sport_filter)
    |> assign(:period, socket.assigns.period)
    |> assign(:since, since)
    |> assign(:until, until)
    |> then(&assign(&1, :load_days, clamp_days(&1.assigns.load_days, since, until)))
    |> assign(:wellness, Health.range(since, until))
    |> then(fn socket ->
      mine = Analytics.load_points(since, until)
      theirs = Health.series(:garmin_chronic_load, since, until)

      socket
      |> assign(:my_load, mine)
      |> assign(:garmin_load, theirs)
      |> assign(:load_correlation, Analytics.correlation(mine, theirs))
    end)
    |> load_compare()
    |> assign(:health_snapshot, Health.snapshot())
    |> assign(:today_health, Health.latest())
    |> assign(:health_averages, Health.averages(since, until))
    |> assign(:previous_averages, Health.averages(Date.add(since, -days), since))
    |> assign(:signals, Signals.all(sport))
    |> assign(:readiness, Signals.readiness())
    |> then(&assign(&1, :today_plan, Coaching.today(&1.assigns.readiness.level)))
    |> assign(:calibration, Analytics.calibration(sport))
    |> assign(:dynamics, Training.dynamics_series(sport, since, until))
    |> assign(:zones, Training.zone_distribution(sport, since, until))
    |> assign(:zone_floors, Training.athlete().hr_zone_floors)
    |> assign(:derived_zones, Zones.derive(sport))
    |> assign(:pace_bands, Zones.pace_distribution(since, until, sport))
    |> assign(:cardiac_lag, Zones.cardiac_lag(sport))
    |> assign(:efficiency, Analytics.aerobic_efficiency(sport, since, until))
    |> assign(:risk, Analytics.injury_risk(max(Date.diff(today, since), 28)))
    |> then(fn socket ->
      sessions =
        Training.list_activities(sport: socket.assigns.sport_filter, since: since, limit: 200)

      socket
      |> assign(:sessions, sessions)
      |> assign(:kinds, Analytics.session_kinds(sessions))
    end)
  end

  @impl true
  def render(assigns) do
    ~H"""
    <%!-- `h-dvh` et non `h-screen` : sur Safari iOS, `100vh` inclut la barre
          d'adresse et la derniere rangee de panneaux passe sous l'ecran. --%>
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
            <span class="text-[11px] font-medium text-faint">{view_title(@live_action)}</span>
          </div>
        </div>

        <div class="flex items-center gap-5">
          <.week_stat label="cette semaine" week={@weeks.current} />
          <.week_stat label="precedente" week={@weeks.previous} muted />
          <.sync_button sync={@sync} />
          <.period_picker current={@period} />
          <span class="num text-xs font-medium text-faint">{format_date(@today)}</span>
        </div>
      </header>

      <%!-- Le rembourrage bas laisse passer le dock : il flotte au dessus du
            contenu, donc sans cette marge la derniere ligne reste sous lui. --%>
      <main class="flex-1 overflow-y-auto pb-28">
        <.view_home :if={@live_action == :home} {assigns} />
        <.view_form :if={@live_action == :form} {assigns} />
        <.view_sessions :if={@live_action == :sessions} {assigns} />
        <.view_curve :if={@live_action == :curve} {assigns} />
        <.view_body :if={@live_action == :body} {assigns} />
        <.view_gait :if={@live_action == :gait} {assigns} />
        <.view_map :if={@live_action == :map} {assigns} />
        <.view_compare :if={@live_action == :compare} {assigns} />
        <.view_predictions :if={@live_action == :predictions} {assigns} />
      </main>

      <.dock current={@live_action} />
    </div>
    """
  end

  # -- vues -------------------------------------------------------------------

  # -- vue d'ensemble ----------------------------------------------------------

  # L'accueil ne presente aucune donnee qui lui soit propre : il reprend, en
  # plus serre, ce que chaque page detaille. Le decoupage suit les trois
  # questions qu'on se pose en ouvrant l'application — suis-je en forme, ou
  # j'en suis, et qu'est-ce que j'ai fait recemment.
  defp view_home(assigns) do
    {snapshot, as_of} =
      case assigns.health_snapshot do
        {snapshot, as_of} -> {snapshot, as_of}
        nil -> {nil, nil}
      end

    assigns =
      assigns
      |> assign(:systems, Health.systems(snapshot))
      |> assign(:as_of, as_of)

    ~H"""
    <div class="board min-h-full">
      <.readiness_hero readiness={@readiness} />
      <.today_card today={@today_plan} />

      <div class="grid grid-cols-1 gap-3 lg:grid-cols-2 xl:grid-cols-12">
        <.form_hero form={@form} days={@load_days} class="xl:col-span-5" />
        <.week_hero weeks={@weeks} days={@load_days} today={@today} class="xl:col-span-4" />
        <.cs_hero fit={@fit} fits={@fits} class="lg:col-span-2 xl:col-span-3" />
      </div>

      <.signals_panel :if={@signals != []} signals={@signals} />

      <div class="grid grid-cols-1 gap-3 xl:grid-cols-12">
        <section class="card xl:col-span-8">
          <.panel_head title="Charge et forme" note={range_note(@since, @until, @selection)} />
          <div class="px-5 pb-5">
            <.load_chart id="home-load" days={@load_days} class="w-full" />
            <.form_strip days={@load_days} class="mt-1 w-full" />
          </div>
        </section>

        <section class="card xl:col-span-4">
          <.panel_head title="Etat du jour" note={@as_of && format_date(@as_of)} />
          <div class="flex items-start gap-4 px-5 pb-5">
            <.body_figure systems={@systems} class="h-56 w-auto shrink-0" />
            <dl class="grid flex-1 grid-cols-1 gap-y-3">
              <.metric
                :for={system <- Enum.take(@systems, 5)}
                label={system.label}
                value={system.value}
              >
                <span
                  class="ml-2 h-1.5 w-1.5 shrink-0 self-center rounded-full"
                  style={"background-color: #{status_color(system.status)}"}
                ></span>
              </.metric>
            </dl>
          </div>
        </section>
      </div>

      <.race_strip fit={@fit} goals={@goals} />
      <.session_cards activities={Enum.take(@recent, 6)} />
    </div>
    """
  end

  # -- accueil : disponibilite du jour -------------------------------------------

  attr :readiness, :map, required: true

  # La premiere question en ouvrant l'app : suis-je en etat de forcer
  # aujourd'hui ? L'anneau porte le score, mais chaque composante est detaillee
  # a cote — un bon score qui cache une variabilite basse serait trompeur.
  defp readiness_hero(assigns) do
    ~H"""
    <section class="card card-signal px-5 pb-5 pt-4">
      <div class="flex items-baseline justify-between">
        <h2 class="text-sm font-semibold text-text">Disponibilite du jour</h2>
        <span :if={@readiness.as_of} class="text-[11px] font-medium text-faint">
          {format_date(@readiness.as_of)}
        </span>
      </div>

      <div class="flex flex-col gap-5 pt-3 sm:flex-row sm:items-center">
        <div class="flex shrink-0 items-center gap-4">
          <.ring
            percent={@readiness.score || 0}
            color={readiness_color(@readiness.level)}
            size="h-24 w-24"
            stroke={10}
          >
            <span class={["display text-3xl", readiness_text_class(@readiness.level)]}>
              {@readiness.score || "—"}
            </span>
          </.ring>

          <div class="min-w-0 max-w-[13rem]">
            <div class={[
              "text-lg font-semibold leading-tight",
              readiness_text_class(@readiness.level)
            ]}>
              {@readiness.verdict}
            </div>
            <p class="mt-1 text-[11px] leading-relaxed text-faint">
              Recoupe variabilite cardiaque, frequence au repos, sommeil et forme,
              chacun situe sur tes lignes de base.
            </p>
          </div>
        </div>

        <dl
          :if={@readiness.components != []}
          class="grid flex-1 grid-cols-1 gap-x-6 gap-y-3 sm:grid-cols-2"
        >
          <div :for={component <- @readiness.components} class="min-w-0">
            <div class="flex items-baseline justify-between gap-2">
              <dt class="label flex items-center gap-1.5">
                <span
                  class="h-1.5 w-1.5 shrink-0 rounded-full"
                  style={"background-color: #{status_color(component.status)}"}
                ></span>
                {component.label}
              </dt>
              <dd class="num text-sm font-semibold text-text">{component.value}</dd>
            </div>
            <.hbar
              percent={round(component.sub * 100)}
              color={status_color(component.status)}
              class="mt-1 h-1.5"
            />
            <p class="mt-1 text-[10px] text-faint">{component.note}</p>
          </div>
        </dl>

        <p :if={@readiness.components == []} class="flex-1 text-[11px] text-faint">
          Aucune mesure de sante recente : connecte la montre ou lance une
          synchronisation pour lire ta disponibilite.
        </p>
      </div>
    </section>
    """
  end

  # -- accueil : seance du jour -------------------------------------------------

  attr :today, :map, required: true

  # Le plan suivi dit ce qui est prevu, la disponibilite dans quel etat on
  # est : la carte croise les deux et dit ce qui a change, et pourquoi.
  defp today_card(assigns) do
    ~H"""
    <section class="card px-5 pb-5 pt-4">
      <div class="flex items-baseline justify-between gap-4">
        <h2 class="text-sm font-semibold text-text">Seance du jour</h2>
        <.link navigate={~p"/plan"} class="text-[11px] font-semibold text-signal hover:underline">
          {if @today.state == :no_plan, do: "construire un plan →", else: "plan suivi →"}
        </.link>
      </div>

      <div
        :if={@today.state == :session}
        class="mt-3 flex flex-col gap-4 lg:flex-row lg:items-center"
      >
        <div class="flex shrink-0 items-baseline gap-3">
          <span class={["display text-[2.5rem]", today_class(@today.session.status)]}>
            {@today.session.label}
          </span>
          <span class="num text-lg font-semibold text-text">
            {Pace.format_duration(@today.session.duration_s)}
          </span>
          <span :if={@today.session.pace_ms} class="num text-sm text-dim">
            {Pace.format(@today.session.pace_ms)}/km
          </span>
        </div>
        <div class="min-w-0 flex-1">
          <p class="text-[13px] leading-relaxed text-text">{@today.session.structure}</p>
          <p
            :if={@today.session.reason}
            class={["mt-1 text-[11px]", today_class(@today.session.status)]}
          >
            {@today.session.reason}
            <span :if={@today.session.status in [:trimmed, :swapped]} class="text-faint">
              Prevu : {Plan.kind_label(@today.session.planned.kind)}, {Pace.format_duration(
                @today.session.planned.duration_s
              )}.
            </span>
          </p>
          <p :if={late?(@today.session.planned)} class="mt-1 text-[11px] text-faint">
            Prevue {format_date(@today.session.planned.date)}, pas encore courue.
          </p>
        </div>
      </div>

      <p :if={@today.state == :rest} class="mt-3 text-[13px] text-text">
        Rien de prevu aujourd'hui. Prochaine seance
        <span class="font-semibold">{format_date(@today.next.date)}</span>
        : {Plan.kind_label(@today.next.kind)}, {Pace.format_duration(@today.next.duration_s)}.
      </p>

      <p :if={@today.state == :race_day} class="display mt-3 text-[2rem] text-signal">
        Jour de course
      </p>

      <p :if={@today.state == :finished} class="mt-3 text-[13px] text-dim">
        Toutes les seances du plan sont derriere toi.
      </p>

      <div :if={@today.state == :no_plan} class="mt-3">
        <div class="text-lg font-semibold text-text">{@today.advice.title}</div>
        <p class="mt-1 text-[11px] text-faint">
          {@today.advice.detail} Avec un plan suivi, la carte ajuste sa seance du jour.
        </p>
      </div>
    </section>
    """
  end

  defp today_class(:as_planned), do: "text-signal"
  defp today_class(:trimmed), do: "text-fatigue"
  defp today_class(:swapped), do: "text-alert"
  defp today_class(_status), do: "text-dim"

  defp late?(%{date: date}), do: Date.before?(date, Date.utc_today())

  defp readiness_color(:ready), do: "var(--color-form)"
  defp readiness_color(:moderate), do: "var(--color-fatigue)"
  defp readiness_color(:compromised), do: "var(--color-alert)"
  defp readiness_color(_unknown), do: "var(--color-line-bright)"

  defp readiness_text_class(:ready), do: "text-form"
  defp readiness_text_class(:moderate), do: "text-fatigue"
  defp readiness_text_class(:compromised), do: "text-alert"
  defp readiness_text_class(_unknown), do: "text-dim"

  # -- accueil : cartes de tete --------------------------------------------------

  attr :form, :any, required: true
  attr :days, :list, required: true
  attr :class, :string, default: nil

  # La forme se lit comme une position entre deux exces, d'ou la jauge : le
  # chiffre seul ne dit pas de quel cote est le danger.
  defp form_hero(assigns) do
    {state, verdict} = Load.interpret(assigns.form && assigns.form.tsb)
    recent = Enum.take(assigns.days, -42)

    assigns =
      assign(assigns,
        state: state,
        verdict: verdict,
        ctl_trend: Enum.map(recent, & &1.ctl),
        atl_trend: Enum.map(recent, & &1.atl),
        ramp_trend: Enum.map(recent, & &1.ramp_rate)
      )

    ~H"""
    <section class={["card card-signal flex flex-col px-5 pb-5 pt-4", @class]}>
      <div class="flex items-baseline justify-between">
        <h2 class="text-sm font-semibold text-text">Forme du jour</h2>
        <span class="text-[11px] font-medium text-faint">equilibre charge / fatigue</span>
      </div>

      <div class="flex flex-1 items-center gap-5 pt-2">
        <.gauge
          value={@form && @form.tsb}
          min={-40.0}
          max={35.0}
          zones={[
            {-25.0, "var(--color-alert)"},
            {-10.0, "var(--color-fatigue)"},
            {5.0, "var(--color-signal)"},
            {20.0, "var(--color-form)"},
            {35.0, "var(--color-line-bright)"}
          ]}
          class="w-56 shrink-0"
        >
          <span class={["display text-[2.75rem]", state_class(@state)]}>
            {signed(@form && @form.tsb, 1)}
          </span>
        </.gauge>

        <div class="min-w-0 flex-1">
          <div class={["text-lg font-semibold leading-tight", state_class(@state)]}>{@verdict}</div>
          <dl class="mt-3 grid grid-cols-1 gap-2.5">
            <div>
              <div class="flex items-baseline justify-between">
                <dt class="label">charge chronique</dt>
                <dd class="num text-sm font-semibold text-signal">
                  {number(@form && @form.ctl, 1)}
                </dd>
              </div>
              <.sparkline values={@ctl_trend} class="mt-1 h-6 w-full" />
            </div>
            <div>
              <div class="flex items-baseline justify-between">
                <dt class="label">charge aigue</dt>
                <dd class="num text-sm font-semibold text-fatigue">
                  {number(@form && @form.atl, 1)}
                </dd>
              </div>
              <.sparkline values={@atl_trend} color="var(--color-fatigue)" class="mt-1 h-6 w-full" />
            </div>
            <div>
              <div class="flex items-baseline justify-between">
                <dt class="label">montee en charge</dt>
                <dd class={[
                  "num text-sm font-semibold",
                  tone_class(ramp_tone(@form && @form.ramp_rate))
                ]}>
                  {signed(@form && @form.ramp_rate, 1)} / sem.
                </dd>
              </div>
              <.sparkline values={@ramp_trend} color="var(--color-form)" zero class="mt-1 h-6 w-full" />
            </div>
          </dl>
        </div>
      </div>
    </section>
    """
  end

  defp state_class(:overreaching), do: "text-alert"
  defp state_class(:productive), do: "text-fatigue"
  defp state_class(:neutral), do: "text-signal"
  defp state_class(:fresh), do: "text-form"
  defp state_class(_state), do: "text-dim"

  attr :weeks, :map, required: true
  attr :days, :list, required: true
  attr :today, Date, required: true
  attr :class, :string, default: nil

  @weekday_letters ~w(L M M J V S D)

  defp week_hero(assigns) do
    monday = Date.add(assigns.today, -(Date.day_of_week(assigns.today) - 1))
    by_date = Map.new(assigns.days, &{&1.date, &1})

    bars =
      for {letter, offset} <- Enum.with_index(@weekday_letters) do
        date = Date.add(monday, offset)
        day = by_date[date]
        km = if day, do: (day.distance_m || 0.0) / 1000, else: 0.0

        %{
          value: km,
          label: letter,
          color: if(date == assigns.today, do: "var(--color-signal)", else: "var(--color-text)"),
          title: "#{format_date(date)} · #{number(km, 1)} km"
        }
      end

    current = assigns.weeks.current.distance_m
    previous = assigns.weeks.previous.distance_m

    assigns =
      assign(assigns,
        bars: bars,
        km: current / 1000,
        share: if(previous > 0, do: current / previous * 100)
      )

    ~H"""
    <section class={["card flex flex-col px-5 pb-5 pt-4", @class]}>
      <div class="flex items-baseline justify-between">
        <h2 class="text-sm font-semibold text-text">Cette semaine</h2>
        <span class="num text-[11px] font-medium text-faint">
          {count(@weeks.current.activity_count, "seance")}
        </span>
      </div>

      <div class="mt-3 flex items-end justify-between gap-4">
        <div>
          <span class="display text-[3.25rem] text-text">{number(@km, 1)}</span>
          <span class="ml-1 text-sm font-medium text-dim">km</span>
          <div class="num mt-1 text-xs text-faint">
            {Pace.format_duration(@weeks.current.moving_time_s)} de course
          </div>
        </div>
        <.ring
          :if={@share}
          percent={@share}
          color={if @share >= 100, do: "var(--color-form)", else: "var(--color-signal)"}
          size="h-16 w-16"
          stroke={10}
        >
          <span class="num text-xs font-bold text-text">{round(@share)}%</span>
        </.ring>
      </div>
      <div :if={@share} class="mt-1 text-right text-[11px] text-faint">
        de la semaine passee · {number(@weeks.previous.distance_m / 1000, 1)} km
      </div>

      <.bars bars={@bars} height="h-20" class="mt-auto pt-4" />
    </section>
    """
  end

  attr :fit, :any, required: true
  attr :fits, :list, required: true
  attr :class, :string, default: nil

  defp cs_hero(assigns) do
    recent = Enum.filter(assigns.fits, &is_number(&1.cs_ms))
    first = List.first(recent)

    gain =
      if first && assigns.fit && assigns.fit.cs_ms, do: secs_gain(first.cs_ms, assigns.fit.cs_ms)

    assigns = assign(assigns, trend: Enum.map(recent, & &1.cs_ms), gain: gain)

    ~H"""
    <section class={["card flex flex-col px-5 pb-5 pt-4", @class]}>
      <div class="flex items-baseline justify-between">
        <h2 class="text-sm font-semibold text-text">Vitesse critique</h2>
        <span class="text-[11px] font-medium text-faint">12 mois</span>
      </div>

      <div :if={@fit && @fit.cs_ms} class="mt-3">
        <span class="display text-[3.25rem] text-signal">{Pace.format(@fit.cs_ms)}</span>
        <span class="ml-1 text-sm font-medium text-dim">/km</span>
        <div :if={@gain} class="mt-1 text-xs">
          <span class={["num font-semibold", if(@gain >= 0, do: "text-form", else: "text-alert")]}>
            {if @gain >= 0, do: "−", else: "+"}{abs(round(@gain))} s/km
          </span>
          <span class="text-faint">sur la periode</span>
        </div>
      </div>

      <.sparkline values={@trend} class="mt-auto h-16 w-full pt-3" />

      <div :if={@fit} class="mt-3 flex gap-2">
        <span class="chip">VDOT <span class="num">{number(@fit.vdot, 1)}</span></span>
        <span class="chip">D' <span class="num">{number(@fit.d_prime_m, 0)} m</span></span>
      </div>
    </section>
    """
  end

  # Gain d'allure, en secondes au kilometre : c'est l'unite dans laquelle un
  # coureur pense sa progression, pas les metres par seconde.
  defp secs_gain(from_ms, to_ms) when from_ms > 0 and to_ms > 0,
    do: 1000 / from_ms - 1000 / to_ms

  defp secs_gain(_from, _to), do: nil

  attr :fit, :any, required: true
  attr :goals, :list, required: true

  # Les predictions et l'objectif rond suivant, distance par distance : les
  # deux repondent a la meme question, « et en course, ca donnerait quoi ».
  defp race_strip(assigns) do
    goals = Map.new(assigns.goals, &{&1.distance_m * 1.0, &1})

    races =
      if assigns.fit && map_size(assigns.fit.predictions) > 0 do
        assigns.fit
        |> sorted_predictions()
        |> Enum.with_index()
        |> Enum.map(fn {{distance, time}, i} ->
          %{distance: distance, time: time, goal: goals[distance], i: i}
        end)
      else
        []
      end

    assigns = assign(assigns, :races, races)

    ~H"""
    <section :if={@races != []} class="card">
      <.panel_head
        title="En course, aujourd'hui"
        note={@fit.exponent_source == "literature" && "exposant moyen"}
      />
      <div class="grid grid-cols-2 gap-2 px-4 pb-4 md:grid-cols-3 2xl:grid-cols-6">
        <article :for={race <- @races} class="tile rise px-4 py-3.5" style={"--i: #{race.i + 2}"}>
          <div class="label">{Pace.distance_label(race.distance)}</div>
          <div class="display mt-2 text-[2rem] text-text">{Pace.format_duration(race.time)}</div>
          <div class="num mt-1 text-[11px] text-dim">
            {Pace.format(race.distance / race.time)} /km
          </div>
          <div
            :if={race.goal}
            class="mt-3 flex items-baseline justify-between border-t border-line pt-2"
          >
            <span class="num text-[11px] text-faint">
              cap {Pace.format_duration(race.goal.goal_time_s)}
            </span>
            <.goal_outcome result={race.goal.result} />
          </div>
        </article>
      </div>
    </section>
    """
  end

  attr :activities, :list, required: true

  # Les dernieres seances en cartes : la distance en grand, la charge en barre
  # relative aux autres cartes, pour voir d'un coup d'oeil la sortie qui a pese.
  defp session_cards(assigns) do
    top = assigns.activities |> Enum.map(&(&1.load || 0)) |> Enum.max(fn -> 0 end)
    assigns = assign(assigns, :top, top)

    ~H"""
    <section :if={@activities != []} class="card">
      <div class="flex items-baseline justify-between gap-4 px-5 pb-3 pt-4">
        <h2 class="text-sm font-semibold text-text">Dernieres seances</h2>
        <.link
          patch={~p"/seances"}
          class="text-[11px] font-semibold text-signal hover:underline"
        >
          tout voir →
        </.link>
      </div>
      <div class="grid grid-cols-2 gap-2 px-4 pb-4 md:grid-cols-3 2xl:grid-cols-6">
        <.link
          :for={{activity, i} <- Enum.with_index(@activities)}
          navigate={~p"/seance/#{activity.id}"}
          class="tile rise group flex flex-col px-4 py-3.5 transition-colors hover:bg-line-bright"
          style={"--i: #{i + 2}"}
        >
          <div class="flex items-center justify-between">
            <span class="text-[11px] font-semibold text-faint">
              {format_date(activity.local_date)}
            </span>
            <span class="hero-arrow-up-right h-3.5 w-3.5 bg-faint transition-colors group-hover:bg-signal" />
          </div>
          <div class="mt-1 truncate text-[13px] font-semibold text-text">
            {activity.name || "Seance"}
          </div>
          <div class="mt-2">
            <span class="display text-[2rem] text-text">
              {number((activity.distance_m || 0) / 1000, 1)}
            </span>
            <span class="text-xs font-medium text-faint">km</span>
          </div>
          <div class="num mt-1 text-[11px] text-dim">
            {Pace.format(activity.avg_speed_ms)} /km
            <span :if={activity.avg_hr} class="text-faint">· {activity.avg_hr} bpm</span>
          </div>
          <div class="mt-3 flex items-center gap-2">
            <.hbar
              percent={if @top > 0, do: (activity.load || 0) / @top * 100, else: 0}
              i={i}
              class="h-1.5 flex-1"
            />
            <span class="num w-7 text-right text-[11px] font-semibold text-signal">
              {number(activity.load, 0)}
            </span>
          </div>
        </.link>
      </div>
    </section>
    """
  end

  defp view_form(assigns) do
    ~H"""
    <div class="board min-h-full">
      <.form_row form={@form} days={@load_days} />
      <.load_row days={@load_days} since={@since} until={@until} selection={@selection} />
      <div class="grid grid-cols-1 gap-3 xl:grid-cols-12">
        <section class="card xl:col-span-7">
          <.panel_head title="Calendrier de charge" note={range_note(@since, @until, @selection)} />
          <div class="px-5 pb-5">
            <.load_calendar days={@load_days} class="w-full" />
            <.calendar_facts days={@load_days} />
          </div>
        </section>
        <section class="card xl:col-span-5">
          <.intensity_panel
            bands={@pace_bands}
            zones={@zones}
            garmin_floors={@zone_floors}
            derived={@derived_zones}
            lag={@cardiac_lag}
          />
        </section>
      </div>

      <.risk_panel risk={@risk} />

      <.threshold_panel :if={@threshold} threshold={@threshold} />

      <.efficiency_panel efficiency={@efficiency} />

      <.overlay_panel
        mine={@my_load}
        theirs={@garmin_load}
        correlation={@load_correlation}
      />
      <div class="card">
        <.recent_panel activities={Enum.take(@recent, 8)} title="Dernieres seances" />
      </div>
    </div>
    """
  end

  defp view_sessions(assigns) do
    ~H"""
    <div class="board min-h-full">
      <.sport_picker current={@sport_filter} sports={@sports} />
      <.sessions_summary activities={@sessions} />
      <div class="grid grid-cols-1 gap-3 xl:grid-cols-12">
        <div class="xl:col-span-8">
          <.weekly_volume activities={@sessions} />
        </div>
        <section class="card xl:col-span-4">
          <.panel_head title="Types de seance" note="deduits des mesures" />
          <div class="px-5 pb-5">
            <.kind_breakdown breakdown={Analytics.kind_breakdown(@sessions, @kinds)} />
          </div>
        </section>
      </div>
      <.gear_panel usage={@gear} />
      <.session_list activities={@sessions} kinds={@kinds} />
    </div>
    """
  end

  attr :usage, :list, required: true

  # Le kilometrage de chaque paire, face a la duree de vie annoncee dans
  # Connect. La part attribuee par date est dite a part : c'est une deduction,
  # pas un releve.
  defp gear_panel(assigns) do
    ~H"""
    <section class="card">
      <.panel_head title="Chaussures" note="kilometrage depuis la mise en service" />

      <p :if={@usage == []} class="max-w-prose px-5 pb-5 text-[11px] leading-relaxed text-faint">
        Aucune paire connue. Elles s'importent depuis l'export Garmin avec <span class="num text-dim">mix soleus.gear &lt;dossier DI_CONNECT&gt;</span>.
      </p>

      <div :if={@usage != []} class="grid grid-cols-1 gap-2 px-4 pb-4 md:grid-cols-2 xl:grid-cols-3">
        <div :for={item <- @usage} class="tile px-4 py-3.5">
          <div class="flex items-baseline justify-between gap-2">
            <span class="truncate text-[13px] font-semibold text-text">{item.gear.name}</span>
            <span class="text-[10px] font-semibold uppercase text-faint">
              {if item.gear.status == "retired", do: "retiree", else: "en service"}
            </span>
          </div>
          <div class="mt-2 flex items-baseline gap-2">
            <span class={["display text-[2rem]", wear_class(item.share)]}>
              {number(item.distance_m / 1000, 0)}
            </span>
            <span class="text-xs font-medium text-faint">
              km{if item.gear.max_m, do: " / #{number(item.gear.max_m / 1000, 0)}"}
            </span>
          </div>
          <.hbar
            :if={item.share}
            percent={min(item.share * 100, 100)}
            color={wear_color(item.share)}
            class="mt-2 h-1.5"
          />
          <p class="mt-2 text-[10px] leading-relaxed text-faint">
            {count(item.count, "seance")}
            <span :if={item.dated > 0}>
              · {item.dated} attribuee{if item.dated > 1, do: "s"} par date
            </span>
            <span :if={item.gear.started_on}>· depuis le {format_date(item.gear.started_on)}</span>
            <span :if={item.share && item.share >= 0.8} class="text-fatigue">
              · a remplacer bientot
            </span>
          </p>
        </div>
      </div>
    </section>
    """
  end

  defp wear_class(share) when is_number(share) and share >= 1.0, do: "text-alert"
  defp wear_class(share) when is_number(share) and share >= 0.8, do: "text-fatigue"
  defp wear_class(_share), do: "text-text"

  defp wear_color(share) when share >= 1.0, do: "var(--color-alert)"
  defp wear_color(share) when share >= 0.8, do: "var(--color-fatigue)"
  defp wear_color(_share), do: "var(--color-signal)"

  attr :activities, :list, required: true

  defp sessions_summary(assigns) do
    acts = assigns.activities

    assigns =
      assign(assigns,
        count: length(acts),
        km: acts |> Enum.map(&(&1.distance_m || 0)) |> Enum.sum() |> Kernel./(1000),
        time: acts |> Enum.map(&(&1.moving_time_s || 0)) |> Enum.sum(),
        load: acts |> Enum.map(&(&1.load || 0)) |> Enum.sum()
      )

    ~H"""
    <div class="grid grid-cols-2 gap-3 md:grid-cols-4">
      <.stat
        label="seances"
        value={Integer.to_string(@count)}
        note="sur la periode"
        tone="signal"
        signal
      />
      <.stat label="distance" value={number(@km, 0)} note="kilometres" />
      <.stat label="temps" value={Pace.format_duration(@time)} note="en mouvement" />
      <.stat label="charge" value={number(@load, 0)} note="cumulee" tone="fatigue" />
    </div>
    """
  end

  attr :activities, :list, required: true

  # Le volume par semaine, lundi a dimanche. Les semaines sans seance restent
  # dans la serie : un trou dans l'entrainement doit se voir comme un trou.
  defp weekly_volume(assigns) do
    by_week =
      Enum.group_by(assigns.activities, fn a ->
        Date.add(a.local_date, -(Date.day_of_week(a.local_date) - 1))
      end)

    weeks = consecutive_mondays(Map.keys(by_week))
    last = length(weeks) - 1

    bars =
      weeks
      |> Enum.with_index()
      |> Enum.map(fn {monday, i} ->
        previous = if i > 0, do: Enum.at(weeks, i - 1)
        week_bar(monday, previous, by_week[monday] || [], i == last)
      end)

    best = bars |> Enum.map(& &1.value) |> Enum.max(fn -> 0 end)
    average = if bars == [], do: 0, else: Enum.sum(Enum.map(bars, & &1.value)) / length(bars)

    assigns = assign(assigns, bars: bars, best: best, average: average)

    ~H"""
    <section :if={@bars != []} class="card px-5 pb-5 pt-4">
      <div class="flex flex-wrap items-baseline justify-between gap-4">
        <h2 class="text-sm font-semibold text-text">Volume par semaine</h2>
        <div class="flex gap-5 text-[11px] text-faint">
          <span>moyenne <span class="num font-semibold text-text">{number(@average, 1)} km</span></span>
          <span>meilleure <span class="num font-semibold text-signal">{number(@best, 1)} km</span></span>
        </div>
      </div>
      <.bars bars={@bars} height="h-36" class="mt-4" />
    </section>
    """
  end

  defp consecutive_mondays([]), do: []

  defp consecutive_mondays(mondays) do
    first = Enum.min(mondays, Date)
    count = div(Date.diff(Enum.max(mondays, Date), first), 7)
    for k <- 0..count, do: Date.add(first, 7 * k)
  end

  defp week_bar(monday, previous, activities, current?) do
    km = activities |> Enum.map(&(&1.distance_m || 0)) |> Enum.sum() |> Kernel./(1000)
    new_month? = is_nil(previous) or previous.month != monday.month

    %{
      value: km,
      label: if(new_month?, do: month_short(monday.month)),
      title: "semaine du #{format_date(monday)} · #{number(km, 1)} km",
      color: if(current?, do: "var(--color-signal)", else: "var(--color-accent)")
    }
  end

  attr :activities, :list, required: true
  attr :kinds, :map, default: %{}

  # Une ligne par seance, lisible sans en-tete de colonnes : chaque chiffre
  # porte son unite, et la charge se compare aux autres par la longueur de
  # sa barre.
  defp session_list(assigns) do
    top = assigns.activities |> Enum.map(&(&1.load || 0)) |> Enum.max(fn -> 0 end)
    assigns = assign(assigns, top: top, rows: Enum.with_index(assigns.activities))

    ~H"""
    <section class="card">
      <.panel_head title="Seances" note={"#{length(@activities)} affichees"} />
      <div class="flex flex-col gap-1.5 px-3 pb-3">
        <.link
          :for={{activity, i} <- @rows}
          navigate={~p"/seance/#{activity.id}"}
          class="rise group grid grid-cols-[3.5rem_1fr_auto] items-center gap-4 rounded-xl px-3 py-2.5 transition-colors hover:bg-panel-raised md:grid-cols-[3.5rem_minmax(0,1fr)_6rem_5rem_4rem_10rem_4rem]"
          style={"--i: #{min(i, 12)}"}
        >
          <div class="flex flex-col items-center rounded-lg bg-panel-raised py-1.5 group-hover:bg-line-bright">
            <span class="display text-xl text-text">{activity.local_date.day}</span>
            <span class="text-[10px] font-semibold uppercase text-faint">
              {month_short(activity.local_date.month)}
            </span>
          </div>
          <div class="min-w-0">
            <div class="truncate text-[13px] font-semibold text-text">
              {activity.name || "Seance"}
            </div>
            <div class="num mt-0.5 flex items-center gap-2 text-[11px] text-faint">
              <span>
                {Pace.format_duration(activity.moving_time_s)} · {sport_label(activity.sport)}
              </span>
              <.kind_chip kind={@kinds[activity.id]} />
            </div>
          </div>
          <div class="text-right md:text-left">
            <span class="display text-2xl text-text">
              {number((activity.distance_m || 0) / 1000, 1)}
            </span>
            <span class="text-[11px] text-faint">km</span>
          </div>
          <div class="num hidden text-xs text-dim md:block">
            {Pace.format(activity.avg_speed_ms)} /km
          </div>
          <div class="num hidden text-xs text-dim md:block">
            {activity.avg_hr || "—"} <span class="text-faint">bpm</span>
          </div>
          <div class="hidden items-center gap-2 md:flex">
            <.hbar
              percent={if @top > 0, do: (activity.load || 0) / @top * 100, else: 0}
              i={min(i, 12)}
              class="h-1.5 flex-1"
            />
            <span class="num w-7 text-right text-[11px] font-semibold text-signal">
              {number(activity.load, 0)}
            </span>
          </div>
          <div
            class="num hidden text-right text-xs md:block"
            style={decoupling_style(activity.decoupling)}
            title="derive cardiaque"
          >
            {decoupling_label(activity.decoupling)}
          </div>
        </.link>
      </div>
    </section>
    """
  end

  # -- vue Corps ---------------------------------------------------------------

  defp view_body(assigns) do
    {snapshot, as_of} =
      case assigns.health_snapshot do
        {snapshot, as_of} -> {snapshot, as_of}
        nil -> {nil, nil}
      end

    assigns =
      assigns
      |> assign(:systems, Health.systems(snapshot))
      |> assign(:snapshot, snapshot)
      |> assign(:as_of, as_of)

    ~H"""
    <div class="board min-h-full">
      <div class="grid grid-cols-1 gap-3 xl:grid-cols-12">
        <section class="card xl:col-span-4">
          <.panel_head
            title="Etat general"
            note={@as_of && format_date(@as_of)}
          />
          <div class="flex justify-center px-5 pb-6">
            <.body_figure systems={@systems} class="max-h-[58vh] w-auto" />
          </div>
          <p class="px-5 pb-5 text-[11px] leading-relaxed text-faint">
            Chaque region prend l'etat le plus degrade des mesures qui s'y
            rattachent. Les seuils viennent des lignes de base que Garmin etablit
            sur ton propre historique, pas de normes generales.
          </p>
        </section>

        <section class="card xl:col-span-8">
          <.panel_head title="Systemes" note={"#{length(@systems)} mesures"} />
          <div class="grid grid-cols-1 gap-2 px-4 pb-4 sm:grid-cols-2 2xl:grid-cols-3">
            <.system_card :for={system <- @systems} system={system} />
          </div>

          <.comparison current={@health_averages} previous={@previous_averages} days={@period} />
        </section>
      </div>

      <div class="grid grid-cols-1 gap-3 xl:grid-cols-2">
        <.wellness_panel
          id="chart-hrv"
          series_label="variabilite"
          unit=" ms"
          title="Variabilite cardiaque"
          note="nocturne, avec ta fourchette normale"
          points={wellness_points(@wellness, :hrv_overnight)}
          baseline={baseline(@snapshot, :hrv_baseline_low, :hrv_baseline_high)}
          color="var(--color-signal)"
        />
        <.wellness_panel
          id="chart-rhr"
          series_label="FC au repos"
          unit=" bpm"
          title="Frequence au repos"
          note="plus bas, mieux c'est"
          points={wellness_points(@wellness, :resting_hr)}
          baseline={baseline(@snapshot, :hr_baseline_low, :hr_baseline_high)}
          color="var(--color-alert)"
        />
        <.wellness_panel
          id="chart-stress"
          series_label="stress moyen"
          title="Stress"
          note="moyenne de la journee"
          points={wellness_points(@wellness, :stress_avg)}
          color="var(--color-alert)"
        />
        <.wellness_panel
          id="chart-battery"
          series_label="pic"
          title="Reserve d'energie"
          note="pic quotidien"
          points={wellness_points(@wellness, :body_battery_high)}
          color="var(--color-fatigue)"
        />
      </div>

      <.sleep_panel nights={@wellness} />

      <.readiness_check_panel :if={@readiness_check} check={@readiness_check} />
    </div>
    """
  end

  attr :check, :map, required: true

  # Le back-test du score de disponibilite. Il se lit comme la calibration du
  # moteur : un instrument qui ne se confronte pas a la realite n'a que l'air
  # serieux.
  defp readiness_check_panel(assigns) do
    ~H"""
    <section class="card">
      <.panel_head
        title="Le score de disponibilite tient-il ?"
        note={count(@check.samples, "sortie confrontee", "sorties confrontees")}
      />
      <div class="grid grid-cols-1 gap-4 px-5 pb-5 xl:grid-cols-12">
        <div class="xl:col-span-5">
          <div class={["text-sm font-semibold", check_class(@check.verdict)]}>
            {Signals.explain_check(@check.verdict)}
          </div>
          <div :if={@check.correlation} class="num mt-1 text-xs text-faint">
            correlation {signed(@check.correlation, 2)} entre le score du matin et l'efficacite de la sortie
          </div>
          <p class="mt-3 text-[11px] leading-relaxed text-faint">
            Pour chaque footing ou sortie longue, le score est recalcule tel qu'il
            se presentait ce matin-la, puis rapproche de l'efficacite aerobie de la
            sortie — sa distance par battement, comparee a la mediane des six
            semaines precedentes. La frequence cardiaque au poignet est bruitee :
            un lien faible peut venir de la mesure autant que du score.
          </p>
        </div>

        <dl class="grid grid-cols-1 content-start gap-2 xl:col-span-7">
          <div
            :for={band <- @check.bands}
            class="tile flex items-baseline justify-between gap-4 px-4 py-3"
          >
            <dt class="flex items-center gap-2 text-xs font-medium text-dim">
              <span
                class="h-2 w-2 rounded-full"
                style={"background-color: #{readiness_color(band.level)}"}
              ></span>
              {readiness_band_label(band.level)}
              <span class="num text-faint">· {count(band.count, "sortie")}</span>
            </dt>
            <dd class="num text-sm font-semibold text-text">
              {residual_text(band.mean_residual)}
              <span class="text-[11px] font-normal text-faint">d'efficacite</span>
            </dd>
          </div>
        </dl>
      </div>
    </section>
    """
  end

  defp check_class(:confirmed), do: "text-form"
  defp check_class(:weak), do: "text-fatigue"
  defp check_class(:contradicted), do: "text-alert"
  defp check_class(_other), do: "text-dim"

  defp readiness_band_label(:ready), do: "jours « prets »"
  defp readiness_band_label(:moderate), do: "jours moyens"
  defp readiness_band_label(:compromised), do: "jours reduits"

  defp residual_text(nil), do: "—"
  defp residual_text(residual), do: signed(residual * 100, 1) <> " %"

  attr :nights, :list, required: true

  defp sleep_panel(assigns) do
    ~H"""
    <section class="card">
      <.panel_head
        title="Phases de sommeil"
        note={"#{Enum.count(@nights, & &1.sleep_total_s)} nuits"}
      />
      <div class="px-5 pb-5">
        <.sleep_chart nights={@nights} class="w-full" />
        <div class="mt-3 flex flex-wrap items-center gap-x-5 gap-y-1">
          <.legend :for={{_field, label, color} <- sleep_phases()} color={color} label={label} />
        </div>
      </div>
    </section>
    """
  end

  attr :days, :list, required: true

  # Trois lectures du calendrier qui ne sautent pas aux yeux sur la grille :
  # la regularite se voit mieux en chiffres qu'en cases.
  defp calendar_facts(assigns) do
    active = Enum.filter(assigns.days, &((&1.load || 0) > 0))
    biggest = Enum.max_by(active, & &1.load, fn -> nil end)

    streak =
      assigns.days
      |> Enum.chunk_by(&((&1.activity_count || 0) > 0))
      |> Enum.filter(&((hd(&1).activity_count || 0) > 0))
      |> Enum.map(&length/1)
      |> Enum.max(fn -> 0 end)

    assigns =
      assign(assigns,
        active: length(active),
        total: length(assigns.days),
        streak: streak,
        biggest: biggest
      )

    ~H"""
    <div class="mt-5 grid grid-cols-3 gap-2">
      <div class="tile px-4 py-3">
        <div class="label">jours actifs</div>
        <div class="mt-1.5">
          <span class="display text-[1.75rem] text-signal">{@active}</span>
          <span class="text-xs text-faint">/ {@total}</span>
        </div>
      </div>
      <div class="tile px-4 py-3">
        <div class="label">plus longue serie</div>
        <div class="mt-1.5">
          <span class="display text-[1.75rem] text-text">{@streak}</span>
          <span class="text-xs text-faint">jour(s)</span>
        </div>
      </div>
      <div class="tile px-4 py-3">
        <div class="label">plus grosse journee</div>
        <div class="mt-1.5">
          <span class="display text-[1.75rem] text-fatigue">{number(@biggest && @biggest.load, 0)}</span>
          <span :if={@biggest} class="text-xs text-faint">le {format_date(@biggest.date)}</span>
        </div>
      </div>
    </div>
    """
  end

  attr :mine, :list, required: true
  attr :theirs, :list, required: true
  attr :correlation, :any, default: nil

  defp overlay_panel(assigns) do
    ~H"""
    <section class="card">
      <.panel_head
        title="Charge chronique : Soleus contre Garmin"
        note={correlation_note(@correlation)}
      />
      <div class="px-5 pb-5">
        <.overlay_chart
          mine={@mine}
          theirs={@theirs}
          mine_label="Soleus (CTL)"
          theirs_label="Garmin (charge chronique)"
          class="w-full"
        />
        <div class="mt-3 flex flex-wrap items-center gap-x-5 gap-y-1">
          <.legend color="var(--color-signal)" label="Soleus" />
          <.legend color="var(--color-fatigue)" label="Garmin" />
        </div>
        <p class="mt-3 max-w-prose text-[11px] leading-relaxed text-faint">
          Les deux echelles sont incomparables par construction — un score
          rapporte a la vitesse critique contre un EPOC estime — donc chaque
          serie est ramenee a sa propre amplitude et l'axe n'est pas gradue.
          Ce qui se compare, c'est la forme.
        </p>
      </div>
    </section>
    """
  end

  defp correlation_note(nil), do: "pas assez de jours communs"

  defp correlation_note(r) do
    qualite =
      cond do
        r > 0.9 -> "tres proches"
        r > 0.7 -> "concordants"
        r > 0.4 -> "partiellement concordants"
        true -> "divergents"
      end

    "r = #{Float.round(r, 2)} · #{qualite}"
  end

  defp view_compare(assigns) do
    ~H"""
    <div class="board min-h-full">
      <form
        id="compare-form"
        phx-change="set_compare"
        class="card flex flex-wrap items-end gap-6 px-5 py-4"
      >
        <.range_input legend="Periode A" prefix="a" from={@compare.a_from} to={@compare.a_to} accent />
        <.range_input legend="Periode B" prefix="b" from={@compare.b_from} to={@compare.b_to} />
      </form>

      <section class="card">
        <.panel_head
          title="Entrainement"
          note={"#{@compare_a.training.days} jours contre #{@compare_b.training.days}"}
        />
        <div class="grid grid-cols-2 gap-2 px-4 pb-4 sm:grid-cols-3 2xl:grid-cols-6">
          <.versus
            label="distance"
            a={@compare_a.training.distance_m}
            b={@compare_b.training.distance_m}
            format={:km}
          />
          <.versus
            label="temps"
            a={@compare_a.training.moving_time_s}
            b={@compare_b.training.moving_time_s}
            format={:duration}
          />
          <.versus
            label="seances"
            a={@compare_a.training.activity_count}
            b={@compare_b.training.activity_count}
          />
          <.versus
            label="charge cumulee"
            a={@compare_a.training.load}
            b={@compare_b.training.load}
            format={:count}
          />
          <.versus
            label="par semaine"
            a={per_week(@compare_a.training)}
            b={per_week(@compare_b.training)}
            format={:km}
          />
          <.versus
            label="charge chronique"
            a={@compare_a.training.ctl_end}
            b={@compare_b.training.ctl_end}
          />
        </div>
      </section>

      <section class="card">
        <.panel_head title="Sante" note="moyennes sur la periode" />
        <div class="grid grid-cols-2 gap-2 px-4 pb-4 sm:grid-cols-3 2xl:grid-cols-6">
          <.versus
            label="sommeil"
            a={@compare_a.health[:sleep_total_s]}
            b={@compare_b.health[:sleep_total_s]}
            format={:duration}
          />
          <.versus
            label="score de sommeil"
            a={@compare_a.health[:sleep_score]}
            b={@compare_b.health[:sleep_score]}
          />
          <.versus
            label="variabilite"
            a={@compare_a.health[:hrv_overnight]}
            b={@compare_b.health[:hrv_overnight]}
            unit=" ms"
          />
          <.versus
            label="FC au repos"
            a={@compare_a.health[:resting_hr]}
            b={@compare_b.health[:resting_hr]}
            unit=" bpm"
            lower_is_better
          />
          <.versus
            label="stress"
            a={@compare_a.health[:stress_avg]}
            b={@compare_b.health[:stress_avg]}
            lower_is_better
          />
          <.versus
            label="etat de forme"
            a={@compare_a.health[:training_readiness]}
            b={@compare_b.health[:training_readiness]}
          />
        </div>
      </section>

      <p class="max-w-prose px-1 text-[11px] leading-relaxed text-faint">
        Les deux periodes peuvent avoir des longueurs differentes. Les totaux
        cumules — distance, temps, charge — ne sont alors pas comparables tels
        quels ; la ligne « par semaine » l'est, elle.
      </p>
    </div>
    """
  end

  attr :legend, :string, required: true
  attr :prefix, :string, required: true
  attr :from, Date, required: true
  attr :to, Date, required: true
  attr :accent, :boolean, default: false

  defp range_input(assigns) do
    ~H"""
    <fieldset class="flex items-end gap-2">
      <legend class={["label mb-1.5", @accent && "text-signal"]}>{@legend}</legend>
      <input
        type="date"
        name={"#{@prefix}_from"}
        value={Date.to_iso8601(@from)}
        class="num field"
      />
      <span class="pb-1 text-[10px] text-faint">au</span>
      <input
        type="date"
        name={"#{@prefix}_to"}
        value={Date.to_iso8601(@to)}
        class="num field"
      />
    </fieldset>
    """
  end

  attr :label, :string, required: true
  attr :a, :any, default: nil
  attr :b, :any, default: nil
  attr :unit, :string, default: ""
  attr :format, :atom, default: :number
  attr :lower_is_better, :boolean, default: false

  # Les deux valeurs cote a cote, et leur ecart. L'ecart est colore selon le
  # sens du progres, qui depend de la mesure : gagner des battements au repos
  # est une mauvaise nouvelle, en gagner en variabilite une bonne.
  defp versus(assigns) do
    change = if is_number(assigns.a) and is_number(assigns.b), do: assigns.a - assigns.b

    improving? =
      is_number(change) and
        ((assigns.lower_is_better and change < 0) or (not assigns.lower_is_better and change > 0))

    top = max(abs(number_or_zero(assigns.a)), abs(number_or_zero(assigns.b)))
    share = fn v -> if top > 0, do: abs(number_or_zero(v)) / top * 100, else: 0 end

    assigns =
      assign(assigns,
        change: change,
        improving?: improving?,
        share_a: share.(assigns.a),
        share_b: share.(assigns.b)
      )

    ~H"""
    <div class="tile px-4 py-3.5">
      <div class="flex items-baseline justify-between gap-2">
        <span class="label">{@label}</span>
        <span
          :if={is_number(@change)}
          class="num rounded-full px-2 py-0.5 text-[10px] font-bold"
          style={
            if @improving?,
              do:
                "background-color: color-mix(in srgb, var(--color-form) 18%, transparent); color: var(--color-form)",
              else:
                "background-color: color-mix(in srgb, var(--color-fatigue) 18%, transparent); color: var(--color-fatigue)"
          }
        >
          {signed_measure(@change, @format, @unit)}
        </span>
      </div>
      <div class="display mt-2 text-[1.75rem] text-signal">
        {measure(@a, @format, @unit)}
      </div>
      <.hbar percent={@share_a} class="mt-2 h-1.5" />
      <div class="num mt-2.5 text-xs text-dim">{measure(@b, @format, @unit)}</div>
      <.hbar percent={@share_b} color="var(--color-line-bright)" i={1} class="mt-1.5 h-1.5" />
    </div>
    """
  end

  defp number_or_zero(value) when is_number(value), do: value
  defp number_or_zero(_value), do: 0

  defp per_week(%{distance_m: distance, weeks: weeks}) when weeks > 0, do: distance / weeks
  defp per_week(_totals), do: nil

  attr :bands, :list, required: true
  attr :zones, :list, required: true
  attr :garmin_floors, :any, default: nil
  attr :derived, :map, required: true
  attr :lag, :any, default: nil

  # Deux lectures de la meme chose, parce qu'elles ne disent pas la meme
  # chose et que l'ecart est lui-meme une information. L'allure vient en
  # premier : elle est immediate, la frequence cardiaque non.
  defp intensity_panel(assigns) do
    assigns =
      assigns
      |> assign(:easy, Zones.easy_pace_share(assigns.bands))
      |> assign(:grey, Zones.grey_pace_share(assigns.bands))
      |> assign(:hr_easy, hr_easy_share(assigns))

    ~H"""
    <.panel_head title="Repartition de l'intensite" note="allure, puis frequence" />

    <div class="px-5 pb-5">
      <div class="label mb-2">par allure</div>
      <.band_bar bands={@bands} />

      <%!-- Sans modele ajuste ni serie d'allure, les deux parts valent `nil` :
            la phrase disparait plutot que d'afficher un pourcentage invente. --%>
      <p :if={@easy && @grey} class="mt-3 text-[11px] leading-relaxed text-faint">
        <span class="num" style={"color: #{polar_color(@easy)}"}>{round(@easy)} %</span>
        du temps plus lent que l'allure marathon, et
        <span class="num text-dim">{round(@grey)} %</span>
        en zone grise. Le modele polarise situe le premier chiffre autour de 80 %.
      </p>

      <div class="mt-5 border-t border-line pt-4">
        <div class="label mb-2">par frequence cardiaque</div>
        <.zone_bar zones={@zones} floors={@garmin_floors} class="w-full" />
      </div>

      <dl
        :if={@derived.source == :measured}
        class="mt-5 grid grid-cols-2 gap-x-5 gap-y-3 border-t border-line pt-4"
      >
        <.metric label="FC max observee" value={"#{@derived.max_hr} bpm"} />
        <.metric label="FC au seuil (6 mois)" value={"#{@derived.threshold_hr} bpm"} />
        <.metric label="zones derivees" value={Enum.join(@derived.floors, " · ")} />
        <.metric label="zones de la montre" value={garmin_text(@garmin_floors)} />
      </dl>

      <p :if={@lag} class="mt-4 text-[11px] leading-relaxed text-faint">
        Ta frequence met <span class="num text-dim">{Pace.format_duration(@lag.median_s)}</span>
        a rejoindre le regime de la seance, et
        <span class="num text-dim">{Pace.format_duration(@lag.p75_s)}</span>
        sur un quart des sorties. C'est pour cela que la lecture par allure fait
        foi ici : sur le debut d'une sortie, la frequence decrit mal l'effort
        reellement fourni.
      </p>
    </div>
    """
  end

  attr :efficiency, :map, required: true

  # L'efficacite aerobie se lit en allure a frequence fixe : « a 150 bpm, je
  # cours a 5:40 » parle mieux qu'un nombre de metres par battement. Le graphe
  # garde, lui, le rapport brut, seance par seance.
  defp efficiency_panel(assigns) do
    eff = assigns.efficiency

    assigns =
      assign(assigns,
        points: Enum.map(eff.points, &{&1.date, Float.round(&1.ef, 3)}),
        gain_s: pace_gain(eff.start_speed_ms, eff.end_speed_ms)
      )

    ~H"""
    <section class="card">
      <.panel_head
        title="Efficacite aerobie"
        note={count(length(@efficiency.points), "sortie en endurance")}
      />

      <p :if={length(@efficiency.points) < 2} class="px-5 pb-5 text-[11px] leading-relaxed text-faint">
        Pas assez de sorties en endurance avec frequence cardiaque sur la periode
        pour suivre l'efficacite.
      </p>

      <div
        :if={length(@efficiency.points) >= 2}
        class="grid grid-cols-1 gap-4 px-5 pb-5 xl:grid-cols-12"
      >
        <div class="grid grid-cols-2 content-start gap-2 xl:col-span-4">
          <.stat
            label={"allure a #{@efficiency.ref_hr} bpm"}
            value={pace_or_dash(@efficiency.end_speed_ms)}
            note={
              @efficiency.start_speed_ms &&
                "contre #{pace_or_dash(@efficiency.start_speed_ms)} en debut de periode"
            }
            tone="signal"
            signal
          />
          <.stat
            label="gain"
            value={gain_text(@gain_s)}
            note="secondes au kilometre, a frequence egale"
            tone={gain_tone(@gain_s)}
          />
          <.stat
            label="derive cardiaque"
            value={decoupling_label(@efficiency.decoupling)}
            note="mediane des sorties ; sous 5 %, l'endurance tient"
          />
          <.stat
            label="tendance"
            value={trend_text(@efficiency.change_pct)}
            note={trend_note(@efficiency.r2)}
          />
        </div>

        <div class="xl:col-span-8">
          <.daily_chart
            id="chart-efficiency"
            points={@points}
            series_label="metres par battement"
            unit=" m"
            color="var(--color-signal)"
            class="w-full"
          />
          <p class="mt-2 text-[10px] leading-relaxed text-faint">
            Distance parcourue par battement de coeur sur les footings et sorties
            longues — allure corrigee de la pente quand elle existe. Plus haut,
            c'est mieux : on va plus loin pour le meme travail cardiaque.
          </p>
        </div>
      </div>
    </section>
    """
  end

  attr :risk, :map, required: true

  # Le rapport aigu sur chronique se lit dans le temps : une valeur isolee dit
  # ou l'on est, la courbe dit si les pics reviennent a chaque reprise.
  defp risk_panel(assigns) do
    summary = assigns.risk.summary
    today = summary.today

    assigns =
      assign(assigns,
        summary: summary,
        today: today,
        points: for(day <- assigns.risk.days, is_number(day.acwr), do: {day.date, day.acwr})
      )

    ~H"""
    <section class="card">
      <.panel_head title="Risque de blessure" note="rapport aigu / chronique, monotonie" />

      <p :if={length(@points) < 2} class="px-5 pb-5 text-[11px] leading-relaxed text-faint">
        Pas encore assez de charge pour situer la semaine par rapport a l'habitude.
      </p>

      <div :if={length(@points) >= 2} class="grid grid-cols-1 gap-4 px-5 pb-5 xl:grid-cols-12">
        <div class="grid grid-cols-2 content-start gap-2 xl:col-span-4">
          <.stat
            label="aigu / chronique"
            value={ratio_text(@today && @today.acwr)}
            note={Risk.explain(@summary.zone)}
            tone={risk_tone(@summary.zone)}
            signal
          />
          <.stat
            label="jours a risque"
            value={share_text(@summary.danger_share)}
            note="au-dessus de 1,5 sur la periode"
            tone={if (@summary.danger_share || 0) > 0.1, do: "fatigue", else: "text"}
          />
          <.stat
            label="monotonie"
            value={ratio_text(@today && @today.monotony)}
            note="sept derniers jours ; alerte au-dela de 2"
            tone={if @summary.monotony_alert, do: "fatigue", else: "text"}
          />
          <.stat
            label="contrainte"
            value={number(@today && @today.strain, 0)}
            note="charge de la semaine x monotonie"
          />
        </div>

        <div class="xl:col-span-8">
          <.daily_chart
            id="chart-risk"
            points={@points}
            series_label="aigu / chronique"
            baseline={Risk.sweet_spot()}
            color="var(--color-fatigue)"
            class="w-full"
          />
          <p class="mt-2 text-[10px] leading-relaxed text-faint">
            Charge des sept derniers jours rapportee a celle des quatre dernieres
            semaines, en moyennes exponentielles. La bande marque la fenetre 0,8 –
            1,3 ou la charge progresse sans exposer (Gabbett, 2016) ; au-dela de
            1,5, le risque de blessure monte nettement. Chez toi, les pics viennent
            des reprises a pleine charge apres une semaine sans courir.
          </p>
        </div>
      </div>
    </section>
    """
  end

  defp ratio_text(value) when is_number(value), do: number(value, 2)
  defp ratio_text(_value), do: "—"

  defp share_text(nil), do: "—"
  defp share_text(share), do: "#{round(share * 100)} %"

  defp risk_tone(:danger), do: "alert"
  defp risk_tone(:watch), do: "fatigue"
  defp risk_tone(:sweet), do: "form"
  defp risk_tone(_zone), do: "text"

  defp pace_or_dash(nil), do: "—"
  defp pace_or_dash(speed), do: "#{Pace.format(speed)}/km"

  # Positif quand l'allure a frequence egale s'est acceleree.
  defp pace_gain(start, finish) when is_number(start) and is_number(finish),
    do: Pace.per_km(start) - Pace.per_km(finish)

  defp pace_gain(_start, _finish), do: nil

  defp gain_text(nil), do: "—"
  defp gain_text(seconds), do: signed(seconds, 0) <> " s"

  defp gain_tone(seconds) when is_number(seconds) and seconds >= 3, do: "form"
  defp gain_tone(seconds) when is_number(seconds) and seconds <= -3, do: "alert"
  defp gain_tone(_seconds), do: "text"

  defp trend_text(nil), do: "—"
  defp trend_text(pct), do: signed(pct, 1) <> " %"

  # Un R² faible ne rend pas la pente fausse, il dit qu'elle se lit dans un
  # nuage disperse : la frequence d'une montre au poignet bouge d'une sortie a
  # l'autre bien plus que la forme.
  defp trend_note(nil), do: "il faut six sorties sur trois semaines"
  defp trend_note(r2) when r2 >= 0.3, do: "tendance nette (R² #{Float.round(r2, 2)})"

  defp trend_note(r2),
    do: "nuage disperse (R² #{Float.round(r2, 2)}), a lire comme une indication"

  attr :bands, :list, required: true

  @band_colors [
    "var(--color-form)",
    "var(--color-fatigue)",
    "var(--color-signal)",
    "var(--color-alert)"
  ]

  defp band_bar(assigns) do
    total = Enum.sum(assigns.bands)

    assigns =
      assign(
        assigns,
        :segments,
        assigns.bands
        |> Enum.zip(Zones.pace_bands())
        |> Enum.zip(@band_colors)
        |> Enum.map(fn {{seconds, label}, color} ->
          %{label: label, color: color, share: if(total > 0, do: seconds / total * 100, else: 0)}
        end)
        |> Enum.reject(&(&1.share < 0.3))
      )

    ~H"""
    <div class="flex items-center gap-6">
      <.donut segments={@segments}>
        <span class="display text-[2.25rem] text-text">
          {round(List.first(@segments, %{share: 0}).share)}<span class="text-lg">%</span>
        </span>
        <span class="text-[10px] font-semibold uppercase text-faint">facile</span>
      </.donut>

      <div class="grid flex-1 grid-cols-1 gap-2.5">
        <div :for={{segment, i} <- Enum.with_index(@segments)}>
          <div class="flex items-baseline justify-between">
            <span class="flex items-center gap-2 text-xs font-medium text-dim">
              <span class="h-2 w-2 rounded-full" style={"background-color: #{segment.color}"}></span>
              {segment.label}
            </span>
            <span class="num text-xs font-semibold text-text">{round(segment.share)} %</span>
          </div>
          <.hbar percent={segment.share} color={segment.color} i={i} class="mt-1 h-1" />
        </div>
      </div>
    </div>
    """
  end

  defp polar_color(share) when share >= 70, do: "var(--color-form)"
  defp polar_color(share) when share >= 55, do: "var(--color-fatigue)"
  defp polar_color(_share), do: "var(--color-alert)"

  attr :threshold, :map, required: true

  # Le seuil n'est pas une constante : il suit la condition, et les zones avec
  # lui. La courbe montre de combien il a bouge, les deux estimations disent
  # sur quoi repose le chiffre retenu.
  defp threshold_panel(assigns) do
    history = assigns.threshold.history
    latest = List.last(history)

    assigns =
      assign(assigns,
        latest: latest,
        points: Enum.map(history, &{&1.date, &1.threshold_hr * 1.0}),
        all_time: elem(assigns.threshold.all_time, 0)
      )

    ~H"""
    <section class="card">
      <.panel_head title="Seuil cardiaque" note="recalcule chaque mois sur six mois" />

      <p :if={is_nil(@latest)} class="px-5 pb-5 text-[11px] leading-relaxed text-faint">
        Pas encore cinq efforts de quinze minutes ou plus tenus pres de la vitesse
        critique : le seuil reste estime sur tout l'historique.
      </p>

      <div :if={@latest} class="grid grid-cols-1 gap-4 px-5 pb-5 xl:grid-cols-12">
        <div class="grid grid-cols-2 content-start gap-2 xl:col-span-4">
          <.stat
            label="FC au seuil"
            value={"#{@latest.threshold_hr}"}
            note={"bpm, sur " <> count(@latest.samples, "effort")}
            tone="signal"
            signal
          />
          <.stat
            label="sur l'historique"
            value={if @all_time, do: "#{@all_time}", else: "—"}
            note="efforts maximaux de 15 a 45 min"
          />
          <.stat
            label="dispersion"
            value={"#{@latest.low_hr}–#{@latest.high_hr}"}
            note="bpm, a allure de seuil"
          />
          <.stat
            label="zones derivees"
            value={"Z4 #{Enum.at(@threshold.floors, 3, "—")}"}
            note={Enum.join(@threshold.floors, " · ")}
          />
        </div>

        <div class="xl:col-span-8">
          <.daily_chart
            id="chart-threshold"
            points={@points}
            series_label="FC au seuil"
            unit=" bpm"
            color="var(--color-accent)"
            class="w-full"
          />
          <p class="mt-2 text-[10px] leading-relaxed text-faint">
            Quatre-vingtieme centile des frequences des efforts de quinze a
            quarante-cinq minutes tenus a 93 % au moins de la vitesse critique du
            moment. Le haut de la distribution, et non la mediane : a la meme
            allure, ta frequence va du simple au double de l'ecart selon que le
            coeur a eu le temps de monter ou non. Les zones de la page en
            decoulent ; l'estimation sur tout l'historique reste affichee pour
            comparaison.
          </p>
        </div>
      </div>
    </section>
    """
  end

  defp garmin_text(nil), do: "—"
  defp garmin_text(floors), do: Enum.join(floors, " · ")

  defp hr_easy_share(%{zones: zones, derived: %{source: :measured} = derived}),
    do: Zones.easy_share(zones, derived.easy_below, derived.floors)

  defp hr_easy_share(_assigns), do: nil

  attr :signals, :list, required: true

  # Le silence est un resultat valable : aucun signal veut dire que rien ne
  # sort de l'ordinaire, pas que l'analyse a echoue. Le dire explicitement
  # evite qu'un panneau vide passe pour une panne.
  defp signals_panel(assigns) do
    ~H"""
    <section class="card">
      <.panel_head
        title="A regarder"
        note={if @signals == [], do: "rien a signaler", else: "#{length(@signals)} signal(aux)"}
      />

      <div
        :if={@signals != []}
        class="grid grid-cols-1 gap-2 px-4 pb-4 lg:grid-cols-2 2xl:grid-cols-3"
      >
        <article
          :for={signal <- @signals}
          class="tile row-hover border-l-[3px] px-4 py-3"
          style={"border-left-color: #{signal_color(signal.level)}"}
        >
          <div class="flex items-baseline justify-between gap-4">
            <span class="flex items-baseline gap-2">
              <span
                class="h-1.5 w-1.5 shrink-0 translate-y-[-2px] rounded-full"
                style={"background-color: #{signal_color(signal.level)}"}
              ></span>
              <span class="text-[13px] font-semibold text-text">{signal.title}</span>
            </span>
            <span
              :if={signal.value}
              class="display shrink-0 text-xl"
              style={"color: #{signal_color(signal.level)}"}
            >
              {signal.value}
            </span>
          </div>
          <p class="mt-1.5 text-[11px] leading-relaxed text-faint">{signal.detail}</p>
        </article>
      </div>

      <p :if={@signals == []} class="px-5 pb-5 text-[11px] text-faint">
        Charge, sommeil, variabilite cardiaque et repartition de l'intensite
        sont tous dans leurs bornes habituelles.
      </p>
    </section>
    """
  end

  defp signal_color(:alert), do: "var(--color-alert)"
  defp signal_color(:watch), do: "var(--color-fatigue)"
  defp signal_color(_info), do: "var(--color-dim)"

  attr :system, :map, required: true

  defp system_card(assigns) do
    ~H"""
    <article class="tile row-hover px-4 py-3.5">
      <div class="flex items-baseline justify-between">
        <span class="label">{@system.label}</span>
        <span class="flex items-center gap-1.5">
          <span
            class="h-1.5 w-1.5 rounded-full"
            style={"background-color: #{status_color(@system.status)}"}
          ></span>
          <span class="text-[10px] text-faint">{status_label(@system.status)}</span>
        </span>
      </div>
      <div class="display mt-2 text-[1.875rem] text-text">{@system.value}</div>
      <div class="mt-1.5 text-[11px] text-faint">{@system.detail}</div>
    </article>
    """
  end

  attr :title, :string, required: true
  attr :note, :string, default: nil
  attr :id, :string, required: true
  attr :points, :list, required: true
  attr :series_label, :string, required: true
  attr :unit, :string, default: ""
  attr :baseline, :any, default: nil
  attr :color, :string, default: "var(--color-signal)"

  defp wellness_panel(assigns) do
    ~H"""
    <section class="card">
      <.panel_head title={@title} note={@note} />
      <div class="px-5 pb-5">
        <.daily_chart
          id={@id}
          points={@points}
          series_label={@series_label}
          unit={@unit}
          baseline={@baseline}
          color={@color}
          class="w-full"
        />
      </div>
    </section>
    """
  end

  attr :current, :map, required: true
  attr :previous, :map, required: true
  attr :days, :any, required: true

  # La comparaison a la periode precedente de meme longueur. C'est ce qui
  # transforme une moyenne en information : 7 h 12 de sommeil ne dit rien,
  # « 7 h 12, soit vingt minutes de moins que le mois d'avant » si.
  defp comparison(assigns) do
    ~H"""
    <div class="mt-2 border-t border-line">
      <.panel_head
        title="Comparaison"
        note={"#{@days || "tout"} j contre la periode precedente"}
      />
      <dl class="grid grid-cols-2 gap-x-5 gap-y-4 px-5 pb-5 lg:grid-cols-4">
        <.delta
          label="sommeil"
          current={@current[:sleep_total_s]}
          previous={@previous[:sleep_total_s]}
          format={:duration}
        />
        <.delta
          label="variabilite cardiaque"
          current={@current[:hrv_overnight]}
          previous={@previous[:hrv_overnight]}
          unit=" ms"
        />
        <.delta
          label="FC au repos"
          current={@current[:resting_hr]}
          previous={@previous[:resting_hr]}
          unit=" bpm"
          lower_is_better
        />
        <.delta
          label="stress moyen"
          current={@current[:stress_avg]}
          previous={@previous[:stress_avg]}
          lower_is_better
        />
        <.delta
          label="score de sommeil"
          current={@current[:sleep_score]}
          previous={@previous[:sleep_score]}
        />
        <.delta
          label="reserve d'energie"
          current={@current[:body_battery_high]}
          previous={@previous[:body_battery_high]}
        />
        <.delta
          label="etat de forme"
          current={@current[:training_readiness]}
          previous={@previous[:training_readiness]}
        />
        <.delta label="pas par jour" current={@current[:steps]} previous={@previous[:steps]} />
      </dl>
    </div>
    """
  end

  attr :label, :string, required: true
  attr :current, :any, default: nil
  attr :previous, :any, default: nil
  attr :unit, :string, default: ""
  attr :format, :atom, default: :number
  attr :lower_is_better, :boolean, default: false

  defp delta(assigns) do
    change =
      if is_number(assigns.current) and is_number(assigns.previous),
        do: assigns.current - assigns.previous

    improving? =
      is_number(change) and
        ((assigns.lower_is_better and change < 0) or (not assigns.lower_is_better and change > 0))

    assigns = assign(assigns, change: change, improving?: improving?)

    ~H"""
    <div>
      <dt class="label">{@label}</dt>
      <dd class="display mt-1 text-2xl text-text">
        {measure(@current, @format, @unit)}
      </dd>
      <dd
        :if={is_number(@change)}
        class="num mt-1 text-[11px]"
        style={"color: #{if @improving?, do: "var(--color-form)", else: "var(--color-fatigue)"}"}
      >
        {signed_measure(@change, @format, @unit)}
      </dd>
      <dd :if={is_nil(@change)} class="mt-1 text-[11px] text-faint">pas de comparaison</dd>
    </div>
    """
  end

  attr :sync, :map, required: true

  defp sync_button(assigns) do
    ~H"""
    <button
      type="button"
      phx-click="sync"
      disabled={@sync.state == :running}
      class={[
        "flex items-center gap-2 rounded-full border px-3 py-1.5 transition-colors",
        "text-[11px] font-semibold",
        @sync.state == :running && "cursor-wait border-line text-faint",
        @sync.state == :failed && "border-alert/50 text-alert",
        @sync.state == :done && "border-form/50 text-form",
        @sync.state == :idle && "border-line text-dim hover:border-line-bright hover:text-text"
      ]}
      title="Recuperer les nouvelles seances depuis Garmin"
    >
      <span class={[
        "h-3 w-3 bg-current",
        if(@sync.state == :running, do: "hero-arrow-path animate-spin", else: "hero-arrow-down-tray")
      ]} />
      <span>Garmin</span>
      <span class="num normal-case tracking-normal opacity-70">{@sync.label}</span>
    </button>
    """
  end

  attr :current, :any, required: true

  defp period_picker(assigns) do
    assigns = assign(assigns, :periods, @periods)

    ~H"""
    <div class="segmented">
      <button
        :for={{label, days} <- @periods}
        type="button"
        phx-click="set_period"
        phx-value-days={days || "all"}
        class={[
          "segment",
          @current == days && "segment-active"
        ]}
      >
        {label}
      </button>
    </div>
    """
  end

  attr :current, :any, required: true
  attr :sports, :list, required: true

  defp sport_picker(assigns) do
    ~H"""
    <div class="segmented self-start">
      <button
        type="button"
        phx-click="set_sport"
        phx-value-sport="all"
        class={[
          "segment",
          is_nil(@current) && "segment-active"
        ]}
      >
        Tous
      </button>
      <button
        :for={{sport, count} <- @sports}
        type="button"
        phx-click="set_sport"
        phx-value-sport={sport}
        class={[
          "segment",
          @current == sport && "segment-active"
        ]}
      >
        {sport_label(sport)} <span class="num opacity-60">{count}</span>
      </button>
    </div>
    """
  end

  defp view_curve(assigns) do
    ~H"""
    <div class="board min-h-full">
      <div class="grid grid-cols-1 gap-3 xl:grid-cols-12">
        <section class="card xl:col-span-7">
          <.panel_head
            title="Courbe vitesse-duree"
            note={"fenetre #{Analytics.fit_window_days()} jours"}
          />
          <div class="px-5 pb-5">
            <.curve_chart efforts={@curve} cs={@cs} class="w-full" />
            <p class="mt-3 max-w-prose text-[11px] leading-relaxed text-faint">
              Chaque point est le meilleur effort tenu sur cette duree. Le trait est
              le modele de vitesse critique : plein ou il est valide, pointille au
              dela.
            </p>
          </div>
        </section>

        <section class="card xl:col-span-5">
          <.panel_head title="Progression de la vitesse critique" note="12 mois" />
          <div class="px-5 pb-5">
            <.progression_chart fits={@fits} class="w-full" />
            <p class="mt-3 max-w-prose text-[11px] leading-relaxed text-faint">
              La projection prolonge la pente des douze dernieres semaines, en
              l'amortissant : une progression ralentit a mesure qu'on retrouve son
              niveau. Les paliers sont normaux : la vitesse critique ne bouge que
              lorsqu'un effort record entre dans la fenetre glissante ou en sort.
            </p>
          </div>

          <.trend_panel goals={@goals} fits={@fits} />
        </section>
      </div>

      <.durability_panel :if={@durability} durability={@durability} />

      <div class="card">
        <.bests_panel bests={@bests} />
      </div>
    </div>
    """
  end

  attr :durability, :map, required: true

  # Ce que la courbe vitesse-duree ne montre pas : la meme courbe, mais apres
  # une heure de course. Le tableau donne, palier par palier, l'effort tardif
  # retenu et la seance qui l'a produit, pour qu'on puisse juger s'il etait
  # couru vite ou en footing.
  defp durability_panel(assigns) do
    ~H"""
    <section class="card">
      <.panel_head
        title="Resistance a la fatigue"
        note={"apres une heure · fenetre #{Analytics.fit_window_days()} jours"}
      />

      <div class="grid grid-cols-1 gap-4 px-5 pb-5 xl:grid-cols-12">
        <div class="xl:col-span-4">
          <div class={["text-lg font-semibold leading-tight", durability_class(@durability.verdict)]}>
            {elem(@durability.verdict, 1)}
          </div>
          <p class="mt-2 text-[11px] leading-relaxed text-faint">
            Meilleurs efforts commences apres la soixantieme minute, rapportes aux
            meilleurs efforts frais de meme duree. C'est la durabilite : ce qui
            reste disponible en fin de semi-marathon. Un effort tardif couru en
            footing ne dit que l'allure choisie — la mesure est alors un plancher,
            et la colonne « effort » le signale.
          </p>
          <p class="mt-2 text-[11px] text-faint">
            {count(@durability.runs, "sortie de plus d'une heure", "sorties de plus d'une heure")}
          </p>
        </div>

        <div :if={@durability.rows != []} class="overflow-x-auto xl:col-span-8">
          <table class="w-full num text-sm">
            <thead>
              <tr class="label border-b border-line text-left">
                <th class="px-2 py-2 font-medium">Palier</th>
                <th class="px-2 py-2 text-right font-medium">Frais</th>
                <th class="px-2 py-2 text-right font-medium">Apres 1 h</th>
                <th class="px-2 py-2 font-medium">Tenu</th>
                <th class="px-2 py-2 font-medium">Effort</th>
                <th class="px-2 py-2 font-medium">Seance</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={row <- @durability.rows} class="row-hover border-b border-line/40">
                <td class="px-2 py-2 text-text">{Pace.format_duration(row.duration_s)}</td>
                <td class="px-2 py-2 text-right text-dim">{Pace.format(row.fresh_speed_ms)}/km</td>
                <td class="px-2 py-2 text-right text-text">{Pace.format(row.late_speed_ms)}/km</td>
                <td class="px-2 py-2">
                  <div class="flex items-center gap-2">
                    <.hbar
                      percent={row.ratio * 100}
                      color={ratio_color(row.ratio)}
                      class="h-1.5 w-20"
                    />
                    <span class="font-semibold" style={"color: #{ratio_color(row.ratio)}"}>
                      {round(row.ratio * 100)} %
                    </span>
                  </div>
                </td>
                <td class="px-2 py-2 text-[11px] text-faint">
                  {sustained_text(row.sustained)}
                  <span :if={row.avg_hr}>· {row.avg_hr} bpm</span>
                </td>
                <td class="px-2 py-2 text-[11px]">
                  <.link navigate={~p"/seance/#{row.activity.id}"} class="text-dim hover:text-signal">
                    {format_date(row.activity.local_date)} · {div(row.start_s, 60)}e min
                  </.link>
                </td>
              </tr>
            </tbody>
          </table>
        </div>
      </div>
    </section>
    """
  end

  defp durability_class({:holds, _}), do: "text-form"
  defp durability_class({:erodes, _}), do: "text-fatigue"
  defp durability_class({:drops, _}), do: "text-alert"
  defp durability_class(_verdict), do: "text-dim"

  defp ratio_color(ratio) when ratio >= 0.95, do: "var(--color-form)"
  defp ratio_color(ratio) when ratio >= 0.90, do: "var(--color-fatigue)"
  defp ratio_color(_ratio), do: "var(--color-alert)"

  defp sustained_text(true), do: "soutenu"
  defp sustained_text(false), do: "endurance"
  defp sustained_text(nil), do: "—"

  defp view_predictions(assigns) do
    ~H"""
    <div class="board min-h-full">
      <div class="grid grid-cols-1 gap-3 xl:grid-cols-12">
        <section class="card card-signal xl:col-span-4">
          <.model_panel fit={@fit} paces={@paces} />
        </section>
        <section class="card xl:col-span-5">
          <.predictions_panel fit={@fit} />
        </section>
        <section class="card xl:col-span-3">
          <.goals_panel goals={@goals} />
        </section>
      </div>

      <.races_panel races={@races} />
      <.calibration_panel calibration={@calibration} />
    </div>
    """
  end

  # -- courses ----------------------------------------------------------------

  attr :races, :list, required: true

  # Les courses marquees, chacune face a ce que le moteur en attendait la
  # veille et avec la lecture de sa gestion d'allure. Meme convention d'ecart
  # que la calibration juste en dessous.
  defp races_panel(assigns) do
    ~H"""
    <section class="card">
      <.panel_head title="Courses" note={races_note(@races)} />

      <p :if={@races == []} class="max-w-prose px-5 pb-5 text-[11px] leading-relaxed text-faint">
        Aucune course pour l'instant. Une seance se marque comme course depuis
        sa page, ou dans Garmin Connect avant l'import ; elle est alors
        confrontee au temps predit la veille et sa gestion d'allure est lue
        kilometre par kilometre.
      </p>

      <div :if={@races != []} class="overflow-x-auto px-4 pb-4">
        <table class="w-full num text-sm">
          <thead>
            <tr class="label border-b border-line text-left">
              <th class="px-2 py-2 font-medium">Date</th>
              <th class="px-2 py-2 font-medium">Course</th>
              <th class="px-2 py-2 text-right font-medium">Temps</th>
              <th class="px-2 py-2 text-right font-medium">Predit</th>
              <th class="px-2 py-2 text-right font-medium">Ecart</th>
              <th class="px-2 py-2 text-right font-medium">Split</th>
              <th class="px-2 py-2 font-medium">Allure</th>
            </tr>
          </thead>
          <tbody>
            <tr :for={race <- @races} class="row-hover border-b border-line/40">
              <td class="px-2 py-2 text-faint">{format_date(race.date)}</td>
              <td class="px-2 py-2">
                <.link navigate={~p"/seance/#{race.activity_id}"} class="text-text hover:text-signal">
                  {if race.distance_m, do: distance_label(race.distance_m), else: race.name}
                </.link>
                <span :if={race.record?} class="ml-1 text-[10px] font-semibold text-form">record</span>
              </td>
              <td class="px-2 py-2 text-right text-text">{Pace.format_duration(race.time_s)}</td>
              <td class="px-2 py-2 text-right text-dim">
                {Pace.format_duration(race.predicted_s)}
              </td>
              <td
                class="px-2 py-2 text-right font-semibold"
                style={"color: #{if race.prediction_gap, do: error_color(race.prediction_gap), else: "var(--color-faint)"}"}
              >
                {if race.prediction_gap, do: format_error(race.prediction_gap), else: "—"}
              </td>
              <td class="px-2 py-2 text-right text-dim">
                {split_text(race.pacing)}
              </td>
              <td class="px-2 py-2 text-[11px] text-faint">{elem(race.verdict, 1)}</td>
            </tr>
          </tbody>
        </table>
      </div>
    </section>
    """
  end

  defp races_note([]), do: nil
  defp races_note(races), do: count(length(races), "course")

  defp split_text(%{split: split}) when is_number(split) and split >= 0,
    do: "+#{Float.round(split * 100, 1)} %"

  defp split_text(%{split: split}) when is_number(split), do: "#{Float.round(split * 100, 1)} %"
  defp split_text(_pacing), do: "—"

  # -- calibration ------------------------------------------------------------

  attr :calibration, :list, required: true

  # La confrontation la plus directe du moteur : sa prediction d'alors contre le
  # temps reellement couru, chaque fois qu'un record est tombe. Le tableau se
  # lit du plus recent au plus ancien ; l'ecart est colore pour reperer d'un
  # coup d'oeil ou le modele derape.
  defp calibration_panel(assigns) do
    ~H"""
    <section class="card">
      <.panel_head title="Calibration du moteur" note={calibration_note(@calibration)} />

      <p :if={@calibration == []} class="px-5 pb-5 text-[11px] leading-relaxed text-faint">
        Aucun record anterieur a un ajustement du modele pour l'instant : le
        back-test s'etoffe a mesure que de nouveaux records tombent.
      </p>

      <div :if={@calibration != []} class="overflow-x-auto px-4 pb-4">
        <table class="w-full num text-sm">
          <thead>
            <tr class="label border-b border-line text-left">
              <th class="px-2 py-2 font-medium">Date</th>
              <th class="px-2 py-2 font-medium">Distance</th>
              <th class="px-2 py-2 text-right font-medium">Predit</th>
              <th class="px-2 py-2 text-right font-medium">Couru</th>
              <th class="px-2 py-2 text-right font-medium">Ecart</th>
            </tr>
          </thead>
          <tbody>
            <tr :for={point <- @calibration} class="row-hover border-b border-line/40">
              <td class="px-2 py-2 text-faint">{format_date(point.date)}</td>
              <td class="px-2 py-2">
                <.link navigate={~p"/seance/#{point.activity_id}"} class="text-text hover:text-signal">
                  {distance_label(point.distance_m)}
                </.link>
              </td>
              <td class="px-2 py-2 text-right text-dim">
                {Pace.format_duration(round(point.predicted_s))}
              </td>
              <td class="px-2 py-2 text-right text-text">
                {Pace.format_duration(round(point.actual_s))}
              </td>
              <td
                class="px-2 py-2 text-right font-semibold"
                style={"color: #{error_color(point.error)}"}
              >
                {format_error(point.error)}
              </td>
            </tr>
          </tbody>
        </table>

        <p class="mt-3 px-2 text-[10px] leading-relaxed text-faint">
          Ecart positif : le moteur te voyait plus lent que ta course — il te
          sous-estimait. Chaque prediction est celle du modele ajuste la veille,
          avant que la performance n'entre dans sa fenetre.
        </p>
      </div>
    </section>
    """
  end

  defp calibration_note([]), do: nil

  defp calibration_note(points) do
    median = points |> Enum.map(&abs(&1.error)) |> median()
    count(length(points), "record") <> " · ecart median #{Float.round(median * 100, 1)} %"
  end

  defp median([]), do: 0.0

  defp median(values) do
    sorted = Enum.sort(values)
    count = length(sorted)
    middle = div(count, 2)

    if rem(count, 2) == 1 do
      Enum.at(sorted, middle)
    else
      (Enum.at(sorted, middle - 1) + Enum.at(sorted, middle)) / 2
    end
  end

  defp distance_label(meters) do
    case round(meters) do
      1500 -> "1500 m"
      3000 -> "3000 m"
      5000 -> "5 km"
      10_000 -> "10 km"
      21_098 -> "Semi"
      42_195 -> "Marathon"
      other -> "#{Float.round(other / 1000, 1)} km"
    end
  end

  defp error_color(error) when abs(error) <= 0.03, do: "var(--color-form)"
  defp error_color(error) when abs(error) <= 0.07, do: "var(--color-fatigue)"
  defp error_color(_error), do: "var(--color-alert)"

  defp format_error(error) do
    pct = Float.round(error * 100, 1)
    if pct > 0, do: "+#{pct} %", else: "#{pct} %"
  end

  # -- carte des parcours -----------------------------------------------------

  # Toutes les sorties superposees : la ou l'athlete passe souvent, les traces
  # s'additionnent et ressortent. Leaflet dessine dans son propre arbre DOM,
  # d'ou l'`id` stable et `phx-update="ignore"` — laisser LiveView reconcilier
  # ce noeud detruirait la carte a chaque rendu.
  defp view_map(assigns) do
    ~H"""
    <div class="board min-h-full">
      <section class="card">
        <.panel_head title="Carte des parcours" note={route_note(@routes)} />
        <div class="px-5 pb-5">
          <div
            :if={@routes != []}
            id="route-map"
            phx-hook="RouteMap"
            phx-update="ignore"
            data-routes={Jason.encode!(@routes)}
            class="h-[32rem] w-full overflow-hidden rounded-xl"
          >
          </div>
          <p :if={@routes == []} class="py-10 text-center text-xs text-faint">
            Aucun parcours GPS a afficher sur ce sport.
          </p>
        </div>
      </section>
    </div>
    """
  end

  defp route_note([]), do: nil
  defp route_note(routes), do: count(length(routes), "sortie tracee", "sorties tracees")

  # -- dynamiques de course ---------------------------------------------------

  # La page seance montre les dynamiques a l'unite ; ici on suit leur derive sur
  # la periode. Une cadence qui s'effondre ou une oscillation qui monte en fin
  # de bloc trahissent la fatigue avant que l'allure ne bouge.
  defp view_gait(assigns) do
    assigns = assign(assigns, :metrics, gait_metrics(assigns.dynamics))

    ~H"""
    <div class="board min-h-full">
      <section :if={@metrics == []} class="card">
        <.panel_head title="Dynamiques de course" note="foulee" />
        <p class="px-5 pb-5 text-[11px] leading-relaxed text-faint">
          Aucune dynamique de course sur la periode. Ces mesures demandent un
          capteur compatible — ceinture HRM-Pro ou capteur de foulee ; sans lui,
          la montre ne les enregistre pas.
        </p>
      </section>

      <div :if={@metrics != []} class="grid grid-cols-1 gap-3 sm:grid-cols-2 xl:grid-cols-3">
        <.gait_card :for={metric <- @metrics} metric={metric} />
      </div>
    </div>
    """
  end

  attr :metric, :map, required: true

  defp gait_card(assigns) do
    ~H"""
    <div class="card px-5 py-4">
      <div class="label">{@metric.label}</div>
      <div class="display mt-2 text-[2.25rem] text-text">
        {fmt_metric(@metric.latest, @metric.decimals)}<span class="ml-1 text-sm font-medium text-faint">{@metric.unit}</span>
      </div>
      <div class="mt-1 text-xs text-faint">
        mediane {fmt_metric(@metric.median, @metric.decimals)} {@metric.unit} · derniere seance mesuree
      </div>
      <.sparkline values={@metric.values} class="mt-3 h-10 w-full" />
    </div>
    """
  end

  # La cadence est enregistree en pas d'un seul pied : on la double pour
  # l'afficher comme sur la page seance. L'oscillation passe en centimetres.
  defp gait_metrics(series) do
    [
      %{key: :cadence, label: "Cadence", unit: "pas/min", decimals: 0, scale: 2.0},
      %{key: :step, label: "Longueur de foulee", unit: "mm", decimals: 0, scale: 1.0},
      %{key: :stance, label: "Temps de contact", unit: "ms", decimals: 0, scale: 1.0},
      %{key: :oscillation, label: "Oscillation verticale", unit: "cm", decimals: 1, scale: 0.1},
      %{key: :ratio, label: "Ratio vertical", unit: "%", decimals: 1, scale: 1.0}
    ]
    |> Enum.flat_map(fn spec ->
      values = Enum.map(series, &scaled(Map.get(&1, spec.key), spec.scale))

      case Enum.reject(values, &is_nil/1) do
        [] ->
          []

        present ->
          [
            Map.merge(spec, %{values: values, latest: List.last(present), median: median(present)})
          ]
      end
    end)
  end

  defp scaled(nil, _scale), do: nil
  defp scaled(value, scale), do: value * scale

  defp fmt_metric(value, 0), do: value |> round() |> Integer.to_string()
  defp fmt_metric(value, decimals), do: value |> Float.round(decimals) |> to_string()

  defp view_title(:home), do: "Vue d'ensemble"
  defp view_title(:form), do: "Forme"
  defp view_title(:sessions), do: "Seances"
  defp view_title(:curve), do: "Courbe vitesse-duree"
  defp view_title(:body), do: "Corps"
  defp view_title(:gait), do: "Dynamiques de course"
  defp view_title(:map), do: "Carte des parcours"
  defp view_title(:compare), do: "Comparaison"
  defp view_title(:predictions), do: "Predictions"

  # -- bandeau de forme -------------------------------------------------------

  attr :form, :any, required: true
  attr :days, :list, required: true

  defp form_row(assigns) do
    {state, verdict} = Load.interpret(assigns.form && assigns.form.tsb)
    recent = Enum.take(assigns.days, -42)
    trend = fn key -> Enum.map(recent, &Map.get(&1, key)) end

    assigns = assign(assigns, state: state, verdict: verdict, trend: trend)

    ~H"""
    <div class="grid grid-cols-2 gap-3 md:grid-cols-4">
      <.stat
        label="charge chronique"
        value={number(@form && @form.ctl, 1)}
        note={"condition · #{Load.ctl_days()} jours"}
        tone="signal"
        trend={@trend.(:ctl)}
        signal
      />
      <.stat
        label="charge aigue"
        value={number(@form && @form.atl, 1)}
        note={"fatigue · #{Load.atl_days()} jours"}
        tone="fatigue"
        trend={@trend.(:atl)}
      />
      <.stat
        label="forme"
        value={signed(@form && @form.tsb, 1)}
        note={@verdict}
        tone={if @state in [:overreaching], do: "alert", else: "form"}
        trend={@trend.(:tsb)}
      />
      <.stat
        label="montee en charge"
        value={signed(@form && @form.ramp_rate, 1)}
        note="variation hebdomadaire"
        tone={ramp_tone(@form && @form.ramp_rate)}
        trend={@trend.(:ramp_rate)}
      />
    </div>
    """
  end

  attr :days, :list, required: true
  attr :since, Date, required: true
  attr :until, Date, required: true
  attr :selection, :any, default: nil

  defp load_row(assigns) do
    ~H"""
    <section class="card">
      <.panel_head title="Charge et forme" note={range_note(@since, @until, @selection)} />
      <div class="px-5 pb-5">
        <%!-- Le glisser sur cette zone definit une plage de dates. Le hook ne
              fait que suivre le pointeur et convertir en dates ; tout le
              redessin reste cote serveur. --%>
        <div
          id="load-brush"
          phx-hook="Brush"
          data-from={Date.to_iso8601(@since)}
          data-to={Date.to_iso8601(@until)}
          class="relative cursor-crosshair select-none touch-none"
        >
          <div
            data-brush-overlay
            class="pointer-events-none absolute inset-y-0 hidden bg-signal/20 ring-1 ring-signal/50"
          >
          </div>
          <.load_chart days={@days} class="w-full" />
          <.form_strip days={@days} class="mt-1 w-full" />
        </div>

        <div class="mt-3 flex flex-wrap items-center gap-x-5 gap-y-1">
          <button
            :if={@selection}
            type="button"
            phx-click="clear_selection"
            class="chip chip-signal cursor-pointer"
          >
            zone selectionnee — effacer
          </button>
          <span :if={is_nil(@selection)} class="text-[10px] text-faint">
            glisser sur le graphique pour isoler une periode
          </span>
          <.legend color="var(--color-signal)" label="charge chronique" />
          <.legend color="var(--color-fatigue)" label="charge aigue" />
          <.legend color="var(--color-dim)" label="charge du jour" faded />
          <.legend color="var(--color-form)" label="forme positive" />
          <.legend color="var(--color-alert)" label="forme negative" />
        </div>
      </div>
    </section>
    """
  end

  # -- panneaux ---------------------------------------------------------------

  attr :fit, :any, required: true
  attr :paces, :any, default: nil

  defp model_panel(assigns) do
    assigns =
      assign(assigns, :pace_colors, [
        "var(--color-form)",
        "var(--color-accent)",
        "var(--color-signal)",
        "var(--color-fatigue)",
        "var(--color-alert)"
      ])

    ~H"""
    <.panel_head title="Modele" note={@fit && format_date(@fit.fitted_on)} />

    <div :if={@fit && @fit.cs_ms} class="px-5 pb-5">
      <div class="flex items-baseline gap-2">
        <span class="display text-[3.5rem] text-signal">{Pace.format(@fit.cs_ms)}</span>
        <span class="text-sm font-medium text-dim">/ km</span>
      </div>
      <div class="label mt-1">vitesse critique · {number(@fit.cs_ms, 3)} m/s</div>

      <dl class="mt-5 grid grid-cols-2 gap-x-4 gap-y-3">
        <.metric label="reserve D'" value={"#{number(@fit.d_prime_m, 0)} m"} />
        <.metric label="VDOT" value={number(@fit.vdot, 1)} />
        <.metric label="exposant d'endurance" value={number(@fit.endurance_exponent, 3)}>
          <span class={["chip ml-1", @fit.exponent_source == "personal" && "chip-signal"]}>
            {if @fit.exponent_source == "personal", do: "personnel", else: "litterature"}
          </span>
        </.metric>
        <.metric label="qualite de l'ajustement" value={"R2 #{number(@fit.r2, 3)}"} />
      </dl>

      <div :if={@paces} class="mt-5 border-t border-line pt-4">
        <div class="label mb-3">allures d'entrainement</div>
        <div class="grid grid-cols-1 gap-y-3">
          <div :for={{{zone, label}, i} <- Enum.with_index(pace_zones())}>
            <div class="flex items-baseline justify-between">
              <span class="text-xs font-medium text-dim">{label}</span>
              <span class="num text-sm font-semibold text-text">
                {Pace.format(@paces[zone])}
                <span class="text-[11px] font-normal text-faint">/km</span>
              </span>
            </div>
            <.hbar
              percent={pace_share(@paces, zone)}
              color={Enum.at(@pace_colors, i)}
              i={i}
              class="mt-1.5 h-2"
            />
          </div>
        </div>
      </div>
    </div>

    <p :if={is_nil(@fit) || is_nil(@fit.cs_ms)} class="px-5 pb-5 text-xs text-faint">
      Pas encore assez d'efforts records entre deux et vingt minutes pour ajuster
      le modele.
    </p>
    """
  end

  attr :fit, :any, required: true

  defp predictions_panel(assigns) do
    ~H"""
    <.panel_head
      title="Predictions"
      note={@fit && @fit.exponent_source == "literature" && "exposant moyen"}
    />

    <div
      :if={@fit && map_size(@fit.predictions) > 0}
      class="grid grid-cols-2 gap-2 px-4 pb-4"
    >
      <article
        :for={{{distance, time}, i} <- Enum.with_index(sorted_predictions(@fit))}
        class="tile rise px-4 py-3.5"
        style={"--i: #{i + 1}"}
      >
        <div class="flex items-baseline justify-between">
          <span class="label">{Pace.distance_label(distance)}</span>
          <span class="num text-[11px] text-dim">{Pace.format(distance / time)} /km</span>
        </div>
        <div class="display mt-2 text-[2.25rem] text-text">{Pace.format_duration(time)}</div>
        <.hbar
          percent={race_share(@fit, distance / time)}
          color={if i == 0, do: "var(--color-signal)", else: "var(--color-accent)"}
          i={i}
          class="mt-3 h-1.5"
        />
      </article>
    </div>

    <p :if={is_nil(@fit) || map_size(@fit.predictions) == 0} class="px-5 pb-5 text-xs text-faint">
      Aucune prediction disponible.
    </p>
    """
  end

  attr :goals, :list, required: true

  defp goals_panel(assigns) do
    ~H"""
    <.panel_head title="Objectifs projetes" note="prochain palier rond" />

    <ul :if={@goals != []} class="divide-y divide-line">
      <li :for={goal <- @goals} class="row-hover flex items-baseline justify-between px-5 py-2.5">
        <span class="text-xs text-dim">
          {Pace.distance_label(goal.distance_m)}
          <span class="text-faint">sous</span>
          <span class="num text-text">{Pace.format_duration(goal.goal_time_s)}</span>
        </span>
        <.goal_outcome result={goal.result} />
      </li>
    </ul>

    <p :if={@goals == []} class="px-5 pb-5 text-xs text-faint">
      Les objectifs apparaissent des que les modeles sont ajustes.
    </p>
    """
  end

  attr :result, :any, required: true

  defp goal_outcome(%{result: {:ok, %{status: :already_reached}}} = assigns) do
    ~H"""
    <span class="chip chip-signal">atteint</span>
    """
  end

  defp goal_outcome(%{result: {:ok, projection}} = assigns) do
    assigns = assign(assigns, :projection, projection)

    ~H"""
    <span class="flex items-baseline gap-2">
      <span class="num text-xs text-text">{format_date(@projection.date)}</span>
      <span class="num text-[10px] text-faint">{@projection.days} j</span>
    </span>
    """
  end

  defp goal_outcome(%{result: {:error, reason}} = assigns) do
    assigns = assign(assigns, :reason, reason)

    ~H"""
    <span class="text-[10px] text-faint">{short_error(@reason)}</span>
    """
  end

  attr :goals, :list, required: true
  attr :fits, :list, required: true

  @doc false
  defp trend_panel(assigns) do
    # Les projections partagent toutes la meme tendance : le gain d'allure et la
    # fiabilite sont donc les memes sur chaque ligne, et n'ont a etre lus qu'une
    # fois. On prend donc la premiere projection aboutie.
    projection =
      assigns.goals
      |> Enum.find_value(fn
        %{result: {:ok, %{weekly_pace_gain_s: gain}} = result} when is_number(gain) -> result
        _other -> nil
      end)
      |> case do
        {:ok, projection} -> projection
        _other -> nil
      end

    assigns = assign(assigns, :projection, projection)

    ~H"""
    <div class="border-t border-line">
      <.panel_head title="Tendance" note="12 dernieres semaines" />

      <dl :if={@projection} class="grid grid-cols-2 gap-x-4 gap-y-4 px-5 pb-5">
        <.metric
          label="gain d'allure cette semaine"
          value={"#{signed(@projection.weekly_pace_gain_s, 1)} s/km"}
        />
        <.metric label="fiabilite" value={confidence_label(@projection.confidence)} />
        <.metric label="qualite de la tendance" value={"R2 #{number(@projection.r2, 3)}"} />
        <.metric label="points ajustes" value={number(@projection.sample_count, 0)} />
      </dl>

      <p :if={is_nil(@projection)} class="px-5 pb-5 text-xs text-faint">
        {Analytics.explain_error(:not_enough_history)}
      </p>
    </div>
    """
  end

  # Longueur de barre d'une allure : la plus lente des allures d'entrainement
  # sert de plancher, pour que l'ecart entre zones se voie au lieu d'etre
  # ecrase contre la droite.
  defp pace_share(paces, zone) do
    speeds = pace_zones() |> Enum.map(fn {z, _label} -> paces[z] end) |> Enum.filter(&is_number/1)

    case {paces[zone], speeds} do
      {speed, [_ | _]} when is_number(speed) ->
        {lo, hi} = Enum.min_max(speeds)
        if hi > lo, do: 30 + (speed - lo) / (hi - lo) * 70, else: 100

      _missing ->
        0
    end
  end

  # Meme lecture pour les predictions : la vitesse tenue, du marathon au
  # 1 500 m.
  defp race_share(fit, speed) do
    speeds = fit |> sorted_predictions() |> Enum.map(fn {d, t} -> d / t end)
    {lo, hi} = Enum.min_max(speeds)
    if hi > lo, do: 25 + (speed - lo) / (hi - lo) * 75, else: 100
  end

  defp confidence_label(:high), do: "fiable"
  defp confidence_label(:medium), do: "indicative"
  defp confidence_label(_other), do: "fragile"

  attr :bests, :list, required: true

  defp bests_panel(assigns) do
    ~H"""
    <.panel_head title="Records" note="toutes periodes" />

    <div
      :if={@bests != []}
      class="grid grid-cols-2 gap-2 px-4 pb-4 sm:grid-cols-3 lg:grid-cols-5 2xl:grid-cols-8"
    >
      <article :for={best <- @bests} class="tile row-hover px-4 py-3">
        <div class="label">{Pace.distance_label(best.distance_m)}</div>
        <div class="display mt-1.5 text-[1.75rem] text-text">
          {Pace.format_duration(best.duration_s)}
        </div>
        <div class="num mt-0.5 text-[11px] text-faint">
          {Pace.format(best.speed_ms)} /km
          <span :if={best.avg_hr} class="text-dim">· {best.avg_hr} bpm</span>
        </div>
        <div class="num mt-1.5 text-[10px] text-faint">
          {format_date(DateTime.to_date(best.started_at))}
        </div>
      </article>
    </div>

    <p :if={@bests == []} class="px-5 pb-5 text-xs text-faint">Aucun record enregistre.</p>
    """
  end

  attr :activities, :list, required: true
  attr :title, :string, default: "Seances"

  defp recent_panel(assigns) do
    ~H"""
    <.panel_head title={@title} note={"#{length(@activities)} affichees"} />

    <table class="w-full">
      <thead>
        <tr class="border-b border-line">
          <th class="label py-1.5 pl-5 text-left font-medium">date</th>
          <th class="label py-1.5 text-left font-medium">seance</th>
          <th class="label py-1.5 text-right font-medium">dist.</th>
          <th class="label py-1.5 text-right font-medium">allure</th>
          <th class="label py-1.5 text-right font-medium">FC</th>
          <th class="label py-1.5 text-right font-medium">charge</th>
          <th class="label py-1.5 pr-5 text-right font-medium">derive</th>
        </tr>
      </thead>
      <tbody class="divide-y divide-line">
        <tr
          :for={activity <- @activities}
          class="row-hover cursor-pointer"
          phx-click={JS.navigate(~p"/seance/#{activity.id}")}
        >
          <td class="num py-2 pl-5 text-[11px] text-faint">
            {format_date(activity.local_date)}
          </td>
          <td class="max-w-[12rem] truncate py-2 text-xs text-dim">{activity.name || "—"}</td>
          <td class="num py-2 text-right text-xs text-text">
            {number((activity.distance_m || 0) / 1000, 1)}
          </td>
          <td class="num py-2 text-right text-xs text-text">
            {Pace.format(activity.avg_speed_ms)}
          </td>
          <td class="num py-2 text-right text-xs text-dim">{activity.avg_hr || "—"}</td>
          <td class="num py-2 text-right text-xs text-signal">{number(activity.load, 0)}</td>
          <td class="num py-2 pr-5 text-right text-xs" style={decoupling_style(activity.decoupling)}>
            {decoupling_label(activity.decoupling)}
          </td>
        </tr>
      </tbody>
    </table>
    """
  end

  # -- briques --------------------------------------------------------------

  attr :title, :string, required: true
  attr :note, :any, default: nil

  defp panel_head(assigns) do
    ~H"""
    <div class="flex items-baseline justify-between gap-4 px-5 pb-3 pt-4">
      <h2 class="text-sm font-semibold text-text">{@title}</h2>
      <span :if={@note} class="text-[11px] font-medium text-faint">{@note}</span>
    </div>
    """
  end

  attr :label, :string, required: true
  attr :value, :string, required: true
  attr :note, :string, default: nil
  attr :tone, :string, default: "text"
  attr :signal, :boolean, default: false
  attr :trend, :list, default: nil, doc: "valeurs recentes, tracees en sparkline"

  defp stat(assigns) do
    ~H"""
    <div class={["card px-5 py-4", @signal && "card-signal"]}>
      <div class="flex items-center gap-2">
        <span class={["h-2 w-2 rounded-full", tone_dot(@tone)]}></span>
        <span class="label">{@label}</span>
      </div>
      <div class={["display mt-2.5 text-[2.75rem]", tone_class(@tone)]}>{@value}</div>
      <div :if={@note} class="mt-1.5 text-xs text-faint">{@note}</div>
      <.sparkline
        :if={@trend}
        values={@trend}
        color={tone_color(@tone)}
        zero={@tone in ["form", "alert"]}
        class="mt-3 h-8 w-full"
      />
    </div>
    """
  end

  attr :label, :string, required: true
  attr :value, :string, required: true
  slot :inner_block

  defp metric(assigns) do
    ~H"""
    <div>
      <dt class="label">{@label}</dt>
      <dd class="num mt-0.5 flex items-baseline text-sm text-text">
        {@value}{render_slot(@inner_block)}
      </dd>
    </div>
    """
  end

  attr :label, :string, required: true
  attr :week, :map, required: true
  attr :muted, :boolean, default: false

  defp week_stat(assigns) do
    ~H"""
    <div class="text-right">
      <div class="label">{@label}</div>
      <div class={["num text-sm font-semibold", if(@muted, do: "text-faint", else: "text-text")]}>
        {number(@week.distance_m / 1000, 1)} km <span class="text-faint">·</span>
        {Pace.format_duration(@week.moving_time_s)}
      </div>
    </div>
    """
  end

  attr :color, :string, required: true
  attr :label, :string, required: true
  attr :faded, :boolean, default: false

  defp legend(assigns) do
    ~H"""
    <span class="flex items-center gap-1.5">
      <span
        class="h-1 w-4 rounded-full"
        style={"background-color: #{@color}; opacity: #{if @faded, do: "0.25", else: "1"}"}
      ></span>
      <span class="text-[10px] text-faint">{@label}</span>
    </span>
    """
  end

  # `Analytics.dashboard/2` ne sait que remonter depuis aujourd'hui. Une zone
  # qui se termine avant aujourd'hui doit donc etre recoupee ici, sinon le
  # graphe deborderait a droite de ce qui a ete selectionne.
  @months_short ~w(janv. fevr. mars avr. mai juin juil. aout sept. oct. nov. dec.)

  defp range_note(since, until, nil), do: count(Date.diff(until, since), "jour")

  defp range_note(since, until, _selection) do
    "#{short_date(since)} → #{short_date(until)}"
  end

  defp short_date(date), do: "#{date.day} #{Enum.at(@months_short, date.month - 1)} #{date.year}"

  defp clamp_days(days, since, until) do
    Enum.filter(
      days,
      &(Date.compare(&1.date, since) != :lt and Date.compare(&1.date, until) != :gt)
    )
  end

  # -- extraction des mesures --------------------------------------------------

  # Les jours non mesures sont ecartes plutot que ramenes a zero : une nuit
  # sans la montre doit laisser un trou dans la courbe, pas une chute.
  defp wellness_points(days, field, transform \\ & &1) do
    days
    |> Enum.map(&{&1.date, Map.get(&1, field)})
    |> Enum.reject(fn {_date, value} -> is_nil(value) end)
    |> Enum.map(fn {date, value} -> {date, transform.(value)} end)
  end

  # La fourchette normale du jour le plus recent sert de reference a toute la
  # periode. Elle derive lentement, et afficher une bande par jour rendrait le
  # graphe illisible pour un gain nul.
  defp baseline(nil, _low_field, _high_field), do: nil

  defp baseline(day, low_field, high_field) do
    case {Map.get(day, low_field), Map.get(day, high_field)} do
      {low, high} when is_number(low) and is_number(high) -> {low, high}
      _missing -> nil
    end
  end

  defp measure(nil, _format, _unit), do: "—"
  defp measure(value, :km, _unit), do: number(value / 1000, 1) <> " km"
  defp measure(value, :count, _unit), do: number(value, 0)
  # Heures et minutes, et non `h:mm:ss` : les secondes d'une moyenne de
  # sommeil sur six mois n'apportent rien et encombrent la lecture.
  defp measure(value, :duration, _unit) do
    total = round(value)

    "#{div(total, 3600)} h #{total |> rem(3600) |> div(60) |> to_string() |> String.pad_leading(2, "0")}"
  end

  defp measure(value, _format, unit), do: number(value, 1) <> unit

  defp signed_measure(value, :duration, _unit) do
    total = abs(round(value))
    sign = if value >= 0, do: "+", else: "−"
    "#{sign}#{div(total, 60)} min"
  end

  defp signed_measure(value, :km, _unit), do: signed(value / 1000, 1) <> " km"
  defp signed_measure(value, :count, _unit), do: signed(value, 0)
  defp signed_measure(value, _format, unit), do: signed(value, 1) <> unit

  @sport_labels %{
    "run" => "Course",
    "ride" => "Velo",
    "swim" => "Natation",
    "walk" => "Marche",
    "hike" => "Rando",
    "strength" => "Renfo",
    "unknown" => "Autre"
  }

  defp sport_label(sport), do: Map.get(@sport_labels, sport, sport)

  # -- mise en forme ----------------------------------------------------------

  defp tone_class("signal"), do: "text-signal"
  defp tone_class("fatigue"), do: "text-fatigue"
  defp tone_class("form"), do: "text-form"
  defp tone_class("alert"), do: "text-alert"
  defp tone_class(_tone), do: "text-text"

  defp tone_color("signal"), do: "var(--color-signal)"
  defp tone_color("fatigue"), do: "var(--color-fatigue)"
  defp tone_color("form"), do: "var(--color-form)"
  defp tone_color("alert"), do: "var(--color-alert)"
  defp tone_color(_tone), do: "var(--color-dim)"

  defp tone_dot("signal"), do: "bg-signal"
  defp tone_dot("fatigue"), do: "bg-fatigue"
  defp tone_dot("form"), do: "bg-form"
  defp tone_dot("alert"), do: "bg-alert"
  defp tone_dot(_tone), do: "bg-faint"

  # Une montee en charge au dela de cinq points par semaine est le seuil au dela
  # duquel la litterature sur la blessure devient nettement moins amicale.
  defp ramp_tone(rate) when is_number(rate) and rate > 5, do: "alert"
  defp ramp_tone(rate) when is_number(rate) and rate > 0, do: "form"
  defp ramp_tone(_rate), do: "text"

  defp number(nil, _precision), do: "—"

  defp number(value, 0) when is_number(value), do: value |> round() |> Integer.to_string()

  defp number(value, precision) when is_number(value) do
    value
    |> :erlang.float()
    |> Float.round(precision)
    |> :erlang.float_to_binary(decimals: precision)
  end

  defp signed(nil, _precision), do: "—"

  defp signed(value, precision) when is_number(value) do
    if value >= 0, do: "+" <> number(value, precision), else: number(value, precision)
  end

  defp month_short(month), do: Enum.at(@months, month - 1)

  defp format_date(nil), do: "—"

  defp format_date(%Date{} = date) do
    "#{date.day} #{Enum.at(@months, date.month - 1)}"
  end

  defp sorted_predictions(%{predictions: predictions}) do
    predictions
    |> Enum.map(fn {distance, time} -> {String.to_integer(distance) * 1.0, time} end)
    |> Enum.sort_by(&elem(&1, 0))
  end

  defp pace_zones do
    [
      {:easy, "facile"},
      {:marathon, "marathon"},
      {:threshold, "seuil"},
      {:interval, "intervalle"},
      {:repetition, "repetition"}
    ]
  end

  defp decoupling_label(nil), do: "—"
  defp decoupling_label(pct), do: signed(pct, 1) <> " %"

  # La couleur suit l'interpretation du decouplage, pas sa valeur brute : c'est
  # le franchissement du seuil de 5 % qui compte, pas la progression continue.
  defp decoupling_style(nil), do: "color: var(--color-faint)"

  defp decoupling_style(pct) do
    case Decoupling.interpret(pct) do
      {:decoupled, _} -> "color: var(--color-alert)"
      {:drifting, _} -> "color: var(--color-fatigue)"
      _ -> "color: var(--color-dim)"
    end
  end

  defp short_error(:beyond_horizon), do: "> 6 mois"
  defp short_error(:no_progression), do: "sans tendance"
  defp short_error(:not_enough_history), do: "historique court"
  defp short_error(_reason), do: "indisponible"
end
