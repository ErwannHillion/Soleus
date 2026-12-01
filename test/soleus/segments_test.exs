defmodule Soleus.SegmentsTest do
  use ExUnit.Case, async: true

  alias Soleus.Analytics.Segments

  # Une ligne droite plein nord depuis la Concorde, courue a vitesse
  # constante, un point par seconde.
  @origin {48.8656, 2.3212}

  defp series(speed, meters, offset) do
    {lat0, lon0} = @origin
    seconds = round(meters / speed)

    %{
      t: Enum.to_list(0..seconds),
      distance_m: Enum.map(0..seconds, &(&1 * speed)),
      lat: Enum.map(0..seconds, &(lat0 + (offset + &1 * speed) / 110_540)),
      lon: Enum.map(0..seconds, fn _ -> lon0 end)
    }
  end

  defp track(id, speed, meters \\ 1500.0, offset \\ 0.0) do
    Segments.track(id, Date.add(~D[2026-10-01], id), series(speed, meters, offset))
  end

  test "trois sorties sur la meme rue font un segment, chronometre sur chacune" do
    tracks = [track(1, 3.0), track(2, 3.3), track(3, 2.8)]

    assert [segment] = Segments.detect(tracks)
    assert segment.id == 1
    assert segment.heading == "nord"
    assert segment.count == 3
    assert segment.activity_count == 3
    assert segment.best.activity_id == 2
    assert_in_delta segment.best.time_s, 1000 / 3.3, 6
    assert segment.latest.activity_id == 3
  end

  test "deux sorties ne suffisent pas a faire un segment" do
    assert Segments.detect([track(1, 3.0), track(2, 3.3)]) == []
  end

  test "une sortie qui ne passe que par le depart ne compte pas de passage" do
    # La quatrieme sortie arrive du sud, franchit le depart et s'arrete
    # 600 metres plus loin, avant l'arrivee.
    tracks = [track(1, 3.0), track(2, 3.3), track(3, 2.8), track(4, 3.5, 1100.0, -500.0)]

    [segment] = Segments.detect(tracks)

    assert segment.activity_count == 3
    refute Enum.any?(segment.efforts, &(&1.activity_id == 4))
  end

  test "une seance sans GPS ou trop courte n'a pas de trace" do
    assert Segments.track(1, ~D[2026-10-01], %{t: [0, 1], distance_m: [0.0, 3.0]}) == nil
    assert track(1, 3.0, 400.0) == nil
  end

  test "la distance equirectangulaire tient au metre sur un kilometre" do
    {lat, lon} = @origin
    assert_in_delta Segments.distance({lat, lon}, {lat + 1000 / 110_540, lon}), 1000.0, 1.0
  end
end
