defmodule LightningWeb.API.V3.Runs.RunningTest do
  @moduledoc """
  Running a workflow by hand through
  `POST /api/v3/projects/:project_id/workflows/:workflow_id/work_orders`.
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers

  import Ecto.Query

  alias Lightning.Repo
  alias Lightning.WorkOrder

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  setup [:assign_bearer_for_api, :create_project_for_current_user]

  setup %{project: project} do
    workflow =
      insert(:simple_workflow, project: project)
      |> with_snapshot()

    [trigger] = workflow.triggers
    [job] = workflow.jobs

    %{workflow: workflow, trigger: trigger, job: job}
  end

  defp wo_path(project, workflow),
    do: ~p"/api/v3/projects/#{project.id}/workflows/#{workflow.id}/work_orders"

  defp doc(attributes),
    do: %{"data" => %{"type" => "work_orders", "attributes" => attributes}}

  describe "running" do
    test "with an empty input starts a work order and a run from the job",
         %{conn: conn, project: project, workflow: workflow, job: job} do
      conn = post(conn, wo_path(project, workflow), doc(%{"job_id" => job.id}))

      assert %{"data" => data} = json_response(conn, 201)

      work_order =
        Repo.get!(WorkOrder, data["id"]) |> Repo.preload([:runs, :dataclip])

      [run] = work_order.runs

      assert get_resp_header(conn, "x-meta-work-order-id") == [work_order.id]
      assert get_resp_header(conn, "x-meta-run-id") == [run.id]
      assert data["type"] == "work_orders"
      assert data["attributes"]["workflow_id"] == workflow.id
      assert run.starting_job_id == job.id
      assert run.priority == :immediate
      assert work_order.dataclip.type == :saved_input
    end

    test "with a custom body uses that body as input",
         %{conn: conn, project: project, workflow: workflow, job: job} do
      conn =
        post(
          conn,
          wo_path(project, workflow),
          doc(%{"job_id" => job.id, "body" => %{"patient" => 1}})
        )

      %{"data" => %{"id" => id}} = json_response(conn, 201)

      %{dataclip_id: dataclip_id} = Repo.get!(WorkOrder, id)

      assert Repo.one(
               from(d in Lightning.Invocation.Dataclip,
                 where: d.id == ^dataclip_id,
                 select: d.body
               )
             ) == %{"patient" => 1}
    end

    test "with an existing dataclip reuses it",
         %{conn: conn, project: project, workflow: workflow, job: job} do
      dataclip = insert(:dataclip, project: project, body: %{"a" => 1})

      conn =
        post(
          conn,
          wo_path(project, workflow),
          doc(%{"job_id" => job.id, "dataclip_id" => dataclip.id})
        )

      %{"data" => %{"attributes" => attributes}} = json_response(conn, 201)
      assert attributes["dataclip_id"] == dataclip.id
    end

    test "from a trigger starts at the job the trigger leads to",
         %{
           conn: conn,
           project: project,
           workflow: workflow,
           trigger: trigger,
           job: job
         } do
      conn =
        post(
          conn,
          wo_path(project, workflow),
          doc(%{"trigger_id" => trigger.id})
        )

      %{"data" => %{"id" => id}} = json_response(conn, 201)
      %{runs: [run]} = Repo.get!(WorkOrder, id) |> Repo.preload(:runs)
      assert run.starting_job_id == job.id
    end
  end

  describe "running from a chosen step" do
    test "starts the run at that job, so earlier steps don't run",
         %{conn: conn, project: project} do
      trigger = build(:trigger, type: :webhook, enabled: true)
      first = build(:job, name: "first")
      second = build(:job, name: "second")

      workflow =
        build(:workflow, project: project)
        |> with_trigger(trigger)
        |> with_job(first)
        |> with_job(second)
        |> with_edge({trigger, first}, condition_type: :always)
        |> with_edge({first, second}, condition_type: :on_job_success)
        |> insert()
        |> with_snapshot()

      second = Enum.find(workflow.jobs, &(&1.name == "second"))

      conn =
        post(conn, wo_path(project, workflow), doc(%{"job_id" => second.id}))

      %{"data" => %{"id" => id}} = json_response(conn, 201)
      %{runs: [run]} = Repo.get!(WorkOrder, id) |> Repo.preload(:runs)
      assert run.starting_job_id == second.id
      assert is_nil(run.starting_trigger_id)
    end
  end

  describe "refusals" do
    test "the input is checked", %{
      conn: conn,
      project: project,
      workflow: workflow,
      job: job,
      trigger: trigger
    } do
      other_job = insert(:job)
      wiped = insert(:dataclip, project: project, wiped_at: DateTime.utc_now())
      elsewhere = insert(:dataclip)

      for {attributes, entries} <- [
            {%{},
             [
               %{
                 "pointer" => "#/data/attributes/job_id",
                 "code" => "required",
                 "detail" => "send job_id or trigger_id"
               }
             ]},
            {%{"job_id" => job.id, "trigger_id" => trigger.id},
             [
               %{
                 "pointer" => "#/data/attributes/trigger_id",
                 "code" => "exclusive",
                 "detail" => "send job_id or trigger_id, not both"
               }
             ]},
            {%{"job_id" => other_job.id},
             [
               %{
                 "pointer" => "#/data/attributes/job_id",
                 "code" => "not_found",
                 "detail" => "names nothing you can see"
               }
             ]},
            {%{"job_id" => job.id, "body" => %{}, "dataclip_id" => wiped.id},
             [
               %{
                 "pointer" => "#/data/attributes/body",
                 "code" => "exclusive",
                 "detail" => "send dataclip_id or body, not both"
               }
             ]},
            {%{"job_id" => job.id, "dataclip_id" => wiped.id},
             [
               %{
                 "pointer" => "#/data/attributes/dataclip_id",
                 "code" => "dataclip_wiped",
                 "detail" => "the dataclip's body has been erased"
               }
             ]},
            {%{"job_id" => job.id, "dataclip_id" => elsewhere.id},
             [
               %{
                 "pointer" => "#/data/attributes/dataclip_id",
                 "code" => "not_found",
                 "detail" => "names nothing you can see"
               }
             ]},
            {%{"job_id" => job.id, "body" => [1]},
             [
               %{
                 "pointer" => "#/data/attributes/body",
                 "code" => "type",
                 "detail" => "must be an object"
               }
             ]}
          ] do
        conn
        |> post(wo_path(project, workflow), doc(attributes))
        |> assert_problem(422, :invalid, entries)
      end

      assert Repo.aggregate(WorkOrder, :count) == 0
    end

    @tag role: :viewer
    test "a viewer may not run a workflow", %{
      conn: conn,
      project: project,
      workflow: workflow,
      job: job
    } do
      conn
      |> post(wo_path(project, workflow), doc(%{"job_id" => job.id}))
      |> assert_problem(403, :forbidden, [])
    end

    test "a caller who isn't a member gets 403 and nothing is created", %{
      conn: conn,
      job: job
    } do
      other = insert(:project)
      workflow = insert(:simple_workflow, project: other)

      conn
      |> post(wo_path(other, workflow), doc(%{"job_id" => job.id}))
      |> assert_problem(403, :forbidden, [])

      assert Repo.aggregate(WorkOrder, :count) == 0
    end

    test "a workflow outside the project is 404", %{
      conn: conn,
      project: project,
      job: job
    } do
      workflow = insert(:simple_workflow)

      conn
      |> post(wo_path(project, workflow), doc(%{"job_id" => job.id}))
      |> assert_problem(404, :not_found, [])
    end
  end
end
