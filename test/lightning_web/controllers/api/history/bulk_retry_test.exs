defmodule LightningWeb.API.History.BulkRetryTest do
  @moduledoc "HISTORY-04: Editor can retry many work orders at once."
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiReadHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers, only: [with_service_account: 2]

  alias Lightning.Extensions.MockUsageLimiter
  alias Lightning.Repo

  setup %{conn: conn} do
    Mox.stub(MockUsageLimiter, :limit_action, fn _action, _ctx -> :ok end)

    editor = insert(:user)

    [job_a, job_b] = jobs = build_list(2, :job)
    trigger = build(:trigger, type: :webhook)

    project = insert(:project, project_users: [%{user: editor, role: :editor}])

    workflow =
      build(:workflow, project: project)
      |> with_job(job_a)
      |> with_job(job_b)
      |> with_trigger(trigger)
      |> with_edge({trigger, job_a})
      |> with_edge({job_a, job_b})
      |> insert()

    {:ok, snapshot} = Lightning.Workflows.Snapshot.create(workflow)

    conn =
      conn
      |> put_req_header("accept", "application/json")
      |> assign_bearer(editor)

    {:ok,
     conn: conn,
     editor: editor,
     project: project,
     workflow: workflow,
     snapshot: snapshot,
     trigger: Repo.reload!(trigger),
     jobs: Repo.reload!(jobs)}
  end

  defp failed_work_order(ctx, opts \\ []) do
    %{
      workflow: workflow,
      trigger: trigger,
      snapshot: snapshot,
      jobs: [job_a, job_b]
    } = ctx

    input = insert(:dataclip, project: ctx.project)
    middle = insert(:dataclip, project: ctx.project)

    input =
      if opts[:wiped],
        do:
          input
          |> Ecto.Changeset.change(
            body: nil,
            wiped_at: DateTime.utc_now() |> DateTime.truncate(:second)
          )
          |> Repo.update!(),
        else: input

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
              job: job_a,
              input_dataclip: input,
              output_dataclip: middle
            ),
            insert(:step,
              job: job_b,
              input_dataclip: middle,
              output_dataclip: build(:dataclip)
            )
          ]
        }
      ]
    )
  end

  defp path(project), do: ~p"/api/projects/#{project.id}/work_orders/retries"

  test "retries the listed work orders from the start", ctx do
    a = failed_work_order(ctx)
    b = failed_work_order(ctx)

    assert ctx.conn
           |> post(path(ctx.project), %{work_order_ids: [a.id, b.id]})
           |> json_response(202) == %{"enqueued" => 2, "discarded" => 0}
  end

  test "retries what a filter matches when the request arrives", ctx do
    a = failed_work_order(ctx)
    _succeeded = insert_work_order(ctx.workflow, state: :success)

    assert ctx.conn
           |> post(path(ctx.project), %{filter: %{state: "failed"}})
           |> json_response(202) == %{"enqueued" => 1, "discarded" => 0}

    assert a
  end

  test "retries from a chosen step's job", ctx do
    a = failed_work_order(ctx)
    [_job_a, job_b] = ctx.jobs

    assert ctx.conn
           |> post(path(ctx.project), %{work_order_ids: [a.id], job_id: job_b.id})
           |> json_response(202) == %{"enqueued" => 1, "discarded" => 0}

    assert Repo.get_by(Lightning.Run,
             work_order_id: a.id,
             starting_job_id: job_b.id
           )
  end

  test "work orders whose input was erased are skipped and reported", ctx do
    kept = failed_work_order(ctx)
    erased = failed_work_order(ctx, wiped: true)

    assert ctx.conn
           |> post(path(ctx.project), %{work_order_ids: [kept.id, erased.id]})
           |> json_response(202) == %{"enqueued" => 1, "discarded" => 1}
  end

  test "in a zero persistence project every work order is skipped", ctx do
    Repo.update!(
      Ecto.Changeset.change(ctx.project, retention_policy: :erase_all)
    )

    a = failed_work_order(ctx, wiped: true)
    b = failed_work_order(ctx, wiped: true)

    assert ctx.conn
           |> post(path(ctx.project), %{work_order_ids: [a.id, b.id]})
           |> json_response(202) == %{"enqueued" => 0, "discarded" => 2}
  end

  test "ids outside the project are ignored", ctx do
    other = insert_work_order(insert(:project))

    assert ctx.conn
           |> post(path(ctx.project), %{work_order_ids: [other.id]})
           |> json_response(202) == %{"enqueued" => 0, "discarded" => 0}
  end

  test "refuses a body with both, neither, or bad selections", ctx do
    id = Ecto.UUID.generate()

    ctx.conn
    |> post(path(ctx.project), %{filter: %{}, work_order_ids: [id]})
    |> assert_problem(422, :invalid, [
      %{
        "pointer" => "#/work_order_ids",
        "code" => "exclusive",
        "detail" => "send filter or work_order_ids, not both"
      }
    ])

    ctx.conn
    |> post(path(ctx.project), %{})
    |> assert_problem(422, :invalid, [
      %{
        "pointer" => "#/filter",
        "code" => "required",
        "detail" => "send filter or work_order_ids"
      }
    ])

    body =
      ctx.conn
      |> post(path(ctx.project), %{filter: %{state: "sideways"}, extra: 1})
      |> assert_problem(422, :invalid)

    assert body["errors"] |> Enum.map(& &1["pointer"]) |> Enum.sort() ==
             ["#/extra", "#/filter/state"]

    ctx.conn
    |> post(path(ctx.project), %{
      work_order_ids: Enum.map(1..101, fn _ -> id end)
    })
    |> assert_problem(422, :invalid)
  end

  test "a job from another workflow is a mismatch; an unknown job not_found",
       ctx do
    a = failed_work_order(ctx)
    other_job = insert(:job, workflow: insert(:workflow, project: ctx.project))

    ctx.conn
    |> post(path(ctx.project), %{work_order_ids: [a.id], job_id: other_job.id})
    |> assert_problem(422, :invalid, [
      %{
        "pointer" => "#/job_id",
        "code" => "mismatch",
        "detail" => "every work order must be from the job's workflow"
      }
    ])

    ctx.conn
    |> post(path(ctx.project), %{
      work_order_ids: [a.id],
      job_id: Ecto.UUID.generate()
    })
    |> assert_problem(422, :invalid, [
      %{
        "pointer" => "#/job_id",
        "code" => "not_found",
        "detail" => "names nothing you can see"
      }
    ])
  end

  test "a viewer, a stranger and the service account are 403", ctx do
    viewer = insert(:user)
    insert(:project_user, project: ctx.project, user: viewer, role: :viewer)

    for conn <- [
          assign_bearer(ctx.conn, viewer),
          assign_bearer(ctx.conn, insert(:user))
        ] do
      conn
      |> post(path(ctx.project), %{work_order_ids: []})
      |> assert_problem(403, :forbidden)
    end

    {service_account, _account} =
      with_service_account(ctx.conn, ["projects:write"])

    service_account
    |> post(path(ctx.project), %{work_order_ids: []})
    |> assert_problem(403, :forbidden)
  end

  test "a token without the projects grant is 403 insufficient_scope", ctx do
    {service_account, _account} =
      with_service_account(ctx.conn, ["credentials:write"])

    service_account
    |> post(path(ctx.project), %{work_order_ids: []})
    |> assert_problem(403, :insufficient_scope)
  end

  test "run limits answer 429 too_many_runs", ctx do
    a = failed_work_order(ctx)

    Mox.stub(MockUsageLimiter, :limit_action, fn _action, _ctx ->
      {:error, :too_many_runs,
       %Lightning.Extensions.Message{text: "Runs limit exceeded"}}
    end)

    ctx.conn
    |> post(path(ctx.project), %{work_order_ids: [a.id]})
    |> assert_problem(429, :too_many_runs)
  end
end
