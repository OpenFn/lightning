defmodule LightningWeb.API.Workflows.TogglingTest do
  use LightningWeb.ConnCase, async: true

  import Ecto.Query
  import LightningWeb.API.ProblemHelpers
  import Lightning.Factories

  alias Lightning.Auditing.Audit
  alias Lightning.Extensions.Message
  alias Lightning.Workflows.Presence
  alias Lightning.Workflows.Workflow
  alias Lightning.Workflows.WorkflowRelease

  @moduletag api_version: "2026-12-01"

  setup [:assign_bearer_for_api, :create_project_for_current_user]

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  defp workflow_with_trigger(project, state, enabled?) do
    trigger = build(:trigger, type: :webhook, enabled: enabled?)
    job = build(:job)

    build(:workflow, project: project, state: state)
    |> with_trigger(trigger)
    |> with_job(job)
    |> with_edge({trigger, job}, condition_type: :always)
    |> insert()
  end

  # What the workflow list gives for the workflow, with its triggers, jobs and
  # edges: the record enable and disable answer with.
  defp as_listed(conn, workflow) do
    body =
      conn
      |> get(
        ~p"/api/projects/#{workflow.project_id}/workflows?include=triggers,jobs,edges"
      )
      |> json_response(200)

    %{
      "data" => Enum.find(body["data"], &(&1["id"] == workflow.id)),
      "included" => body["included"]
    }
  end

  defp stored(workflow),
    do: Repo.preload(Repo.reload!(workflow), :triggers, force: true)

  defp releases(workflow),
    do: Repo.all(from r in WorkflowRelease, where: r.workflow_id == ^workflow.id)

  defp audit_events(workflow),
    do:
      Repo.all(
        from a in Audit,
          where: a.item_id == ^workflow.id,
          order_by: a.event,
          select: a.event
      )

  describe "turning a workflow on" do
    test "makes it live with every trigger enabled, records a release and an audit event, and answers the workflow as the list gives it",
         %{conn: conn, project: project, user: user} do
      workflow = workflow_with_trigger(project, :draft, false)

      body =
        conn
        |> post(~p"/api/projects/#{project}/workflows/#{workflow}/enable")
        |> json_response(200)

      assert %{state: :live, triggers: [%{enabled: true}]} = stored(workflow)
      assert body == as_listed(conn, workflow)

      assert [%{kind: :go_live, published_by_id: published_by}] =
               releases(workflow)

      assert published_by == user.id
      assert audit_events(workflow) == ["enabled", "snapshot_created"]
    end

    test "answers a live workflow with every trigger enabled as it is, writing nothing",
         %{conn: conn, project: project} do
      workflow = workflow_with_trigger(project, :live, true)
      before = stored(workflow)

      body =
        conn
        |> post(~p"/api/projects/#{project}/workflows/#{workflow}/enable")
        |> json_response(200)

      assert stored(workflow) == before
      assert body == as_listed(conn, workflow)
      assert releases(workflow) == []
      assert audit_events(workflow) == []
    end

    test "is refused 402 when the plan's limit is reached, and changes nothing",
         %{conn: conn, project: project} do
      workflow = workflow_with_trigger(project, :draft, false)
      before = stored(workflow)

      # The limiter picks its own reasons; every one but the run and request
      # limits is the plan's.
      for reason <- [:exceeds_limit, :too_many_workflows] do
        Mox.stub(
          Lightning.Extensions.MockUsageLimiter,
          :limit_action,
          fn %{type: :activate_workflow}, _context ->
            {:error, reason, %Message{text: "upgrade"}}
          end
        )

        conn
        |> post(~p"/api/projects/#{project}/workflows/#{workflow}/enable")
        |> assert_problem(402, :exceeds_limit, [])

        assert stored(workflow) == before
      end
    end

    test "goes ahead while the workflow is open in the editor, as the workflow list's toggle does",
         %{conn: conn, project: project} do
      workflow = workflow_with_trigger(project, :draft, false)
      Presence.track_user_presence(insert(:user), workflow, self())

      conn
      |> post(~p"/api/projects/#{project}/workflows/#{workflow}/enable")
      |> json_response(200)

      assert %{state: :live, triggers: [%{enabled: true}]} = stored(workflow)
    end
  end

  describe "turning a workflow off" do
    test "makes it a draft with every trigger disabled, records an audit event, and answers the workflow as the list gives it",
         %{conn: conn, project: project} do
      workflow = workflow_with_trigger(project, :live, true)

      body =
        conn
        |> post(~p"/api/projects/#{project}/workflows/#{workflow}/disable")
        |> json_response(200)

      assert %{state: :draft, triggers: [%{enabled: false}]} = stored(workflow)
      assert body == as_listed(conn, workflow)
      assert releases(workflow) == []
      assert audit_events(workflow) == ["disabled", "snapshot_created"]
    end

    test "answers a draft with every trigger disabled as it is, writing nothing",
         %{conn: conn, project: project} do
      workflow = workflow_with_trigger(project, :draft, false)
      before = stored(workflow)

      body =
        conn
        |> post(~p"/api/projects/#{project}/workflows/#{workflow}/disable")
        |> json_response(200)

      assert stored(workflow) == before
      assert body == as_listed(conn, workflow)
      assert audit_events(workflow) == []
    end
  end

  describe "stale writes" do
    test "turning on a workflow another request changed mid-write is 409 concurrent_edit, and leaves it as the other request left it",
         %{conn: conn, project: project} do
      workflow = workflow_with_trigger(project, :draft, false)
      Lightning.RaceHelpers.bump_workflow_lock_mid_save(workflow.id)

      conn
      |> post(~p"/api/projects/#{project}/workflows/#{workflow}/enable")
      |> assert_problem(409, :concurrent_edit, [])

      assert %Workflow{
               state: :draft,
               lock_version: 1,
               triggers: [%{enabled: false}]
             } =
               stored(workflow)
    end
  end
end
