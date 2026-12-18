defmodule LightningWeb.API.Workflows.TogglingTest do
  use LightningWeb.ConnCase, async: true

  import Ecto.Query
  import LightningWeb.API.ProblemHelpers
  import Lightning.Factories
  import LightningWeb.API.SpecHelpers

  import LightningWeb.ApiWorkflowsHelpers,
    only: [
      put_enabled: 4,
      write_callers: 1,
      write_refusals: 1,
      assert_workflows_unchanged: 1
    ]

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

  # What the workflow list gives for the workflow, with its triggers: the
  # record a PUT of `enabled` answers with.
  defp as_listed(conn, workflow) do
    body =
      conn
      |> get(~p"/api/projects/#{workflow.project_id}/workflows?include=triggers")
      |> json_response(200)

    %{
      "data" => Enum.find(body["data"], &(&1["id"] == workflow.id)),
      "included" => body["included"]
    }
  end

  # Every answer is held to the spec, success and refusal alike.
  defp toggle(conn, project, workflow, enabled) do
    conn = put_enabled(conn, project.id, workflow.id, enabled)
    assert_spec_response(conn, conn.status)
    conn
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

  describe "turning a workflow on: enabled true" do
    test "makes it live with every trigger enabled, records a release and an audit event, and answers the workflow as the list gives it",
         %{conn: conn, project: project, user: user} do
      workflow = workflow_with_trigger(project, :draft, false)

      body =
        conn
        |> toggle(project, workflow, true)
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
        |> toggle(project, workflow, true)
        |> json_response(200)

      assert stored(workflow) == before
      assert body == as_listed(conn, workflow)
      assert releases(workflow) == []
      assert audit_events(workflow) == []
    end

    test "asks the plan's limit when a trigger would be enabled, whatever the state, and is refused 402 at it, changing nothing",
         %{conn: conn, project: project} do
      # A live workflow whose triggers are off is turned on by its triggers,
      # so its state alone can't decide whether the limit is asked.
      for state <- [:draft, :live],
          # The limiter picks its own reasons; every one but the run and
          # request limits is the plan's.
          reason <- [:exceeds_limit, :too_many_workflows] do
        workflow = workflow_with_trigger(project, state, false)
        before = stored(workflow)

        Mox.stub(
          Lightning.Extensions.MockUsageLimiter,
          :limit_action,
          fn %{type: :activate_workflow}, _context ->
            {:error, reason, %Message{text: "upgrade"}}
          end
        )

        conn
        |> toggle(project, workflow, true)
        |> assert_problem(402, :exceeds_limit, [])

        assert stored(workflow) == before
      end
    end

    test "a draft whose triggers are already on goes live with a release, without asking the plan's limit",
         %{conn: conn, project: project} do
      workflow = workflow_with_trigger(project, :draft, true)
      test = self()

      Mox.stub(
        Lightning.Extensions.MockUsageLimiter,
        :limit_action,
        fn action, _context ->
          send(test, {:limit_asked, action.type})
          :ok
        end
      )

      conn
      |> toggle(project, workflow, true)
      |> json_response(200)

      refute_received {:limit_asked, :activate_workflow}
      assert %{state: :live, triggers: [%{enabled: true}]} = stored(workflow)
      assert [%{kind: :go_live}] = releases(workflow)
    end

    test "goes ahead while the workflow is open in the editor, as the workflow list's toggle does",
         %{conn: conn, project: project} do
      workflow = workflow_with_trigger(project, :draft, false)
      Presence.track_user_presence(insert(:user), workflow, self())

      conn
      |> toggle(project, workflow, true)
      |> json_response(200)

      assert %{state: :live, triggers: [%{enabled: true}]} = stored(workflow)
    end
  end

  describe "turning a workflow off: enabled false" do
    test "makes it a draft with every trigger disabled, records an audit event, and answers the workflow as the list gives it",
         %{conn: conn, project: project} do
      workflow = workflow_with_trigger(project, :live, true)

      body =
        conn
        |> toggle(project, workflow, false)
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
        |> toggle(project, workflow, false)
        |> json_response(200)

      assert stored(workflow) == before
      assert body == as_listed(conn, workflow)
      assert audit_events(workflow) == []
    end
  end

  describe "the body" do
    test "takes data.id when it is the workflow's",
         %{conn: conn, project: project} do
      workflow = workflow_with_trigger(project, :draft, false)

      conn
      |> put_req_header("content-type", "application/json")
      |> put(
        ~p"/api/projects/#{project}/workflows/#{workflow}/enabled",
        Jason.encode!(%{
          data: %{
            type: "workflows",
            id: workflow.id,
            attributes: %{enabled: true}
          }
        })
      )
      |> json_response(200)

      assert %{state: :live, triggers: [%{enabled: true}]} = stored(workflow)
    end

    test "a missing enabled, or one that isn't a boolean or its string, is 422 at #/data/attributes/enabled, and changes nothing",
         %{conn: conn, project: project} do
      workflow = workflow_with_trigger(project, :draft, false)
      before = stored(workflow)
      pointer = "#/data/attributes/enabled"

      for {enabled, entry} <- [
            {:none,
             %{
               "pointer" => pointer,
               "code" => "required",
               "detail" => "can't be blank"
             }},
            {nil,
             %{
               "pointer" => pointer,
               "code" => "required",
               "detail" => "can't be blank"
             }},
            {"yes",
             %{"pointer" => pointer, "code" => "type", "detail" => "is invalid"}},
            {1,
             %{"pointer" => pointer, "code" => "type", "detail" => "is invalid"}},
            {%{},
             %{"pointer" => pointer, "code" => "type", "detail" => "is invalid"}}
          ] do
        conn
        |> toggle(project, workflow, enabled)
        |> assert_problem(422, :invalid, [entry])
      end

      assert stored(workflow) == before
    end

    test "reads enabled written as a string as the boolean it names, as the spec casts it",
         %{conn: conn, project: project} do
      workflow = workflow_with_trigger(project, :live, true)

      conn |> toggle(project, workflow, "false") |> json_response(200)
      assert %{state: :draft, triggers: [%{enabled: false}]} = stored(workflow)

      conn |> toggle(project, workflow, "true") |> json_response(200)
      assert %{state: :live, triggers: [%{enabled: true}]} = stored(workflow)
    end

    test "refuses the document's other errors with enabled's, in one 422",
         %{conn: conn, project: project} do
      workflow = workflow_with_trigger(project, :draft, false)

      conn
      |> put_req_header("content-type", "application/json")
      |> put(
        ~p"/api/projects/#{project}/workflows/#{workflow}/enabled",
        Jason.encode!(%{
          data: %{
            type: "projects",
            id: Ecto.UUID.generate(),
            attributes: %{enabled: "yes", state: "live"}
          }
        })
      )
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/data/attributes/state",
          "code" => "unknown_key",
          "detail" => "is not accepted"
        },
        %{
          "pointer" => "#/data/type",
          "code" => "not_allowed",
          "detail" => ~s(must be "workflows")
        },
        %{
          "pointer" => "#/data/id",
          "code" => "mismatch",
          "detail" => "does not match the id in the path"
        },
        %{
          "pointer" => "#/data/attributes/enabled",
          "code" => "type",
          "detail" => "is invalid"
        }
      ])

      assert %{state: :draft} = stored(workflow)
    end
  end

  describe "who may reach it" do
    setup :write_callers

    test "a refused caller gets 403 for every id, a permitted one 404 for a workflow the project hasn't got and 400 for a malformed id, and nothing changes",
         context do
      for {caller, pid, id, {status, code, entries}} <- write_refusals(context),
          enabled <- [true, false] do
        caller
        |> put_enabled(pid, id, enabled)
        |> assert_problem(status, code, entries)
      end

      assert_workflows_unchanged(context)
    end

    test "admins, editors, owners, support staff with no membership and the service account may",
         %{project: project, permitted: permitted} do
      for {who, caller} <- permitted do
        workflow = insert(:simple_workflow, project: project)

        for enabled <- [false, true] do
          assert caller
                 |> put_enabled(project.id, workflow.id, enabled)
                 |> json_response(200),
                 "#{who} couldn't turn it #{if enabled, do: "on", else: "off"}"
        end
      end
    end
  end

  describe "stale writes" do
    test "turning on a workflow another request changed mid-write is 409 concurrent_edit, and leaves it as the other request left it",
         %{conn: conn, project: project} do
      workflow = workflow_with_trigger(project, :draft, false)
      Lightning.RaceHelpers.bump_workflow_lock_mid_save(workflow.id)

      conn
      |> toggle(project, workflow, true)
      |> assert_problem(409, :concurrent_edit, [])

      assert %Workflow{
               state: :draft,
               lock_version: 1,
               triggers: [%{enabled: false}]
             } =
               stored(workflow)
    end

    test "turning off a workflow another request changed mid-write is 409 concurrent_edit, and leaves it as the other request left it",
         %{conn: conn, project: project} do
      workflow = workflow_with_trigger(project, :live, true)
      Lightning.RaceHelpers.bump_workflow_lock_mid_save(workflow.id)

      conn
      |> toggle(project, workflow, false)
      |> assert_problem(409, :concurrent_edit, [])

      assert %Workflow{
               state: :live,
               lock_version: 1,
               triggers: [%{enabled: true}]
             } =
               stored(workflow)
    end

    test "turning on a workflow another request deletes mid-write is 409 concurrent_edit, and leaves it deleted with its triggers off",
         %{conn: conn, project: project, user: user} do
      workflow = workflow_with_trigger(project, :draft, false)

      Lightning.RaceHelpers.after_first_query("workflows", workflow.id, fn _id ->
        {:ok, _changes} =
          workflow
          |> Repo.reload!()
          |> Lightning.Workflows.mark_for_deletion(user)
      end)

      conn
      |> toggle(project, workflow, true)
      |> assert_problem(409, :concurrent_edit, [])

      assert %Workflow{state: :draft, triggers: [%{enabled: false}]} =
               stored = stored(workflow)

      assert stored.deleted_at
    end
  end
end
