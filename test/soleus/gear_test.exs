defmodule Soleus.GearTest do
  use Soleus.DataCase, async: true

  alias Soleus.Ingest.Gear, as: GearImport
  alias Soleus.Repo
  alias Soleus.Training
  alias Soleus.Training.{Activity, GearUsage}

  doctest GearUsage
  doctest GearImport

  defp insert_run(date, km, opts \\ []) do
    {:ok, started_at} = DateTime.new(date, ~T[07:30:00])

    %Activity{}
    |> Activity.ingest_changeset(%{
      source: Keyword.get(opts, :source, "fit_import"),
      external_id: opts[:external_id],
      sport: "run",
      started_at: started_at,
      distance_m: km * 1000.0,
      moving_time_s: round(km * 330)
    })
    |> Repo.insert!()
  end

  defp kiprun(attrs \\ %{}) do
    {:ok, gear} =
      Training.upsert_gear(
        Map.merge(
          %{
            external_id: "49260036",
            name: "Kiprun",
            kind: "shoes",
            status: "active",
            started_on: ~D[2026-04-16],
            max_m: 650_000.0
          },
          attrs
        )
      )

    gear
  end

  describe "GearUsage.attribute/3" do
    test "deux paires en service le meme jour : la seance reste sans paire" do
      gear = [
        %{id: 1, kind: "shoes", started_on: ~D[2026-01-01], retired_on: nil},
        %{id: 2, kind: "shoes", started_on: ~D[2026-03-01], retired_on: nil}
      ]

      runs = [%{id: 10, local_date: ~D[2026-02-01]}, %{id: 11, local_date: ~D[2026-04-01]}]

      assert GearUsage.attribute(gear, runs, %{}) == %{10 => {1, :dated}}
    end

    test "une paire retiree ne recoit plus de seance" do
      gear = [%{id: 1, kind: "shoes", started_on: ~D[2026-01-01], retired_on: ~D[2026-02-01]}]

      assert GearUsage.attribute(gear, [%{id: 10, local_date: ~D[2026-03-01]}], %{}) == %{}
    end
  end

  test "le kilometrage separe les liens Garmin de l'attribution par date" do
    gear = kiprun()
    linked = insert_run(~D[2026-04-20], 10)
    insert_run(~D[2026-05-02], 12)
    insert_run(~D[2026-03-01], 8)

    Training.link_gear(linked.id, gear.id, "garmin")

    assert [usage] = Training.gear_usage()
    assert usage.distance_m == 22_000.0
    assert usage.linked == 1
    assert usage.dated == 1
    assert_in_delta usage.share, 22 / 650, 1.0e-9
  end

  test "un lien importe ne remplace pas un choix manuel" do
    first = kiprun()
    second = kiprun(%{external_id: "2", name: "Autre paire"})
    run = insert_run(~D[2026-05-02], 10)

    Training.link_gear(run.id, second.id, "manual")
    Training.link_gear(run.id, first.id, "garmin")

    assert %{gear: %{name: "Autre paire"}, how: :linked} = Training.gear_of(run)
  end

  test "reimporter une paire la met a jour sans la dupliquer" do
    kiprun()
    kiprun(%{name: "Kiprun KD900", status: "retired"})

    assert [%{name: "Kiprun KD900", status: "retired"}] = Training.list_gear()
  end

  describe "import depuis l'export" do
    @tag :tmp_dir
    test "apparie les seances liees par leur instant de depart", %{tmp_dir: dir} do
      fitness = Path.join(dir, "DI-Connect-Fitness")
      File.mkdir_p!(fitness)

      run = insert_run(~D[2026-05-12], 12.7)
      api_run = insert_run(~D[2026-05-14], 8, source: "garmin_api", external_id: "555")

      File.write!(
        Path.join(fitness, "x_gear.json"),
        Jason.encode!([
          %{
            "gearDTOS" => [
              %{
                "gearPk" => 49_260_036,
                "gearTypeName" => "Shoes",
                "gearStatusName" => "active",
                "customMakeModel" => "Kiprun",
                "dateBegin" => "2026-04-16",
                "maximumMeters" => 650_000.0
              }
            ],
            "gearActivityDTOs" => %{
              "49260036" => [
                %{"gearPk" => 49_260_036, "activityId" => 22_853_512_921},
                %{"gearPk" => 49_260_036, "activityId" => 555},
                %{"gearPk" => 49_260_036, "activityId" => 1}
              ]
            }
          }
        ])
      )

      start_ms = DateTime.to_unix(run.started_at, :millisecond) + 30_000

      File.write!(
        Path.join(fitness, "x_summarizedActivities.json"),
        Jason.encode!([
          %{
            "summarizedActivitiesExport" => [
              %{"activityId" => 22_853_512_921, "startTimeGmt" => start_ms * 1.0}
            ]
          }
        ])
      )

      assert {:ok, %{gear: 1, links: 2}} = GearImport.import_dir(dir)
      assert %{how: :linked} = Training.gear_of(run)
      assert %{how: :linked} = Training.gear_of(api_run)
    end
  end
end
