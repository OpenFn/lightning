defmodule LightningWeb.ExperimentChecks.Workflow.Workflow23Test do
  @moduledoc """
  Frozen black-box checks for WORKFLOW-23: Editor can change a workflow's trigger type.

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

  def act(conn, c) do
    patch_workflow(conn, c, %{
      "triggers" => [
        trigger_json(trigger(c.workflow), %{
          "type" => "cron",
          "cron_expression" => "0 6 * * *"
        })
      ]
    })
  end

  @tag story: "WORKFLOW-23", story_line: "story"
  test "WORKFLOW-23 story an editor changes a webhook trigger into a cron trigger",
       ctx do
    t = trigger(ctx.workflow)
    conn = act(ctx.conns.editor, ctx)

    assert %{"workflow" => %{"triggers" => [shown]}} = json_response(conn, 200)
    assert shown["id"] == t.id
    assert shown["type"] == "cron"
    assert Repo.get!(Lightning.Workflows.Trigger, t.id).type == :cron
  end

  @tag story: "WORKFLOW-23", story_line: "req:1"
  test "WORKFLOW-23 req:1 settings that belong to the old type are cleared",
       ctx do
    t = trigger(ctx.workflow)
    b = job(ctx.workflow, "job b")

    to_webhook_settings =
      patch_workflow(ctx.conns.editor, ctx, %{
        "triggers" => [
          trigger_json(t, %{
            "custom_path" => "old-path-#{ctx.project.id}",
            "webhook_reply" => "after_completion",
            "webhook_response_config" => %{
              "success_code" => 202,
              "error_code" => 500
            }
          })
        ]
      })

    assert %{"workflow" => _} = json_response(to_webhook_settings, 200)

    to_cron =
      patch_workflow(ctx.conns.editor, ctx, %{
        "triggers" => [
          %{
            "id" => t.id,
            "type" => "cron",
            "enabled" => true,
            "cron_expression" => "0 6 * * *",
            "cron_cursor_job_id" => b.id
          }
        ]
      })

    assert %{"workflow" => %{"triggers" => [cron]}} = json_response(to_cron, 200)
    assert cron["type"] == "cron"
    assert cron["custom_path"] == nil
    assert cron["webhook_reply"] == nil
    assert cron["webhook_response_config"] == nil

    back =
      patch_workflow(ctx.conns.editor, ctx, %{
        "triggers" => [%{"id" => t.id, "type" => "webhook", "enabled" => true}]
      })

    assert %{"workflow" => %{"triggers" => [webhook]}} = json_response(back, 200)
    assert webhook["type"] == "webhook"
    assert webhook["cron_expression"] == nil
    assert webhook["cron_cursor_job_id"] == nil
  end

  @tag story: "WORKFLOW-23", story_line: "cross:role.none"
  test "WORKFLOW-23 cross:role.none a caller who is not a collaborator is refused as if the project did not exist",
       ctx do
    ctx.conn
    |> assign_bearer(insert(:user))
    |> act(ctx)
    |> assert_problem(403, :forbidden, [])
  end

  @tag story: "WORKFLOW-23", story_line: "cross:auth.mfa_missing"
  test "WORKFLOW-23 cross:auth.mfa_missing an otherwise permitted member without MFA on a project that requires it is refused",
       ctx do
    c = cross_case(ctx, requires_mfa: true)

    c.conns[@actor_role]
    |> act(c)
    |> assert_problem(403, :forbidden, [])
  end

  @tag story: "WORKFLOW-23", story_line: "cross:project.scheduled_for_deletion"
  test "WORKFLOW-23 cross:project.scheduled_for_deletion a project scheduled for deletion answers 409 scheduled_for_deletion",
       ctx do
    c = cross_case(ctx, scheduled_deletion: in_a_week())

    c.conns[@actor_role]
    |> act(c)
    |> assert_problem(409, :scheduled_for_deletion, [])
  end

  @tag story: "WORKFLOW-23", story_line: "cross:auth.missing_grant"
  test "WORKFLOW-23 cross:auth.missing_grant a token without projects:write is refused 403 insufficient_scope",
       ctx do
    {conn, _account} = with_service_account(ctx.conn, ["users:read"])

    conn
    |> act(ctx)
    |> assert_refused_for_scope("projects:write")
  end
end
