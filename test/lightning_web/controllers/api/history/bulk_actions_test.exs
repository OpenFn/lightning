defmodule LightningWeb.API.History.BulkActionsTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.ServiceAccountHelpers, only: [with_service_account: 2]

  import Ecto.Query

  alias Lightning.Repo
  alias Lightning.Run

  setup %{conn: conn} do
    Mox.stub(Lightning.Extensions.MockUsageLimiter, :limit_action, fn _, _ ->
      :ok
    end)

    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  setup [:assign_bearer_for_api, :create_project_for_current_user]

  defp workflow_in(project) do
    [job_a, job_b] = build_list(2, :job)
    trigger = build(:trigger, type: :webhook)

    workflow =
      build(:workflow, project: project)
      |> with_job(job_a)
      |> with_job(job_b)
      |> with_trigger(trigger)
      |> with_edge({trigger, job_a})
      |> with_edge({job_a, job_b})
      |> insert()

    {:ok, snapshot} = Lightning.Workflows.Snapshot.create(workflow)

    %{
      workflow: workflow,
      snapshot: snapshot,
      trigger: Repo.reload!(trigger),
      jobs: Repo.reload!([job_a, job_b])
    }
  end

  # A work order whose one run ran both jobs, and failed in the second.
  defp failed_work_order(
         %{
           workflow: workflow,
           snapshot: snapshot,
           trigger: trigger,
           jobs: [a, b]
         },
         input \\ nil
       ) do
    input = input || insert(:dataclip, project: workflow.project)
    middle = insert(:dataclip, project: workflow.project)

    insert(:workorder,
      workflow: workflow,
      trigger: trigger,
      dataclip: input,
      snapshot: snapshot,
      state: :failed,
      runs: [
        %{
          state: :failed,
          dataclip: input,
          starting_trigger: trigger,
          snapshot: snapshot,
          steps: [
            insert(:step,
              job: a,
              input_dataclip: input,
              output_dataclip: middle
            ),
            insert(:step, job: b, input_dataclip: middle, exit_reason: "fail")
          ]
        }
      ]
    )
  end

  defp runs_of(work_order),
    do: Repo.all(from r in Run, where: r.work_order_id == ^work_order.id)

  describe "retrying many work orders" do
    test "retries each by id from the start, skipping and reporting one whose input was erased",
         %{conn: conn, project: project} do
      flow = workflow_in(project)
      kept = failed_work_order(flow)

      erased =
        failed_work_order(
          flow,
          insert(:dataclip,
            project: project,
            body: nil,
            wiped_at: DateTime.utc_now() |> DateTime.truncate(:second)
          )
        )

      assert conn
             |> post(~p"/api/projects/#{project.id}/work_orders/retries", %{
               "work_order_ids" => [kept.id, erased.id]
             })
             |> json_response(202) == %{"enqueued" => 1, "discarded" => 1}

      assert length(runs_of(kept)) == 2
      assert length(runs_of(erased)) == 1
    end

    test "retries what the filter matches, from a chosen step", %{
      conn: conn,
      project: project
    } do
      %{jobs: [_a, job_b]} = flow = workflow_in(project)
      failed = failed_work_order(flow)

      succeeded =
        insert(:workorder,
          workflow: flow.workflow,
          trigger: flow.trigger,
          dataclip: build(:dataclip),
          state: :success
        )

      assert conn
             |> post(~p"/api/projects/#{project.id}/work_orders/retries", %{
               "filter" => %{"state" => ["failed"]},
               "job_id" => job_b.id
             })
             |> json_response(202) == %{"enqueued" => 1, "discarded" => 0}

      assert [_old, retry] =
               failed |> runs_of() |> Enum.sort_by(& &1.inserted_at, DateTime)

      assert retry.starting_job_id == job_b.id
      assert runs_of(succeeded) == []
    end

    test "in a project that keeps no data, all are skipped", %{
      conn: conn,
      user: user
    } do
      project =
        insert(:project,
          retention_policy: :erase_all,
          project_users: [%{user: user, role: :editor}]
        )

      flow = workflow_in(project)

      ids =
        for _ <- 1..2 do
          failed_work_order(
            flow,
            insert(:dataclip,
              project: project,
              body: nil,
              wiped_at: DateTime.utc_now() |> DateTime.truncate(:second)
            )
          ).id
        end

      assert conn
             |> post(~p"/api/projects/#{project.id}/work_orders/retries", %{
               "work_order_ids" => ids
             })
             |> json_response(202) == %{"enqueued" => 0, "discarded" => 2}
    end

    test "work orders in another project are left out", %{
      conn: conn,
      project: project
    } do
      other = failed_work_order(workflow_in(insert(:project)))

      assert conn
             |> post(~p"/api/projects/#{project.id}/work_orders/retries", %{
               "work_order_ids" => [other.id]
             })
             |> json_response(202) == %{"enqueued" => 0, "discarded" => 0}

      assert length(runs_of(other)) == 1
    end

    test "refuses a body that names no set, or both, or bad ids", %{
      conn: conn,
      project: project
    } do
      %{jobs: [job_a, _]} = flow = workflow_in(project)
      other_flow = workflow_in(project)
      wo = failed_work_order(flow)
      other_wo = failed_work_order(other_flow)
      path = ~p"/api/projects/#{project.id}/work_orders/retries"

      for {body, entries} <- [
            {%{},
             [
               %{
                 "pointer" => "#/work_order_ids",
                 "code" => "required",
                 "detail" => "send filter or work_order_ids"
               }
             ]},
            {%{"filter" => %{}, "work_order_ids" => []},
             [
               %{
                 "pointer" => "#/work_order_ids",
                 "code" => "exclusive",
                 "detail" => "can't be sent with filter"
               }
             ]},
            {%{"work_order_ids" => ["nope"], "job_id" => "nope"},
             [
               %{
                 "pointer" => "#/work_order_ids/0",
                 "code" => "type",
                 "detail" => "is not a UUID"
               },
               %{
                 "pointer" => "#/job_id",
                 "code" => "type",
                 "detail" => "is not a UUID"
               }
             ]},
            {%{"filter" => %{"state" => "sideways"}},
             [
               %{
                 "pointer" => "#/filter/state",
                 "code" => "not_allowed",
                 "detail" => "has an invalid entry"
               }
             ]},
            {%{"work_order_ids" => [wo.id, other_wo.id], "job_id" => job_a.id},
             [
               %{
                 "pointer" => "#/job_id",
                 "code" => "mismatch",
                 "detail" => "every work order must be from the job's workflow"
               }
             ]},
            {%{"work_order_ids" => [wo.id], "job_id" => Ecto.UUID.generate()},
             [
               %{
                 "pointer" => "#/job_id",
                 "code" => "not_found",
                 "detail" => "is not a job in this project"
               }
             ]}
          ] do
        conn |> post(path, body) |> assert_problem(422, :invalid, entries)
      end
    end
  end

  describe "cancelling many work orders" do
    test "cancels only the runs no worker has started", %{
      conn: conn,
      project: project
    } do
      flow = workflow_in(project)

      waiting =
        insert(:workorder,
          workflow: flow.workflow,
          trigger: flow.trigger,
          dataclip: build(:dataclip),
          state: :pending,
          runs: [
            %{
              state: :available,
              dataclip: build(:dataclip),
              starting_trigger: flow.trigger
            }
          ]
        )

      started =
        insert(:workorder,
          workflow: flow.workflow,
          trigger: flow.trigger,
          dataclip: build(:dataclip),
          state: :running,
          runs: [
            %{
              state: :started,
              dataclip: build(:dataclip),
              starting_trigger: flow.trigger,
              started_at: DateTime.utc_now()
            }
          ]
        )

      assert conn
             |> post(
               ~p"/api/projects/#{project.id}/work_orders/cancellations",
               %{"filter" => %{}}
             )
             |> json_response(202) == %{"cancelled" => 1}

      assert [%{state: :cancelled}] = runs_of(waiting)
      assert [%{state: :started}] = runs_of(started)
    end

    test "takes ids, and refuses job_id", %{conn: conn, project: project} do
      path = ~p"/api/projects/#{project.id}/work_orders/cancellations"

      assert conn
             |> post(path, %{"work_order_ids" => [Ecto.UUID.generate()]})
             |> json_response(202) == %{"cancelled" => 0}

      conn
      |> post(path, %{"filter" => %{}, "job_id" => Ecto.UUID.generate()})
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/job_id",
          "code" => "unknown_key",
          "detail" => "is not accepted"
        }
      ])
    end
  end

  describe "who may act" do
    @tag role: :viewer
    test "a viewer, a stranger, the service account and an unmet MFA are refused",
         %{conn: viewer, project: project} do
      stranger = assign_bearer(viewer, insert(:user))
      {service_account, _} = with_service_account(viewer, ["projects:write"])
      editor = insert(:user)

      guarded =
        insert(:project,
          requires_mfa: true,
          project_users: [%{user: editor, role: :editor}]
        )

      short_of_mfa = assign_bearer(viewer, editor)
      unknown = Ecto.UUID.generate()

      for action <- ["retries", "cancellations"],
          {caller, project_id} <- [
            {viewer, project.id},
            {stranger, project.id},
            {stranger, unknown},
            {stranger, "nope"},
            {service_account, project.id},
            {service_account, unknown},
            {short_of_mfa, guarded.id}
          ] do
        caller
        |> post("/api/projects/#{project_id}/work_orders/#{action}", %{
          "filter" => %{}
        })
        |> assert_problem(403, :forbidden, [])
      end
    end

    test "an editor hears 403 for a project that doesn't exist, as for one they can't see",
         %{conn: conn} do
      conn
      |> post(~p"/api/projects/#{Ecto.UUID.generate()}/work_orders/retries", %{
        "filter" => %{}
      })
      |> assert_problem(403, :forbidden, [])
    end
  end
end
