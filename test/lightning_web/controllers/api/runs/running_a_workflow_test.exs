defmodule LightningWeb.API.Runs.RunningAWorkflowTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.ServiceAccountHelpers, only: [with_service_account: 2]

  import Ecto.Query

  alias Lightning.Repo
  alias Lightning.WorkOrder

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  setup [:assign_bearer_for_api, :create_project_for_current_user]

  # A webhook trigger leading to `first`, which leads to `second`.
  setup %{project: project} do
    workflow = insert(:simple_workflow, project: project)
    [first] = workflow.jobs
    [trigger] = workflow.triggers

    second = insert(:job, workflow: workflow, name: "second")

    insert(:edge,
      workflow: workflow,
      source_job: first,
      target_job: second,
      condition_type: :on_job_success
    )

    workflow = with_snapshot(Repo.reload!(workflow))

    %{workflow: workflow, first: first, second: second, trigger: trigger}
  end

  defp run_path(project, workflow),
    do: ~p"/api/projects/#{project}/workflows/#{workflow}/work_orders"

  defp body_of(dataclip) do
    Repo.one(
      from d in Lightning.Invocation.Dataclip,
        where: d.id == ^dataclip.id,
        select: d.body
    )
  end

  defp started(conn) do
    body = json_response(conn, 201)
    work_order_id = body["data"]["id"]

    work_order =
      WorkOrder
      |> Repo.get!(work_order_id)
      |> Repo.preload(runs: :dataclip)

    {body, work_order}
  end

  describe "running a workflow" do
    test "from its trigger, with a new input, answers the work order and its run",
         %{conn: conn, project: project, workflow: workflow} = context do
      conn =
        post(conn, run_path(project, workflow), %{
          trigger_id: context.trigger.id,
          body: %{"patient" => %{"id" => 7}}
        })

      {body, %{runs: [run]} = work_order} = started(conn)

      assert body == %{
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

      assert get_resp_header(conn, "x-meta-work-order-id") == [work_order.id]
      assert get_resp_header(conn, "x-meta-run-id") == [run.id]
      assert run.starting_job_id == context.first.id
      assert run.created_by_id == context.user.id
      assert body_of(run.dataclip) == %{"patient" => %{"id" => 7}}
      assert run.dataclip.type == :saved_input
    end

    test "with no input runs on an empty object", %{
      conn: conn,
      project: project,
      workflow: workflow,
      first: first
    } do
      {_body, %{runs: [run]}} =
        conn
        |> post(run_path(project, workflow), %{job_id: first.id})
        |> started()

      assert body_of(run.dataclip) == %{}
    end

    test "with an existing dataclip reuses it", %{
      conn: conn,
      project: project,
      workflow: workflow,
      first: first
    } do
      dataclip = insert(:dataclip, project: project, body: %{"x" => 1})

      {_body, %{runs: [run]} = work_order} =
        conn
        |> post(run_path(project, workflow), %{
          job_id: first.id,
          dataclip_id: dataclip.id
        })
        |> started()

      assert run.dataclip_id == dataclip.id
      assert work_order.dataclip_id == dataclip.id
    end

    test "from a chosen step starts there, so earlier steps don't run", %{
      conn: conn,
      project: project,
      workflow: workflow,
      second: second
    } do
      {_body, %{runs: [run]}} =
        conn
        |> post(run_path(project, workflow), %{job_id: second.id, body: %{}})
        |> started()

      assert run.starting_job_id == second.id
      assert run.starting_trigger_id == nil
      assert Repo.preload(run, :steps).steps == []
    end
  end

  describe "refusals" do
    test "a body that doesn't say where to start or what to run on is 422 with every problem",
         %{conn: conn, project: project, workflow: workflow} = context do
      other_project_clip = insert(:dataclip)

      wiped =
        insert(:dataclip,
          project: project,
          body: nil,
          wiped_at: DateTime.utc_now()
        )

      for {body, entries} <- [
            {%{},
             [
               %{
                 "pointer" => "#/job_id",
                 "code" => "required",
                 "detail" => "send job_id or trigger_id"
               }
             ]},
            {%{job_id: context.first.id, trigger_id: context.trigger.id},
             [
               %{
                 "pointer" => "#/trigger_id",
                 "code" => "exclusive",
                 "detail" => "can't be sent with job_id"
               }
             ]},
            {%{job_id: Ecto.UUID.generate()},
             [
               %{
                 "pointer" => "#/job_id",
                 "code" => "not_found",
                 "detail" => "is not a job of this workflow"
               }
             ]},
            {%{trigger_id: Ecto.UUID.generate()},
             [
               %{
                 "pointer" => "#/trigger_id",
                 "code" => "not_found",
                 "detail" =>
                   "is not a trigger of this workflow that leads to a job"
               }
             ]},
            {%{
               job_id: context.first.id,
               dataclip_id: wiped.id,
               body: %{}
             },
             [
               %{
                 "pointer" => "#/body",
                 "code" => "exclusive",
                 "detail" => "can't be sent with dataclip_id"
               }
             ]},
            {%{job_id: context.first.id, dataclip_id: wiped.id},
             [
               %{
                 "pointer" => "#/dataclip_id",
                 "code" => "dataclip_wiped",
                 "detail" => "has had its body erased"
               }
             ]},
            {%{job_id: context.first.id, dataclip_id: other_project_clip.id},
             [
               %{
                 "pointer" => "#/dataclip_id",
                 "code" => "not_found",
                 "detail" => "is not a dataclip of this project"
               }
             ]},
            {%{job_id: context.first.id, body: [1, 2]},
             [
               %{
                 "pointer" => "#/body",
                 "code" => "type",
                 "detail" => "is not an object"
               }
             ]},
            {%{job_id: context.first.id, custom_body: "{}"},
             [
               %{
                 "pointer" => "#/custom_body",
                 "code" => "unknown_key",
                 "detail" => "is not accepted"
               }
             ]}
          ] do
        conn
        |> post(run_path(project, workflow), body)
        |> assert_problem(422, :invalid, entries)
      end

      assert Repo.aggregate(WorkOrder, :count) == 0
    end

    test "run limits are 429 or 402 and start nothing", %{
      conn: conn,
      project: project,
      workflow: workflow,
      first: first
    } do
      for {reason, status, code} <- [
            {:too_many_runs, 429, :too_many_runs},
            {:runs_hard_limit, 402, :exceeds_limit}
          ] do
        Mox.stub(
          Lightning.Extensions.MockUsageLimiter,
          :limit_action,
          fn %{type: :new_run}, _context ->
            {:error, reason, %Lightning.Extensions.Message{text: "no"}}
          end
        )

        conn
        |> post(run_path(project, workflow), %{job_id: first.id})
        |> assert_problem(status, code, [])
      end

      assert Repo.aggregate(WorkOrder, :count) == 0
    end
  end

  describe "who may reach it" do
    test "viewers, strangers and the service account get the same 403 whether or not the workflow exists",
         %{conn: conn, project: project, workflow: workflow, first: first} do
      viewer = insert(:user)
      insert(:project_user, project: project, user: viewer, role: :viewer)
      stranger = insert(:user)
      {service_account, _} = with_service_account(conn, ["projects:write"])

      for caller <- [
            assign_bearer(conn, viewer),
            assign_bearer(conn, stranger),
            service_account
          ],
          workflow_id <- [workflow.id, Ecto.UUID.generate(), "not-a-uuid"] do
        caller
        |> post(run_path(project, workflow_id), %{job_id: first.id})
        |> assert_problem(403, :forbidden, [])
      end

      assert Repo.aggregate(WorkOrder, :count) == 0
    end

    test "an editor short of the project's MFA gets 403, and starts nothing",
         %{conn: conn} do
      guarded =
        insert(:project,
          requires_mfa: true,
          project_users: [%{user: insert(:user), role: :editor}]
        )

      [%{user: short_of_mfa}] =
        Repo.preload(guarded, project_users: :user).project_users

      guarded_workflow =
        insert(:simple_workflow, project: guarded) |> with_snapshot()

      [guarded_job] = guarded_workflow.jobs

      assign_bearer(conn, short_of_mfa)
      |> post(run_path(guarded, guarded_workflow), %{job_id: guarded_job.id})
      |> assert_problem(403, :forbidden, [])

      assert Repo.aggregate(WorkOrder, :count) == 0
    end

    test "a project scheduled for deletion is 409", %{
      conn: conn,
      project: project,
      workflow: workflow,
      first: first
    } do
      project
      |> Ecto.Changeset.change(scheduled_deletion: DateTime.utc_now(:second))
      |> Repo.update!()

      conn
      |> post(run_path(project, workflow), %{job_id: first.id})
      |> assert_problem(409, :scheduled_for_deletion, [])
    end

    test "a service account token without projects:write is refused for its scope",
         %{conn: conn, project: project, workflow: workflow, first: first} do
      {service_account, _} = with_service_account(conn, ["users:read"])

      service_account
      |> post(run_path(project, workflow), %{job_id: first.id})
      |> assert_refused_for_scope("projects:write")
    end

    test "an editor hears 404 for an unknown workflow and 400 for a malformed id",
         %{conn: conn, project: project} do
      conn
      |> post(run_path(project, Ecto.UUID.generate()), %{})
      |> assert_problem(404, :not_found, [])

      conn
      |> post(run_path(project, "not-a-uuid"), %{})
      |> assert_problem(400, :invalid_parameter, [
        not_a_uuid_entry(%{"path" => "workflow_id"})
      ])
    end
  end
end
