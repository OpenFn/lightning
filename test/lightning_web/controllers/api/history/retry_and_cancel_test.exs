defmodule LightningWeb.API.History.RetryAndCancelTest do
  @moduledoc """
  HISTORY-04: an editor can retry many work orders at once, and
  HISTORY-05: an editor can cancel many work orders at once.
  """
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers, only: [with_service_account: 2]

  alias Lightning.Repo
  import Ecto.Query, only: [from: 2]

  alias Lightning.Run

  setup %{conn: conn} do
    Mox.stub(Lightning.Extensions.MockUsageLimiter, :limit_action, fn _action,
                                                                      _ctx ->
      :ok
    end)

    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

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

  # A failed work order whose run went through both jobs.
  defp failed_work_order(
         %{
           workflow: workflow,
           snapshot: snapshot,
           trigger: trigger,
           jobs: [a, b]
         },
         attrs \\ []
       ) do
    input = Keyword.get_lazy(attrs, :dataclip, fn -> insert(:dataclip) end)
    middle = insert(:dataclip)

    insert(:workorder,
      workflow: workflow,
      trigger: trigger,
      dataclip: input,
      snapshot: snapshot,
      state: Keyword.get(attrs, :state, :failed),
      runs: [
        %{
          state: Keyword.get(attrs, :run_state, :failed),
          dataclip: input,
          starting_trigger: trigger,
          snapshot: snapshot,
          steps: [
            insert(:step,
              job: a,
              input_dataclip: input,
              output_dataclip: middle
            ),
            insert(:step,
              job: b,
              input_dataclip: middle,
              output_dataclip: build(:dataclip)
            )
          ]
        }
      ]
    )
  end

  defp retries(conn, project, body),
    do: post(conn, ~p"/api/projects/#{project}/work_orders/retries", body)

  defp cancellations(conn, project, body),
    do: post(conn, ~p"/api/projects/#{project}/work_orders/cancellations", body)

  defp runs_of(work_order),
    do: Repo.all(from r in Run, where: r.work_order_id == ^work_order.id)

  describe "retrying many work orders" do
    setup [:assign_bearer_for_api, :create_project_for_current_user]

    test "an editor retries chosen work orders from the start", %{
      conn: conn,
      project: project
    } do
      flow = workflow_in(project)
      one = failed_work_order(flow)
      two = failed_work_order(flow)

      assert conn
             |> retries(project, %{work_order_ids: [one.id, two.id]})
             |> json_response(202) == %{"enqueued" => 2, "discarded" => 0}

      # Oban runs inline in tests, so each work order now has a second run.
      assert length(runs_of(one)) == 2
      assert length(runs_of(two)) == 2
    end

    test "an editor retries every work order a filter matches", %{
      conn: conn,
      project: project
    } do
      flow = workflow_in(project)
      failed = failed_work_order(flow)
      succeeded = failed_work_order(flow, state: :success, run_state: :success)

      assert conn
             |> retries(project, %{filter: %{state: "failed"}})
             |> json_response(202) == %{"enqueued" => 1, "discarded" => 0}

      assert length(runs_of(failed)) == 2
      assert length(runs_of(succeeded)) == 1
    end

    test "an editor retries from a chosen step's job", %{
      conn: conn,
      project: project
    } do
      %{jobs: [_a, b]} = flow = workflow_in(project)
      work_order = failed_work_order(flow)

      assert conn
             |> retries(project, %{work_order_ids: [work_order.id], job_id: b.id})
             |> json_response(202) == %{"enqueued" => 1, "discarded" => 0}

      assert Repo.get_by(Run,
               work_order_id: work_order.id,
               starting_job_id: b.id
             )
    end

    test "work orders whose input was erased are skipped and reported", %{
      conn: conn,
      project: project
    } do
      flow = workflow_in(project)
      kept = failed_work_order(flow)

      erased =
        failed_work_order(flow,
          dataclip: insert(:dataclip, body: nil, wiped_at: DateTime.utc_now())
        )

      assert conn
             |> retries(project, %{work_order_ids: [kept.id, erased.id]})
             |> json_response(202) == %{"enqueued" => 1, "discarded" => 1}

      assert length(runs_of(erased)) == 1
    end

    test "in a project that keeps no inputs or outputs, all are skipped", %{
      conn: conn,
      project: project
    } do
      project =
        project
        |> Ecto.Changeset.change(retention_policy: :erase_all)
        |> Repo.update!()

      flow = workflow_in(project)

      work_orders =
        for _ <- 1..2,
            do:
              failed_work_order(flow,
                dataclip:
                  insert(:dataclip, body: nil, wiped_at: DateTime.utc_now())
              )

      assert conn
             |> retries(project, %{
               work_order_ids: Enum.map(work_orders, & &1.id)
             })
             |> json_response(202) == %{"enqueued" => 0, "discarded" => 2}
    end

    test "a job from another workflow is a mismatch", %{
      conn: conn,
      project: project
    } do
      work_order = failed_work_order(workflow_in(project))
      %{jobs: [other_job, _]} = workflow_in(project)

      conn
      |> retries(project, %{
        work_order_ids: [work_order.id],
        job_id: other_job.id
      })
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/job_id",
          "code" => "mismatch",
          "detail" => "is not in the workflow of every work order"
        }
      ])
    end

    test "every problem with the body is reported together", %{
      conn: conn,
      project: project
    } do
      conn
      |> retries(project, %{filter: %{}, work_order_ids: [], extra: 1})
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/extra",
          "code" => "unknown_key",
          "detail" => "is not accepted"
        },
        %{
          "pointer" => "#/work_order_ids",
          "code" => "exclusive",
          "detail" => "send filter or work_order_ids, not both"
        }
      ])

      conn
      |> retries(project, %{})
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/filter",
          "code" => "required",
          "detail" => "send filter or work_order_ids"
        }
      ])

      conn
      |> retries(project, %{work_order_ids: ["nope"], job_id: "nope"})
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/work_order_ids/0",
          "code" => "type",
          "detail" => "is not a UUID"
        },
        %{"pointer" => "#/job_id", "code" => "type", "detail" => "is not a UUID"}
      ])

      conn
      |> retries(project, %{
        work_order_ids: Enum.map(1..101, fn _ -> Ecto.UUID.generate() end)
      })
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/work_order_ids",
          "code" => "too_long",
          "detail" => "should have at most 100 item(s)"
        }
      ])
    end

    @tag role: :viewer
    test "a viewer is refused before the body is read", %{
      conn: conn,
      project: project
    } do
      conn |> retries(project, %{}) |> assert_problem(403, :forbidden)
    end

    test "a stranger is refused whether or not the project exists", %{
      conn: conn,
      project: project
    } do
      stranger = assign_bearer(conn, insert(:user))

      for id <- [project.id, Ecto.UUID.generate()] do
        stranger
        |> post("/api/projects/#{id}/work_orders/retries", %{})
        |> assert_problem(403, :forbidden)
      end
    end

    test "the service account is refused", %{conn: conn, project: project} do
      {service_account, _account} =
        with_service_account(conn, ["projects:write"])

      service_account |> retries(project, %{}) |> assert_problem(403, :forbidden)
    end

    test "a project scheduled for deletion is refused", %{conn: conn, user: user} do
      project =
        insert(:project,
          scheduled_deletion: DateTime.utc_now(),
          project_users: [%{user: user, role: :owner}]
        )

      conn
      |> retries(project, %{})
      |> assert_problem(409, :scheduled_for_deletion)
    end
  end

  describe "cancelling many work orders" do
    setup [:assign_bearer_for_api, :create_project_for_current_user]

    test "only runs not yet started are cancelled", %{
      conn: conn,
      project: project
    } do
      flow = workflow_in(project)
      waiting = failed_work_order(flow, state: :pending, run_state: :available)
      started = failed_work_order(flow, state: :running, run_state: :started)

      assert conn
             |> cancellations(project, %{
               work_order_ids: [waiting.id, started.id]
             })
             |> json_response(202) == %{"cancelled" => 1}

      assert [%{state: :cancelled}] = runs_of(waiting)
      assert [%{state: :started}] = runs_of(started)
    end

    test "a filter cancels what it matches now", %{conn: conn, project: project} do
      flow = workflow_in(project)
      waiting = failed_work_order(flow, state: :pending, run_state: :available)

      assert conn
             |> cancellations(project, %{filter: %{state: "pending"}})
             |> json_response(202) == %{"cancelled" => 1}

      assert [%{state: :cancelled}] = runs_of(waiting)
    end

    test "work orders of another project are left alone", %{
      conn: conn,
      project: project
    } do
      theirs =
        failed_work_order(workflow_in(insert(:project)), run_state: :available)

      assert conn
             |> cancellations(project, %{work_order_ids: [theirs.id]})
             |> json_response(202) == %{"cancelled" => 0}

      assert [%{state: :available}] = runs_of(theirs)
    end

    @tag role: :viewer
    test "a viewer is refused", %{conn: conn, project: project} do
      conn |> cancellations(project, %{}) |> assert_problem(403, :forbidden)
    end

    test "the service account is refused", %{conn: conn, project: project} do
      {service_account, _account} =
        with_service_account(conn, ["projects:write"])

      service_account
      |> cancellations(project, %{})
      |> assert_problem(403, :forbidden)
    end
  end
end
