defmodule SoleusWeb.ReportLive do
  @moduledoc """
  Bilan d'une semaine, d'un mois ou d'une annee.

  La periode vit dans l'URL (`?vue=mois&date=2026-11-01`) : un bilan se
  partage, se met en favori et se retrouve avec le bouton precedent du
  navigateur, ce qu'un etat interne a la page ne permettrait pas.
  """

  use SoleusWeb, :live_view

  import SoleusWeb.Dock
  import SoleusWeb.Kinds
  import SoleusWeb.Viz, only: [bars: 1]

  alias Soleus.Analytics.Pace
  alias Soleus.Report

  @months ~w(janvier fevrier mars avril mai juin juillet aout septembre octobre novembre decembre)
  @months_short ~w(janv. fevr. mars avr. mai juin juil. aout sept. oct. nov. dec.)

  @impl true
  def mount(_params, _session, socket) do
    {:ok, assign(socket, :page_title, "Bilan")}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    scope = parse_scope(params["vue"])
    anchor = parse_date(params["date"])

    {:noreply,
     socket
     |> assign(:scope, scope)
     |> assign(:anchor, anchor)
     |> assign(:report, Report.build("run", scope, anchor))}
  end

  defp parse_scope("mois"), do: :month
  defp parse_scope("annee"), do: :year
  defp parse_scope(_week), do: :week

  defp parse_date(raw) when is_binary(raw) do
    case Date.from_iso8601(raw) do
      {:ok, date} -> date
      {:error, _reason} -> Date.utc_today()
    end
  end

  defp parse_date(_absent), do: Date.utc_today()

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
            <span class="text-[11px] font-medium text-faint">Bilan</span>
          </div>
        </div>
        <div class="flex items-center gap-1">
          <.link
            :for={{label, scope} <- [{"Semaine", :week}, {"Mois", :month}, {"Annee", :year}]}
            patch={report_path(scope, @anchor)}
            class={["segment", @scope == scope && "segment-active"]}
          >
            {label}
          </.link>
        </div>
      </header>

      <main class="board flex-1 overflow-y-auto pb-28">
        <section class="card card-signal flex items-center justify-between gap-4 px-5 py-4">
          <.link
            patch={report_path(@scope, Report.shift(@scope, @anchor, -1))}
            class="segment border border-line"
            aria-label="periode precedente"
          >
            <span class="hero-chevron-left h-4 w-4"></span>
          </.link>
          <div class="text-center">
            <div class="display text-[1.75rem] text-text">{period_title(@report)}</div>
            <div class="text-[11px] font-medium text-faint">
              {period_note(@report)}
            </div>
          </div>
          <.link
            :if={!@report.current?}
            patch={report_path(@scope, Report.shift(@scope, @anchor, 1))}
            class="segment border border-line"
            aria-label="periode suivante"
          >
            <span class="hero-chevron-right h-4 w-4"></span>
          </.link>
          <span :if={@report.current?} class="w-9"></span>
        </section>

        <div class="grid grid-cols-2 gap-3 md:grid-cols-4">
          <.versus
            label="seances"
            current={@report.totals.count}
            previous={@report.previous_totals.count}
            format={:count}
          />
          <.versus
            label="distance"
            current={@report.totals.distance_m}
            previous={@report.previous_totals.distance_m}
            format={:km}
          />
          <.versus
            label="temps"
            current={@report.totals.moving_time_s}
            previous={@report.previous_totals.moving_time_s}
            format={:duration}
          />
          <.versus
            label="charge"
            current={@report.totals.load}
            previous={@report.previous_totals.load}
            format={:count}
          />
        </div>

        <.year_panel :if={@report.scope == :year} months={@report.months} />

        <div class="grid grid-cols-1 gap-3 xl:grid-cols-12">
          <section class="card xl:col-span-5">
            <.head title="Types de seance" note="deduits des mesures" />
            <div class="px-5 pb-5">
              <.kind_breakdown breakdown={@report.breakdown} />
            </div>
          </section>

          <section class="card xl:col-span-7">
            <.head title="Records battus" note={records_note(@report.records)} />
            <p :if={@report.records == []} class="px-5 pb-5 text-xs text-faint">
              Aucun record sur la periode.
            </p>
            <ul :if={@report.records != []} class="divide-y divide-line px-5 pb-3">
              <li :for={record <- @report.records} class="flex items-baseline gap-4 py-2.5">
                <span class="w-20 text-xs font-semibold text-text">
                  {Pace.distance_label(record.distance_m)}
                </span>
                <.link
                  navigate={~p"/seance/#{record.activity_id}"}
                  class="num display text-2xl text-signal hover:underline"
                >
                  {Pace.format_duration(record.duration_s)}
                </.link>
                <span class="num text-[11px] text-faint">
                  {record_gain(record)}
                </span>
                <span class="num ml-auto text-[11px] text-faint">{short(record.local_date)}</span>
              </li>
            </ul>
          </section>
        </div>

        <div class="grid grid-cols-1 gap-3 xl:grid-cols-3">
          <section class="card">
            <.head title="Moteur" note="vitesse critique, entree et sortie" />
            <dl class="grid grid-cols-2 gap-2 px-4 pb-4">
              <.fact label="allure critique" value={cs_pace(@report.model.finish)} />
              <.fact label="evolution" value={cs_gain(@report.model)} note="s/km sur la periode" />
              <.fact label="forme en fin" value={signed(@report.form.tsb_end)} note="TSB" />
              <.fact label="charge chronique" value={whole(@report.form.ctl_end)} note="CTL" />
            </dl>
          </section>

          <section class="card">
            <.head title="Efficacite aerobie" note="metres par battement, en endurance" />
            <dl class="grid grid-cols-2 gap-2 px-4 pb-4">
              <.fact label="sur la periode" value={decimal(@report.efficiency.current, 2)} />
              <.fact
                label="precedente"
                value={decimal(@report.efficiency.previous, 2)}
                note={efficiency_change(@report.efficiency)}
              />
            </dl>
          </section>

          <section class="card">
            <.head title="Sante" note="moyennes de la periode" />
            <dl class="grid grid-cols-2 gap-2 px-4 pb-4">
              <.fact
                label="sommeil"
                value={hours(@report.health[:sleep_total_s])}
                note={"avant : #{hours(@report.previous_health[:sleep_total_s])}"}
              />
              <.fact
                label="variabilite"
                value={unit(@report.health[:hrv_overnight], " ms")}
                note={"avant : #{unit(@report.previous_health[:hrv_overnight], " ms")}"}
              />
              <.fact
                label="FC au repos"
                value={unit(@report.health[:resting_hr], " bpm")}
                note={"avant : #{unit(@report.previous_health[:resting_hr], " bpm")}"}
              />
              <.fact
                label="score de sommeil"
                value={whole(@report.health[:sleep_score])}
                note={"avant : #{whole(@report.previous_health[:sleep_score])}"}
              />
            </dl>
          </section>
        </div>

        <section class="card">
          <.head title="Les seances" note={"#{length(@report.activities)} sur la periode"} />
          <p :if={@report.activities == []} class="px-5 pb-5 text-xs text-faint">
            Aucune seance sur la periode.
          </p>
          <div class="flex flex-col gap-1 px-3 pb-3">
            <.link
              :for={activity <- @report.activities}
              navigate={~p"/seance/#{activity.id}"}
              class="grid grid-cols-[4.5rem_minmax(0,1fr)_auto] items-center gap-4 rounded-xl px-3 py-2 transition-colors hover:bg-panel-raised md:grid-cols-[4.5rem_minmax(0,1fr)_9rem_5rem_6rem]"
            >
              <span class="num text-xs font-semibold text-faint">{short(activity.local_date)}</span>
              <span class="truncate text-[13px] font-semibold text-text">
                {activity.name || "Seance"}
              </span>
              <.kind_chip kind={@report.kinds[activity.id]} class="hidden md:inline-flex" />
              <span class="num text-right text-xs text-text">
                {decimal((activity.distance_m || 0) / 1000, 1)} km
              </span>
              <span class="num hidden text-right text-xs text-dim md:block">
                {Pace.format(activity.avg_speed_ms)} /km
              </span>
            </.link>
          </div>
        </section>
      </main>

      <.dock current={:report} />
    </div>
    """
  end

  # -- briques -----------------------------------------------------------------

  attr :title, :string, required: true
  attr :note, :string, default: nil

  defp head(assigns) do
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

  defp fact(assigns) do
    ~H"""
    <div class="tile px-4 py-3">
      <dt class="label">{@label}</dt>
      <dd class="display mt-1.5 text-[1.75rem] text-text">{@value}</dd>
      <dd :if={@note} class="mt-0.5 text-[10px] text-faint">{@note}</dd>
    </div>
    """
  end

  attr :label, :string, required: true
  attr :current, :any, required: true
  attr :previous, :any, required: true
  attr :format, :atom, required: true

  # Une grande valeur, et l'ecart a la periode precedente en dessous. Le volume
  # n'a pas de sens « meilleur » : l'ecart est colore par son seul signe, pour
  # le reperer, pas pour le juger.
  defp versus(assigns) do
    assigns = assign(assigns, :delta, assigns.current - assigns.previous)

    ~H"""
    <div class="card px-5 py-4">
      <div class="label">{@label}</div>
      <div class="display mt-2 text-[2.25rem] text-text">{measure(@current, @format)}</div>
      <div class="num mt-1 text-[11px] text-faint">
        <span class={if(@delta >= 0, do: "text-signal", else: "text-dim")}>
          {delta(@delta, @format)}
        </span>
        vs precedente ({measure(@previous, @format)})
      </div>
    </div>
    """
  end

  attr :months, :list, required: true

  # L'annee se lit mois par mois : le volume en colonnes, et les trois
  # chiffres qui racontent la regularite — le mois le plus fort, le plus
  # creux, et combien de mois ont vraiment compte.
  defp year_panel(assigns) do
    ran = Enum.filter(assigns.months, &(&1.count > 0))

    assigns =
      assign(assigns,
        bars:
          Enum.map(assigns.months, fn month ->
            %{
              value: month.distance_m / 1000,
              label: Enum.at(@months_short, month.month.month - 1),
              title: "#{decimal(month.distance_m / 1000, 1)} km · #{month.count} seances"
            }
          end),
        best: Enum.max_by(ran, & &1.distance_m, fn -> nil end),
        lowest: Enum.min_by(ran, & &1.distance_m, fn -> nil end),
        active: Enum.count(ran, &(&1.count >= 4))
      )

    ~H"""
    <section class="card">
      <.head title="Mois par mois" note="distance" />
      <div class="grid grid-cols-1 gap-4 px-5 pb-5 xl:grid-cols-12">
        <div class="xl:col-span-8">
          <.bars bars={@bars} height="h-36" />
        </div>
        <dl class="grid grid-cols-3 content-start gap-2 xl:col-span-4 xl:grid-cols-1">
          <.fact
            label="mois le plus fort"
            value={if @best, do: month_name(@best.month), else: "—"}
            note={@best && "#{decimal(@best.distance_m / 1000, 0)} km, #{@best.count} seances"}
          />
          <.fact
            label="mois le plus creux"
            value={if @lowest, do: month_name(@lowest.month), else: "—"}
            note={@lowest && "#{decimal(@lowest.distance_m / 1000, 0)} km, sur les mois courus"}
          />
          <.fact
            label="mois reguliers"
            value={"#{@active} / 12"}
            note="au moins une seance par semaine"
          />
        </dl>
      </div>
    </section>
    """
  end

  defp month_name(date), do: String.capitalize(Enum.at(@months, date.month - 1))

  # -- mise en forme -------------------------------------------------------------

  defp report_path(:week, anchor), do: ~p"/bilan?vue=semaine&date=#{Date.to_iso8601(anchor)}"
  defp report_path(:month, anchor), do: ~p"/bilan?vue=mois&date=#{Date.to_iso8601(anchor)}"
  defp report_path(:year, anchor), do: ~p"/bilan?vue=annee&date=#{Date.to_iso8601(anchor)}"

  defp period_title(%{scope: :month, from: from}),
    do: "#{String.capitalize(Enum.at(@months, from.month - 1))} #{from.year}"

  defp period_title(%{scope: :year, from: from}), do: "#{from.year}"

  defp period_title(%{scope: :week, from: from, to: to}),
    do: "#{short(from)} – #{short(to)}"

  defp period_note(%{future?: true}), do: "periode a venir"
  defp period_note(%{current?: true}), do: "en cours, comparee a la precedente entiere"
  defp period_note(%{scope: :week, from: from}), do: "semaine #{week_number(from)}, #{from.year}"
  defp period_note(%{scope: :month}), do: "mois complet"
  defp period_note(%{scope: :year}), do: "annee complete"

  defp week_number(date) do
    {_year, week} = :calendar.iso_week_number(Date.to_erl(date))
    week
  end

  defp short(date), do: "#{date.day} #{Enum.at(@months_short, date.month - 1)}"

  defp measure(value, :count), do: whole(value)
  defp measure(value, :km), do: decimal(value / 1000, 1)
  defp measure(value, :duration), do: Pace.format_duration(round(value))

  defp delta(value, :duration) when value < 0, do: "-" <> Pace.format_duration(round(-value))
  defp delta(value, :duration), do: "+" <> Pace.format_duration(round(value))
  defp delta(value, :km), do: signed(value / 1000) <> " km"
  defp delta(value, :count), do: value |> round() |> signed_int()

  defp signed_int(n) when n > 0, do: "+#{n}"
  defp signed_int(n), do: "#{n}"

  defp records_note([]), do: nil
  defp records_note([_one]), do: "1 record"
  defp records_note(records), do: count(length(records), "record")

  defp record_gain(%{previous_s: nil}), do: "premiere fois"

  defp record_gain(%{previous_s: previous, duration_s: time}),
    do: "-#{Pace.format_duration(previous - time)} sur l'ancien"

  defp cs_pace(%{cs_ms: cs}) when is_number(cs), do: "#{Pace.format(cs)}/km"
  defp cs_pace(_fit), do: "—"

  defp cs_gain(%{start: %{cs_ms: from}, finish: %{cs_ms: to}})
       when is_number(from) and is_number(to),
       do: signed(Pace.per_km(from) - Pace.per_km(to))

  defp cs_gain(_model), do: "—"

  defp efficiency_change(%{current: now, previous: before})
       when is_number(now) and is_number(before),
       do: "#{signed((now - before) / before * 100)} % sur la periode"

  defp efficiency_change(_efficiency), do: nil

  defp signed(nil), do: "—"

  defp signed(value) do
    rounded = Float.round(value * 1.0, 1)
    if rounded > 0, do: "+#{rounded}", else: "#{rounded}"
  end

  defp whole(nil), do: "—"
  defp whole(value), do: value |> round() |> Integer.to_string()

  defp decimal(nil, _precision), do: "—"

  defp decimal(value, precision),
    do: value |> Kernel.*(1.0) |> Float.round(precision) |> to_string()

  defp unit(nil, _unit), do: "—"
  defp unit(value, suffix), do: decimal(value, 1) <> suffix

  defp hours(nil), do: "—"

  defp hours(seconds) do
    whole = round(seconds)

    "#{div(whole, 3600)} h #{whole |> rem(3600) |> div(60) |> to_string() |> String.pad_leading(2, "0")}"
  end
end
