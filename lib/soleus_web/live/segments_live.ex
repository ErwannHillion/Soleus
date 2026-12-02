defmodule SoleusWeb.SegmentsLive do
  @moduledoc """
  Les segments personnels : les kilometres que l'athlete court le plus
  souvent, et ses temps dessus.

  La detection decode tous les traces GPS. Elle tourne donc a l'arrivee sur la
  page, une fois, et seulement une fois la connexion etablie : le premier rendu
  statique n'en a pas besoin, et le payer deux fois doublerait l'attente.
  """

  use SoleusWeb, :live_view

  import SoleusWeb.Dock
  import SoleusWeb.Viz

  alias Soleus.Analytics
  alias Soleus.Analytics.Pace

  @months_short ~w(janv. fevr. mars avr. mai juin juil. aout sept. oct. nov. dec.)

  @impl true
  def mount(_params, _session, socket) do
    segments = if connected?(socket), do: Analytics.segments("run"), else: nil

    {:ok,
     socket
     |> assign(:page_title, "Segments")
     |> assign(:segments, segments)}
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
            <span class="text-[11px] font-medium text-faint">Segments</span>
          </div>
        </div>
        <span :if={@segments} class="chip">{count(length(@segments), "segment")}</span>
      </header>

      <main class="board flex-1 overflow-y-auto pb-28">
        <section :if={is_nil(@segments)} class="card px-5 py-10 text-center text-xs text-faint">
          Recherche des segments dans les traces GPS...
        </section>

        <section :if={@segments == []} class="card px-5 py-8">
          <h2 class="text-sm font-semibold text-text">Aucun segment pour l'instant</h2>
          <p class="mt-2 max-w-prose text-[11px] leading-relaxed text-faint">
            Un segment est un kilometre couru dans le meme sens par au moins trois
            sorties. Ils apparaissent d'eux-memes a mesure que les parcours
            habituels se repetent.
          </p>
        </section>

        <section :if={@segments not in [nil, []]} class="card">
          <div class="flex items-baseline justify-between gap-4 px-5 pb-3 pt-4">
            <h2 class="text-sm font-semibold text-text">Tes kilometres habituels</h2>
            <span class="text-[11px] font-medium text-faint">
              detectes sur tes traces, sans saisie
            </span>
          </div>
          <div class="px-5 pb-5">
            <div
              id="segments-map"
              phx-hook="RouteMap"
              phx-update="ignore"
              data-routes={Jason.encode!(Enum.map(@segments, & &1.geometry))}
              data-weight="5"
              data-opacity="0.9"
              data-labels="true"
              class="h-[26rem] w-full overflow-hidden rounded-xl"
            >
            </div>
          </div>
        </section>

        <div
          :if={@segments not in [nil, []]}
          class="grid grid-cols-1 gap-3 md:grid-cols-2 2xl:grid-cols-3"
        >
          <.segment_card :for={segment <- @segments} segment={segment} />
        </div>
      </main>

      <.dock current={:segments} />
    </div>
    """
  end

  attr :segment, :map, required: true

  # Le meilleur temps en grand, le dernier passage en dessous avec son ecart :
  # c'est la question qu'on se pose en rentrant — ai-je ete plus vite que
  # d'habitude sur ce bout-la ?
  defp segment_card(assigns) do
    assigns = assign(assigns, :times, Enum.map(assigns.segment.efforts, & &1.time_s))

    ~H"""
    <article class="card px-5 py-4">
      <div class="flex items-center justify-between gap-3">
        <span class="flex items-center gap-2.5">
          <span class="flex h-6 w-6 items-center justify-center rounded-full bg-signal text-[11px] font-bold text-ink">
            {@segment.id}
          </span>
          <span class="text-[13px] font-semibold text-text">
            1 km vers le {@segment.heading}
          </span>
        </span>
        <span class="num text-[11px] text-faint">
          {count(@segment.count, "passage")} · {count(@segment.activity_count, "sortie")}
        </span>
      </div>

      <div class="mt-3 flex items-end justify-between gap-4">
        <div>
          <div class="label">meilleur temps</div>
          <.link
            navigate={~p"/seance/#{@segment.best.activity_id}"}
            class="display text-[2.25rem] text-signal hover:underline"
          >
            {Pace.format_duration(@segment.best.time_s)}
          </.link>
          <div class="num text-[11px] text-faint">{short(@segment.best.date)}</div>
        </div>
        <div class="text-right">
          <div class="label">dernier passage</div>
          <.link
            navigate={~p"/seance/#{@segment.latest.activity_id}"}
            class="display text-2xl text-text hover:underline"
          >
            {Pace.format_duration(@segment.latest.time_s)}
          </.link>
          <div class="num text-[11px] text-faint">
            {short(@segment.latest.date)} · {gap(@segment.latest.time_s, @segment.best.time_s)}
          </div>
        </div>
      </div>

      <.sparkline values={@times} invert class="mt-3 h-10 w-full" />
      <div class="num mt-1 flex justify-between text-[10px] text-faint">
        <span>mediane {Pace.format_duration(median(@times))}</span>
        <span>temps montre, pauses comprises</span>
      </div>
    </article>
    """
  end

  defp gap(time, best) when time == best, do: "record"
  defp gap(time, best), do: "+#{Pace.format_duration(time - best)} sur le record"

  defp short(date), do: "#{date.day} #{Enum.at(@months_short, date.month - 1)} #{date.year}"

  defp median(values) do
    sorted = Enum.sort(values)
    Enum.at(sorted, div(length(sorted), 2))
  end
end
