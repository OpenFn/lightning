defmodule LightningWeb.API.V3.Sandboxes.MergingTest do
  use LightningWeb.ConnCase, async: false

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectsHelpers
  import Lightning.Factories
  import Lightning.SandboxMergeHelpers

  alias Lightning.Projects
  alias Lightning.Projects.Sandboxes
  alias Lightning.Workflows

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  defp merge(conn, user, sandbox, attributes, meta \\ nil) do
    body = %{"data" => %{"type" => "merges", "attributes" => attributes}}
    body = if meta, do: Map.put(body, "meta", meta), else: body

    conn
    |> with_pat(user)
    |> put_req_header("content-type", "application/json")
    |> post(~p"/api/v3/projects/#{sandbox}/merge", Jason.encode!(body))
  end

  defp sandbox_of(parent, actor) do
    {:ok, sandbox} = Sandboxes.provision(parent, actor, %{name: "sb"})
    sandbox
  end

  test "merges the sandbox's workflows into its parent and schedules the sandbox for deletion",
       %{conn: conn} do
    {actor, parent} = parent_with_minimal_workflow!()
    sandbox = sandbox_of(parent, actor)
    insert(:simple_workflow, project: sandbox, name: "Beta")

    conn = merge(conn, actor, sandbox, %{"target_id" => parent.id})

    assert %{"data" => %{"id" => id}} = json_response(conn, 200)
    assert id == parent.id

    assert Workflows.get_workflow_by_name(parent.id, "Beta")
    assert %{scheduled_deletion: %DateTime{}} = Projects.get_project(sandbox.id)
  end

  test "brings only the chosen workflows", %{conn: conn} do
    {actor, parent} = parent_with_minimal_workflow!()
    sandbox = sandbox_of(parent, actor)
    beta = insert(:simple_workflow, project: sandbox, name: "Beta")
    insert(:simple_workflow, project: sandbox, name: "Gamma")

    conn =
      merge(conn, actor, sandbox, %{
        "target_id" => parent.id,
        "workflow_ids" => [beta.id]
      })

    assert json_response(conn, 200)
    assert Workflows.get_workflow_by_name(parent.id, "Beta")
    refute Workflows.get_workflow_by_name(parent.id, "Gamma")
  end

  test "refuses a target outside the workspace or one the caller can't see, with 422",
       %{conn: conn} do
    {actor, parent} = parent_with_minimal_workflow!()
    sandbox = sandbox_of(parent, actor)

    elsewhere = insert(:project, project_users: [%{user: actor, role: :owner}])
    hidden = insert(:project)

    for {target, code, detail} <- [
          {elsewhere.id, "not_allowed",
           "is not another project in the sandbox's workspace"},
          {hidden.id, "not_found", "names nothing you can see"}
        ] do
      conn = merge(conn, actor, sandbox, %{"target_id" => target})

      assert %{
               "code" => "invalid",
               "errors" => [
                 %{
                   "code" => ^code,
                   "detail" => ^detail,
                   "pointer" => "#/data/attributes/target_id"
                 }
               ]
             } = json_response(conn, 422)
    end

    assert Projects.get_project(sandbox.id).scheduled_deletion == nil
  end

  test "an editor of the sandbox is refused", %{conn: conn} do
    {actor, parent} = parent_with_minimal_workflow!()
    sandbox = sandbox_of(parent, actor)
    editor = insert(:user)
    insert(:project_user, project: sandbox, user: editor, role: :editor)
    insert(:project_user, project: parent, user: editor, role: :editor)

    conn = merge(conn, editor, sandbox, %{"target_id" => parent.id})

    assert_problem(conn, 403, :forbidden, [])
  end

  test "warns with 409 when the target changed since the sandbox was made, unless forced",
       %{conn: conn} do
    {actor, parent} = parent_with_minimal_workflow!()
    sandbox = sandbox_of(parent, actor)

    alpha =
      Workflows.get_workflow_by_name(parent.id, "Alpha")
      |> Lightning.Repo.preload([:jobs, :triggers, :edges])

    {:ok, _changed} =
      alpha
      |> Workflows.change_workflow(%{
        "jobs" => [
          %{
            "id" => Ecto.UUID.generate(),
            "name" => "new",
            "body" => "fn(s => s)"
          }
        ]
      })
      |> Workflows.save_workflow(actor)

    conn = merge(conn, actor, sandbox, %{"target_id" => parent.id})
    assert_problem(conn, 409, :target_changed, [])

    conn =
      merge(build_conn(), actor, sandbox, %{"target_id" => parent.id}, %{
        "force" => true
      })

    assert json_response(conn, 200)
  end
end
