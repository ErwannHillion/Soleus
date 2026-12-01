defmodule SoleusWeb.Kinds do
  @moduledoc """
  L'habillage des types de seance, partage par toutes les vues qui les citent.

  Un type garde la meme couleur partout — liste des seances, bilan, suivi du
  plan — pour qu'on le reconnaisse avant de lire son nom. Les couleurs suivent
  l'intensite : cyan pour le facile, violet pour la sortie longue, orange pour
  le seuil, corail pour le fractionne.
  """

  use Phoenix.Component

  import SoleusWeb.Viz

  alias Soleus.Analytics.SessionKind

  @doc "Couleur d'un type."
  @spec color(SessionKind.kind() | nil) :: String.t()
  def color(:easy), do: "var(--color-form)"
  def color(:long), do: "var(--color-accent)"
  def color(:threshold), do: "var(--color-fatigue)"
  def color(:intervals), do: "var(--color-alert)"
  def color(:recovery), do: "var(--color-dim)"
  def color(_unknown), do: "var(--color-faint)"

  attr :kind, :atom, default: nil
  attr :class, :string, default: nil

  @doc "Pastille : un point de couleur et le nom du type. Rien pour un type inconnu."
  def kind_chip(assigns) do
    ~H"""
    <span
      :if={@kind}
      class={["inline-flex items-center gap-1.5 text-[11px] font-medium text-dim", @class]}
    >
      <span class="h-1.5 w-1.5 rounded-full" style={"background-color: #{color(@kind)}"}></span>
      {SessionKind.label(@kind)}
    </span>
    """
  end

  attr :breakdown, :list, required: true, doc: "lignes de `Soleus.Analytics.kind_breakdown/2`"

  @doc """
  Repartition par type : un anneau du temps en mouvement, et une ligne par
  type avec son nombre de seances et sa distance.
  """
  def kind_breakdown(assigns) do
    assigns =
      assign(assigns,
        segments:
          assigns.breakdown
          |> Enum.reject(&(&1.share < 0.3))
          |> Enum.map(&%{share: &1.share, color: color(&1.kind)}),
        rows: Enum.filter(assigns.breakdown, &(&1.count > 0)),
        total: assigns.breakdown |> Enum.map(& &1.count) |> Enum.sum()
      )

    ~H"""
    <div :if={@total > 0} class="flex items-center gap-6">
      <.donut segments={@segments}>
        <span class="display text-[2.25rem] text-text">{@total}</span>
        <span class="text-[10px] font-semibold uppercase text-faint">seances</span>
      </.donut>

      <div class="grid flex-1 grid-cols-1 gap-2.5">
        <div :for={{row, i} <- Enum.with_index(@rows)}>
          <div class="flex items-baseline justify-between gap-3">
            <.kind_chip kind={row.kind} />
            <span class="num text-xs text-faint">
              <span class="font-semibold text-text">{row.count}</span>
              · {format_km(row.distance_m)} km · {round(row.share)} %
            </span>
          </div>
          <.hbar percent={row.share} color={color(row.kind)} i={i} class="mt-1 h-1" />
        </div>
      </div>
    </div>
    <p :if={@total == 0} class="py-6 text-center text-xs text-faint">
      Aucune course a classer sur la periode.
    </p>
    """
  end

  defp format_km(meters), do: meters |> Kernel./(1000) |> round()
end
