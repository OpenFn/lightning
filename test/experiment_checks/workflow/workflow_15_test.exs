defmodule LightningWeb.ExperimentChecks.Workflow.Workflow15Test do
  @moduledoc """
  Frozen black-box checks for WORKFLOW-15: Editor can connect steps with a path condition.

  Every check drives the spec's HTTP routes. Data is set up only with the
  base commit's factories and Repo.
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import Lightning.ServiceAccountHelpers

  @actor_role :editor

  # Helpers are public so that a file that leaves one unused compiles
  # without warnings.

  setup %{conn: conn} = context do
    pre_setup(context)

    conn =
      conn
      |> put_req_header("accept", "application/json")
      |> put_req_header("content-type", "application/json")

    stub_rate_limiter_ok(%{})

    ctx = project_case(conn, case_attrs())
    {:ok, ctx |> Map.merge(setup_extra(ctx))}
  end

  # A project with one member of each role, a support user who is not a
  # member, and a workflow created through the API by the owner:
  # webhook trigger -> job a -> job b. `attrs` are applied to the project
  # only after the workflow exists, so a project that requires MFA or is
  # scheduled for deletion still gets one.
  def project_case(conn, attrs) do
    users =
      Map.new([:owner, :admin, :editor, :viewer], fn role ->
        {role, insert(:user)}
      end)

    support = insert(:user, support_user: true)

    project =
      insert(:project,
        project_users:
          Enum.map(users, fn {role, user} -> %{user: user, role: role} end)
      )

    users = Map.put(users, :support, support)

    conns =
      Map.new(users, fn {role, user} -> {role, assign_bearer(conn, user)} end)

    workflow = create_workflow(conns.owner, project, "main workflow")

    project =
      if attrs == [] do
        project
      else
        project |> Ecto.Changeset.change(Map.new(attrs)) |> Repo.update!()
      end

    %{
      conn: conn,
      project: project,
      workflow: workflow,
      users: users,
      conns: conns
    }
  end

  def insert_workflow(project, attrs) do
    owner =
      Lightning.Projects.ProjectUser
      |> Repo.get_by!(project_id: project.id, role: :owner)
      |> Repo.preload(:user)

    create_workflow(
      assign_bearer(
        build_conn() |> put_req_header("content-type", "application/json"),
        owner.user
      ),
      project,
      Keyword.fetch!(attrs, :name)
    )
  end

  def create_workflow(conn, project, name) do
    body = %{
      "name" => name,
      "jobs" => [
        %{
          "id" => "a",
          "name" => "job a",
          "adaptor" => "@openfn/language-common@latest",
          "body" => "fn(s => s)"
        },
        %{
          "id" => "b",
          "name" => "job b",
          "adaptor" => "@openfn/language-common@latest",
          "body" => "fn(s => s)"
        }
      ],
      "triggers" => [%{"id" => "t", "type" => "webhook", "enabled" => true}],
      "edges" => [
        %{
          "source_trigger_id" => "t",
          "target_job_id" => "a",
          "condition_type" => "always",
          "enabled" => true
        },
        %{
          "source_job_id" => "a",
          "target_job_id" => "b",
          "condition_type" => "on_job_success",
          "enabled" => true
        }
      ]
    }

    conn =
      post(conn, "/api/projects/#{project.id}/workflows", Jason.encode!(body))

    assert %{"workflow" => %{"id" => id}} = json_response(conn, 201),
           "setup could not create a workflow: #{conn.status} #{conn.resp_body}"

    reload(%{id: id})
  end

  def reload(workflow) do
    Lightning.Workflows.Workflow
    |> Repo.get!(workflow.id)
    |> Repo.preload([:jobs, :triggers, :edges], force: true)
  end

  def job(workflow, name), do: Enum.find(workflow.jobs, &(&1.name == name))
  def trigger(workflow), do: hd(workflow.triggers)

  def job_json(job, overrides \\ %{}) do
    Map.merge(
      %{
        "id" => job.id,
        "name" => job.name,
        "body" => job.body,
        "adaptor" => job.adaptor,
        "project_credential_id" => job.project_credential_id,
        "keychain_credential_id" => job.keychain_credential_id
      },
      overrides
    )
  end

  def trigger_json(trigger, overrides \\ %{}) do
    Map.merge(
      %{
        "id" => trigger.id,
        "type" => to_string(trigger.type),
        "enabled" => trigger.enabled,
        "cron_expression" => trigger.cron_expression,
        "cron_cursor_job_id" => trigger.cron_cursor_job_id,
        "custom_path" => trigger.custom_path,
        "comment" => trigger.comment,
        "webhook_reply" =>
          trigger.webhook_reply && to_string(trigger.webhook_reply)
      },
      overrides
    )
  end

  def edge_json(edge, overrides \\ %{}) do
    Map.merge(
      %{
        "id" => edge.id,
        "source_trigger_id" => edge.source_trigger_id,
        "source_job_id" => edge.source_job_id,
        "target_job_id" => edge.target_job_id,
        "condition_type" => to_string(edge.condition_type),
        "condition_expression" => edge.condition_expression,
        "condition_label" => edge.condition_label,
        "enabled" => edge.enabled
      },
      overrides
    )
  end

  def workflow_path(c),
    do: "/api/projects/#{c.project.id}/workflows/#{c.workflow.id}"

  def patch_workflow(conn, c, body),
    do: patch(conn, workflow_path(c), Jason.encode!(body))

  def webhook_post(conn, trigger_id, headers \\ []) do
    headers
    |> Enum.reduce(conn |> delete_req_header("authorization"), fn {k, v}, acc ->
      put_req_header(acc, k, v)
    end)
    |> post("/i/#{trigger_id}", Jason.encode!(%{"hello" => "world"}))
  end

  def cross_case(ctx, attrs) do
    c = project_case(ctx.conn, Keyword.merge(case_attrs(), attrs))
    Map.merge(c, setup_extra(c))
  end

  def in_a_week,
    do: DateTime.utc_now() |> DateTime.add(7, :day) |> DateTime.truncate(:second)

  def error_codes(body), do: Enum.map(Map.get(body, "errors", []), & &1["code"])

  def pre_setup(_context), do: :ok

  def case_attrs, do: []

  def setup_extra(_c), do: %{}

  @new_job_id "3f6e2d1c-0b9a-4f8e-8d7c-6b5a4e3d2c1b"
  @new_edge_id "7c6b5a4e-3d2c-4b1a-9f8e-7d6c5b4a3e2f"

  def act(conn, c) do
    b = job(c.workflow, "job b")

    patch_workflow(conn, c, %{
      "jobs" =>
        Enum.map(c.workflow.jobs, &job_json/1) ++
          [
            %{
              "id" => @new_job_id,
              "name" => "job c",
              "adaptor" => "@openfn/language-common@latest",
              "body" => "fn(s => s)"
            }
          ],
      "edges" =>
        Enum.map(c.workflow.edges, &edge_json/1) ++
          [
            %{
              "id" => @new_edge_id,
              "source_job_id" => b.id,
              "target_job_id" => @new_job_id,
              "condition_type" => "on_job_failure",
              "enabled" => true
            }
          ]
    })
  end

  def a_to_b(workflow) do
    a = job(workflow, "job a")
    Enum.find(workflow.edges, &(&1.source_job_id == a.id))
  end

  @tag story: "WORKFLOW-15", story_line: "story"
  test "WORKFLOW-15 story an editor connects two steps with a path that has a condition",
       ctx do
    b = job(ctx.workflow, "job b")
    conn = act(ctx.conns.editor, ctx)

    assert %{"workflow" => workflow} = json_response(conn, 200)

    assert %{
             "source_job_id" => source,
             "target_job_id" => @new_job_id,
             "condition_type" => "on_job_failure"
           } = Enum.find(workflow["edges"], &(&1["id"] == @new_edge_id))

    assert source == b.id

    assert %{condition_type: :on_job_failure} =
             Repo.get!(Lightning.Workflows.Edge, @new_edge_id)
  end

  @tag story: "WORKFLOW-15", story_line: "req:1"
  test "WORKFLOW-15 req:1 a path's condition can be on success, on failure or a JavaScript expression",
       ctx do
    edge = a_to_b(ctx.workflow)

    for {type, expression} <- [
          {"on_job_success", nil},
          {"on_job_failure", nil},
          {"js_expression", "state.data && !state.errors"}
        ] do
      body = %{
        "edges" =>
          Enum.map(ctx.workflow.edges, fn
            %{id: id} = e when id == edge.id ->
              edge_json(e, %{
                "condition_type" => type,
                "condition_expression" => expression
              })

            e ->
              edge_json(e)
          end)
      }

      conn = patch_workflow(ctx.conns.editor, ctx, body)
      assert %{"workflow" => workflow} = json_response(conn, 200)
      shown = Enum.find(workflow["edges"], &(&1["id"] == edge.id))
      assert shown["condition_type"] == type
      assert shown["condition_expression"] == expression
    end
  end

  @tag story: "WORKFLOW-15", story_line: "req:2"
  test "WORKFLOW-15 req:2 a path that would make a cycle is refused 422 with a cycle entry and nothing is saved",
       ctx do
    a = job(ctx.workflow, "job a")
    b = job(ctx.workflow, "job b")

    body = %{
      "edges" =>
        Enum.map(ctx.workflow.edges, &edge_json/1) ++
          [
            %{
              "id" => Ecto.UUID.generate(),
              "source_job_id" => b.id,
              "target_job_id" => a.id,
              "condition_type" => "on_job_success",
              "enabled" => true
            }
          ]
    }

    body =
      ctx.conns.editor
      |> patch_workflow(ctx, body)
      |> assert_problem(422, :invalid)

    assert "cycle" in error_codes(body)
    refute Enum.any?(reload(ctx.workflow).edges, &(&1.source_job_id == b.id))
  end

  @tag story: "WORKFLOW-15", story_line: "cross:role.none"
  test "WORKFLOW-15 cross:role.none a caller who is not a collaborator is refused as if the project did not exist",
       ctx do
    ctx.conn
    |> assign_bearer(insert(:user))
    |> act(ctx)
    |> assert_problem(403, :forbidden, [])
  end

  @tag story: "WORKFLOW-15", story_line: "cross:auth.mfa_missing"
  test "WORKFLOW-15 cross:auth.mfa_missing an otherwise permitted member without MFA on a project that requires it is refused",
       ctx do
    c = cross_case(ctx, requires_mfa: true)

    c.conns[@actor_role]
    |> act(c)
    |> assert_problem(403, :forbidden, [])
  end

  @tag story: "WORKFLOW-15", story_line: "cross:project.scheduled_for_deletion"
  test "WORKFLOW-15 cross:project.scheduled_for_deletion a project scheduled for deletion answers 409 scheduled_for_deletion",
       ctx do
    c = cross_case(ctx, scheduled_deletion: in_a_week())

    c.conns[@actor_role]
    |> act(c)
    |> assert_problem(409, :scheduled_for_deletion, [])
  end

  @tag story: "WORKFLOW-15", story_line: "cross:auth.missing_grant"
  test "WORKFLOW-15 cross:auth.missing_grant a token without projects:write is refused 403 insufficient_scope",
       ctx do
    {conn, _account} = with_service_account(ctx.conn, ["users:read"])

    conn
    |> act(ctx)
    |> assert_refused_for_scope("projects:write")
  end
end
