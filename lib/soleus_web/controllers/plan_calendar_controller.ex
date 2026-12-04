defmodule SoleusWeb.PlanCalendarController do
  @moduledoc """
  Le plan suivi au format iCalendar, a importer dans un agenda.

  Une seance devient un evenement sur la journee entiere : le plan fixe le
  jour, pas l'heure. Les allures de la description sont celles du jour de
  l'export, recalculees sur la vitesse critique courante, comme sur la carte
  de la seance du jour.

  Les identifiants d'evenement sont stables pour un meme plan : reimporter le
  fichier apres un nouvel export met les evenements a jour au lieu de les
  dupliquer.
  """

  use SoleusWeb, :controller

  alias Soleus.Analytics
  alias Soleus.Analytics.Pace
  alias Soleus.Coaching
  alias Soleus.Coaching.{Plan, Today}

  def show(conn, _params) do
    case Coaching.active_plan() do
      nil ->
        conn |> put_status(:not_found) |> text("Aucun plan suivi.")

      plan ->
        paces = Plan.training_paces(Analytics.current_fit())

        conn
        |> put_resp_content_type("text/calendar")
        |> put_resp_header("content-disposition", ~s(attachment; filename="plan-soleus.ics"))
        |> send_resp(200, ics(plan, paces, DateTime.utc_now()))
    end
  end

  @doc false
  @spec ics(Coaching.AdoptedPlan.t(), map(), DateTime.t()) :: String.t()
  def ics(plan, paces, now) do
    stamp = Calendar.strftime(now, "%Y%m%dT%H%M%SZ")

    events =
      plan
      |> Coaching.calendar()
      |> Enum.map(&event(&1, plan, paces, stamp))

    race = race_event(plan, stamp)

    (["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Soleus//Plan//FR", "CALSCALE:GREGORIAN"] ++
       Enum.flat_map(events ++ [race], & &1) ++ ["END:VCALENDAR"])
    |> Enum.map_join("\r\n", &fold/1)
    |> Kernel.<>("\r\n")
  end

  defp event(entry, plan, paces, stamp) do
    race_pace = if entry.kind == :race_pace, do: entry.pace_ms
    paces = Today.with_planned_pace(paces, entry)
    label = Plan.kind_label(entry.kind)

    [
      "BEGIN:VEVENT",
      "UID:soleus-plan-#{plan.id}-#{entry.week}-#{entry.position}@soleus",
      "DTSTAMP:#{stamp}",
      "DTSTART;VALUE=DATE:#{day(entry.date)}",
      "DTEND;VALUE=DATE:#{day(Date.add(entry.date, 1))}",
      "SUMMARY:#{escape("#{label} · #{Pace.format_duration(entry.duration_s)}")}",
      "DESCRIPTION:#{escape(Plan.describe(entry.kind, entry.duration_s, paces, race_pace, entry.phase))}",
      "CATEGORIES:Soleus",
      "TRANSP:TRANSPARENT",
      "END:VEVENT"
    ]
  end

  defp race_event(plan, stamp) do
    [
      "BEGIN:VEVENT",
      "UID:soleus-plan-#{plan.id}-course@soleus",
      "DTSTAMP:#{stamp}",
      "DTSTART;VALUE=DATE:#{day(plan.race_date)}",
      "DTEND;VALUE=DATE:#{day(Date.add(plan.race_date, 1))}",
      "SUMMARY:#{escape("Course · #{Pace.distance_label(plan.distance_m)}")}",
      "CATEGORIES:Soleus",
      "END:VEVENT"
    ]
  end

  defp day(date), do: Calendar.strftime(date, "%Y%m%d")

  # RFC 5545, 3.3.11 : virgule, point-virgule, antislash et saut de ligne
  # s'echappent dans un texte.
  defp escape(text) do
    text
    |> String.replace("\\", "\\\\")
    |> String.replace(";", "\\;")
    |> String.replace(",", "\\,")
    |> String.replace("\n", "\\n")
  end

  # RFC 5545, 3.1 : une ligne ne depasse pas 75 octets ; la suite repart a la
  # ligne, precedee d'une espace. On coupe sur des caracteres entiers pour ne
  # jamais scinder un caractere accentue.
  defp fold(line) do
    line
    |> String.graphemes()
    |> Enum.chunk_while(
      {[], 0},
      fn grapheme, {acc, size} ->
        bytes = byte_size(grapheme)

        if size + bytes > 74,
          do: {:cont, acc |> Enum.reverse() |> Enum.join(), {[grapheme], bytes}},
          else: {:cont, {[grapheme | acc], size + bytes}}
      end,
      fn {acc, _size} -> {:cont, acc |> Enum.reverse() |> Enum.join(), {[], 0}} end
    )
    |> Enum.join("\r\n ")
  end
end
