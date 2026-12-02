defmodule SoleusWeb.SeriesLive do
  @moduledoc """
  Les seances de series qui reviennent : chaque structure rejouee, et
  l'allure de ses series d'une fois sur l'autre.

  `?structure=8x45s` ouvre une structure en tete, pour que la page d'une
  seance puisse renvoyer a ses semblables.
  """

  use SoleusWeb, :live_view

  import SoleusWeb.Dock
  import SoleusWeb.Viz

  alias Soleus.Analytics
  alias Soleus.Analytics.Pace

  @months_short ~w(janv. fevr. mars avr. mai juin juil. aout sept. oct. nov. dec.)

  # Une serie qui perd plus de 3 % entre le premier et le dernier tiers n'a
  # pas tenu : c'est l'ordre de grandeur de l'ecart d'une seance a l'autre.
  @hold_alert -0.03

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Series")
     |> assign(:groups, Analytics.workouts("run"))}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    selected = params["structure"]

    groups =
      Enum.sort_by(socket.assigns.groups, &if(&1.slug == selected, do: 0, else: 1))

    {:noreply, assign(socket, groups: groups, selected: selected)}
  end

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
            <span class="text-[11px] font-medium text-faint">Series</span>
          </div>
        </div>
        <span :if={@groups != []} class="chip">{count(length(@groups), "structure")}</span>
      </header>

      <main class="board flex-1 overflow-y-auto pb-28">
        <section :if={@groups == []} class="card px-5 py-8">
          <h2 class="text-sm font-semibold text-text">Aucune seance repetee pour l'instant</h2>
          <p class="mt-2 max-w-prose text-[11px] leading-relaxed text-faint">
            Une structure apparait ici des qu'elle a ete courue deux fois : memes
            series, en meme nombre, programmees sur la montre. C'est la montre
            qui distingue les series des recuperations ; une seance courue sans
            programme n'a pas de structure.
          </p>
        </section>

        <.group_card
          :for={group <- @groups}
          group={group}
          highlighted={group.slug == @selected}
        />
      </main>

      <.dock current={:series} />
    </div>
    """
  end

  attr :group, :map, required: true
  attr :highlighted, :boolean, default: false

  defp group_card(assigns) do
    ~H"""
    <section id={"structure-#{@group.slug}"} class={["card", @highlighted && "card-signal"]}>
      <div class="flex flex-wrap items-baseline justify-between gap-2 px-5 pb-3 pt-4">
        <h2 class="display text-[1.75rem] text-text">{@group.label}</h2>
        <span class="text-[11px] font-medium text-faint">
          {count(length(@group.sessions), "seance")} depuis {short(hd(@group.sessions).date)}
        </span>
      </div>

      <div class="grid grid-cols-2 gap-2 px-4 md:grid-cols-4">
        <.tile_stat
          label="meilleure"
          value={pace(@group.best.mean_speed_ms)}
          note={short(@group.best.date)}
          tone="text-signal"
        />
        <.tile_stat
          label="derniere"
          value={pace(@group.latest.mean_speed_ms)}
          note={rank(@group)}
        />
        <.tile_stat
          label="evolution"
          value={signed_percent(@group.change)}
          note="premiere seance contre derniere, en vitesse"
          tone={change_tone(@group.change)}
        />
        <.tile_stat
          label="regularite"
          value={percent(median(Enum.map(@group.sessions, & &1.spread)))}
          note="ecart d'allure entre series, median"
        />
      </div>

      <div class="px-5 pt-3">
        <.sparkline values={Enum.map(@group.sessions, & &1.mean_speed_ms)} class="h-12 w-full" />
      </div>

      <ul class="divide-y divide-line px-5 pb-3 pt-2">
        <li
          :for={session <- Enum.reverse(@group.sessions)}
          class="grid grid-cols-[6rem_4rem_minmax(0,1fr)] items-center gap-x-4 gap-y-1 py-2 md:grid-cols-[6rem_4rem_minmax(0,1fr)_6rem_5rem]"
        >
          <.link
            navigate={~p"/seance/#{session.activity_id}"}
            class="num text-[11px] text-dim hover:text-signal"
          >
            {short(session.date)}
          </.link>
          <span class={[
            "num text-xs font-semibold",
            if(session == @group.best, do: "text-signal", else: "text-text")
          ]}>
            {pace(session.mean_speed_ms)}
          </span>
          <.reps speeds={session.speeds} />
          <span class={["num text-[11px]", hold_class(session.hold)]}>
            tenue {signed_percent(session.hold)}
          </span>
          <span class="num text-right text-[11px] text-faint">
            {if session.work_hr, do: "#{round(session.work_hr)} bpm", else: "—"}
          </span>
        </li>
      </ul>

      <p class="max-w-prose px-5 pb-5 text-[11px] leading-relaxed text-faint">
        L'allure est la moyenne des series, recuperations exclues. La tenue
        compare le dernier tiers des series au premier : en dessous de {abs(round(hold_alert() * 100))} %, l'allure a cede en fin de seance.
        Sur des series courtes, la frequence cardiaque n'a pas le temps de
        monter : elle se lit d'une seance a l'autre, pas dans l'absolu.
      </p>
    </section>
    """
  end

  attr :speeds, :list, required: true

  # Une barre par serie, a l'echelle de la seance : la forme dit si l'allure
  # a tenu, monte ou cede.
  defp reps(assigns) do
    {lo, hi} =
      case assigns.speeds do
        [] -> {0.0, 1.0}
        speeds -> {Enum.min(speeds) * 0.97, Enum.max(speeds)}
      end

    assigns =
      assign(
        assigns,
        :heights,
        Enum.map(assigns.speeds, &round(20 + (&1 - lo) / max(hi - lo, 1.0e-6) * 80))
      )

    ~H"""
    <span class="flex h-5 items-end gap-0.5" title="allure de chaque serie">
      <span
        :for={height <- @heights}
        class="w-1.5 rounded-sm bg-accent/70"
        style={"height: #{height}%"}
      ></span>
    </span>
    """
  end

  attr :label, :string, required: true
  attr :value, :string, required: true
  attr :note, :string, default: nil
  attr :tone, :string, default: "text-text"

  defp tile_stat(assigns) do
    ~H"""
    <div class="tile px-4 py-3.5">
      <div class="label">{@label}</div>
      <div class={["display mt-2 text-[1.75rem]", @tone]}>{@value}</div>
      <div :if={@note} class="mt-1.5 text-[10px] text-faint">{@note}</div>
    </div>
    """
  end

  defp rank(%{latest_rank: nil}), do: nil
  defp rank(%{latest_rank: 0}), do: "la meilleure"
  defp rank(%{latest_rank: i, sessions: sessions}), do: "#{i + 1}e sur #{length(sessions)}"

  defp pace(nil), do: "—"
  defp pace(speed), do: "#{Pace.format(speed)}/km"

  defp signed_percent(nil), do: "—"
  defp signed_percent(value) when value >= 0, do: "+#{Float.round(value * 100, 1)} %"
  defp signed_percent(value), do: "#{Float.round(value * 100, 1)} %"

  defp percent(nil), do: "—"
  defp percent(value), do: "#{Float.round(value * 100, 1)} %"

  defp change_tone(change) when is_number(change) and change > 0, do: "text-form"
  defp change_tone(change) when is_number(change) and change < 0, do: "text-fatigue"
  defp change_tone(_change), do: "text-text"

  defp hold_class(hold) when is_number(hold) and hold < @hold_alert, do: "text-fatigue"
  defp hold_class(_hold), do: "text-faint"

  defp hold_alert, do: @hold_alert

  defp short(date), do: "#{date.day} #{Enum.at(@months_short, date.month - 1)} #{date.year}"

  defp median(values) do
    case values |> Enum.filter(&is_number/1) |> Enum.sort() do
      [] -> nil
      sorted -> Enum.at(sorted, div(length(sorted), 2))
    end
  end
end
