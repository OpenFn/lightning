defmodule LightningWeb.API.Runs.RunningTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiRunsHelpers

  alias Lightning.Repo
  alias Lightning.WorkOrder

  setup %{conn: conn} do
    conn = put_req_header(conn, "accept", "application/json")
    project = insert(:project)
    {editor, user} = as_role(conn, project, :editor)
    records = ran_workflow(project)

    %{
      conn: conn,
      editor: editor,
      user: user,
      project: project,
      records: records,
      path:
        "/api/projects/#{project.id}/workflows/#{records.workflow.id}/work_orders"
    }
  end

  defp created_run(conn) do
    [wo_id] = get_resp_header(conn, "x-meta-work-order-id")
    [run_id] = get_resp_header(conn, "x-meta-run-id")

    work_order =
      WorkOrder
      |> Repo.get!(wo_id)
      |> Repo.preload([:dataclip, runs: [:dataclip, :starting_job]])

    [run] = work_order.runs
    assert run.id == run_id
    {work_order, run}
  end

  describe "running a workflow by hand" do
    test "with a new body starts a work order and a run from the trigger's job",
         %{editor: editor, path: path, records: records, user: user} do
      conn =
        post(editor, path, %{
          "trigger_id" => records.trigger.id,
          "body" => %{"patient" => 42}
        })

      {work_order, run} = created_run(conn)

      assert json_response(conn, 201) == %{
               "data" => %{
                 "type" => "work_orders",
                 "id" => work_order.id,
                 "relationships" => %{},
                 "links" => %{
                   "self" =>
                     "#{LightningWeb.Endpoint.url()}/api/work_orders/#{work_order.id}"
                 },
                 "attributes" => %{
                   "state" => "pending",
                   "last_activity" =>
                     DateTime.to_iso8601(work_order.last_activity),
                   "inserted_at" => DateTime.to_iso8601(work_order.inserted_at),
                   "updated_at" => DateTime.to_iso8601(work_order.updated_at)
                 }
               },
               "included" => [],
               "links" => %{
                 "self" =>
                   "#{LightningWeb.Endpoint.url()}/api/work_orders/#{work_order.id}"
               }
             }

      assert run.starting_job_id == records.first.id
      assert run.created_by_id == user.id
      assert run.dataclip.type == :saved_input

      assert Lightning.Invocation.dataclip_body_for_reading(run.dataclip) ==
               %{"patient" => 42}
    end

    test "with no input starts from an empty body", %{
      editor: editor,
      path: path,
      records: records
    } do
      conn = post(editor, path, %{"job_id" => records.first.id})
      assert conn.status == 201
      {_work_order, run} = created_run(conn)

      assert Lightning.Invocation.dataclip_body_for_reading(run.dataclip) == %{}
    end

    test "with an existing dataclip reuses it as the input", %{
      editor: editor,
      path: path,
      project: project,
      records: records
    } do
      dataclip = insert(:dataclip, project: project, name: "sample")

      conn =
        post(editor, path, %{
          "job_id" => records.first.id,
          "dataclip_id" => dataclip.id
        })

      assert conn.status == 201
      {work_order, run} = created_run(conn)
      assert work_order.dataclip_id == dataclip.id
      assert run.dataclip_id == dataclip.id
    end

    test "from a chosen step starts the run at that job, so earlier jobs don't run",
         %{editor: editor, path: path, records: records} do
      conn =
        post(editor, path, %{
          "job_id" => records.second.id,
          "body" => %{"from" => "middle"}
        })

      assert conn.status == 201
      {_work_order, run} = created_run(conn)
      assert run.starting_job_id == records.second.id
      assert run.starting_trigger_id == nil
    end

    test "runs the workflow as last saved", %{
      editor: editor,
      path: path,
      records: records
    } do
      conn = post(editor, path, %{"job_id" => records.first.id})
      {_work_order, run} = created_run(conn)

      snapshot = Lightning.Workflows.Snapshot.get_current_for(records.workflow)
      assert run.snapshot_id == snapshot.id
    end
  end

  describe "refusals" do
    test "a body that names its start or input wrongly is 422 with every problem",
         %{editor: editor, path: path, project: project, records: records} do
      wiped =
        insert(:dataclip,
          project: project,
          wiped_at: DateTime.utc_now() |> DateTime.truncate(:second)
        )

      elsewhere = insert(:dataclip)
      other_job = insert(:job)

      for {body, entries} <- [
            {%{},
             [
               %{
                 "pointer" => "#/job_id",
                 "code" => "required",
                 "detail" => "send job_id or trigger_id"
               }
             ]},
            {%{"job_id" => records.first.id, "trigger_id" => records.trigger.id},
             [
               %{
                 "pointer" => "#/trigger_id",
                 "code" => "exclusive",
                 "detail" => "send job_id or trigger_id, not both"
               }
             ]},
            {%{"job_id" => other_job.id},
             [
               %{
                 "pointer" => "#/job_id",
                 "code" => "not_found",
                 "detail" => "is not in this workflow"
               }
             ]},
            {%{"job_id" => "nope"},
             [not_a_uuid_entry(%{"pointer" => "#/job_id"})]},
            {%{
               "job_id" => records.first.id,
               "dataclip_id" => wiped.id,
               "body" => %{}
             },
             [
               %{
                 "pointer" => "#/body",
                 "code" => "exclusive",
                 "detail" => "send dataclip_id or body, not both"
               }
             ]},
            {%{"job_id" => records.first.id, "dataclip_id" => wiped.id},
             [
               %{
                 "pointer" => "#/dataclip_id",
                 "code" => "dataclip_wiped",
                 "detail" => "has been wiped"
               }
             ]},
            {%{"job_id" => records.first.id, "dataclip_id" => elsewhere.id},
             [
               %{
                 "pointer" => "#/dataclip_id",
                 "code" => "not_found",
                 "detail" => "names nothing you can see"
               }
             ]},
            {%{"job_id" => records.first.id, "body" => [1]},
             [
               %{
                 "pointer" => "#/body",
                 "code" => "type",
                 "detail" => "is invalid"
               }
             ]},
            {%{"job_id" => records.first.id, "extra" => 1},
             [
               %{
                 "pointer" => "#/extra",
                 "code" => "unknown_key",
                 "detail" => "is not accepted"
               }
             ]}
          ] do
        editor
        |> post(path, body)
        |> assert_problem(422, :invalid, entries)
      end

      assert Repo.aggregate(WorkOrder, :count) == 0
    end

    test "a run limit refuses the run and saves no work order", %{
      editor: editor,
      path: path,
      records: records
    } do
      for {reason, status, code} <- [
            {:too_many_runs, 429, :too_many_runs},
            {:runs_hard_limit, 402, :exceeds_limit},
            {:unknown_future_reason, 402, :exceeds_limit}
          ] do
        Mox.stub(Lightning.Extensions.MockUsageLimiter, :limit_action, fn _, _ ->
          {:error, reason, %Lightning.Extensions.Message{text: "nope"}}
        end)

        editor
        |> post(path, %{"job_id" => records.first.id})
        |> assert_problem(status, code, [])
      end

      assert Repo.aggregate(WorkOrder, :count) == 0
    end
  end

  describe "who may reach it" do
    test "anyone below editor, the service account and strangers get the same 403, and an editor 404 or 400",
         %{editor: editor, conn: conn, project: project, records: records} do
      unknown = Ecto.UUID.generate()
      wf = records.workflow.id
      body = %{"job_id" => records.first.id}

      refused =
        for {_label, caller} <- refused_callers(conn, project),
            path <- [
              "/api/projects/#{project.id}/workflows/#{wf}/work_orders",
              "/api/projects/#{project.id}/workflows/#{unknown}/work_orders",
              "/api/projects/#{project.id}/workflows/nope/work_orders"
            ],
            do: {caller, path, 403, :forbidden, []}

      for {caller, path, status, code, entries} <-
            refused ++
              [
                {editor,
                 "/api/projects/#{project.id}/workflows/#{unknown}/work_orders",
                 404, :not_found, []},
                {editor,
                 "/api/projects/#{project.id}/workflows/nope/work_orders", 400,
                 :invalid_parameter,
                 [not_a_uuid_entry(%{"path" => "workflow_id"})]}
              ] do
        caller |> post(path, body) |> assert_problem(status, code, entries)
      end
    end

    test "a project scheduled for deletion is 409", %{
      editor: editor,
      path: path,
      project: project,
      records: records
    } do
      project
      |> Ecto.Changeset.change(
        scheduled_deletion: DateTime.utc_now() |> DateTime.truncate(:second)
      )
      |> Repo.update!()

      editor
      |> post(path, %{"job_id" => records.first.id})
      |> assert_problem(409, :scheduled_for_deletion, [])
    end
  end
end
