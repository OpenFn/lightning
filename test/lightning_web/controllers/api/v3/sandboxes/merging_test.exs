defmodule LightningWeb.API.V3.Sandboxes.MergingTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers
  import Ecto.Query

  alias Lightning.Projects.Project
  alias Lightning.Projects.Sandboxes
  alias Lightning.Repo
  alias Lightning.Workflows.Workflow

  defp as(conn, user),
    do:
      conn
      |> json_headers()
      |> assign_bearer(Lightning.Accounts.generate_api_token(user))

  defp json_headers(conn),
    do:
      conn
      |> put_req_header("accept", "application/json")
      |> put_req_header("content-type", "application/json")

  defp merge(conn, sandbox_id, attributes, meta \\ nil) do
    body = %{"data" => %{"type" => "merges", "attributes" => attributes}}
    body = if meta, do: Map.put(body, "meta", meta), else: body
    post(conn, ~p"/api/v3/projects/#{sandbox_id}/merges", Jason.encode!(body))
  end

  defp workflow_names(project_id),
    do:
      Repo.all(
        from w in Workflow,
          where: w.project_id == ^project_id and is_nil(w.deleted_at),
          select: w.name,
          order_by: w.name
      )

  setup do
    owner = insert(:user)

    parent =
      insert(:project,
        name: "parent",
        project_users: [%{user: owner, role: :owner}]
      )

    insert(:simple_workflow, project: parent, name: "alpha")
    {:ok, sandbox} = Sandboxes.provision(parent, owner, %{name: "sb"})
    %{owner: owner, parent: parent, sandbox: sandbox}
  end

  test "an admin of the sandbox who edits the target merges the chosen workflows, and the sandbox is scheduled for deletion",
       %{conn: conn, owner: owner, parent: parent, sandbox: sandbox} do
    insert(:simple_workflow, project: sandbox, name: "beta")
    insert(:simple_workflow, project: sandbox, name: "gamma")

    beta_id =
      Repo.one!(
        from w in Workflow,
          where: w.project_id == ^sandbox.id and w.name == "beta",
          select: w.id
      )

    alpha_id =
      Repo.one!(
        from w in Workflow,
          where: w.project_id == ^sandbox.id and w.name == "alpha",
          select: w.id
      )

    response =
      conn
      |> as(owner)
      |> merge(sandbox.id, %{
        "target_id" => parent.id,
        "workflow_ids" => [alpha_id, beta_id]
      })
      |> json_response(200)

    assert %{
             "data" => %{"type" => "projects", "id" => target_id},
             "meta" => %{
               "sandbox" => %{"id" => sandbox_id, "scheduled_deletion" => at}
             }
           } = response

    assert {target_id, sandbox_id} == {parent.id, sandbox.id}
    refute is_nil(at)
    assert workflow_names(parent.id) == ["alpha", "beta"]

    assert %Project{scheduled_deletion: %DateTime{}} =
             Repo.get(Project, sandbox.id)
  end

  test "a target that changed since the sandbox was made is refused until allow_diverged is sent",
       %{conn: conn, owner: owner, parent: parent, sandbox: sandbox} do
    [target_wf] = Repo.all(from w in Workflow, where: w.project_id == ^parent.id)

    [sandbox_wf] =
      Repo.all(from w in Workflow, where: w.project_id == ^sandbox.id)

    {:ok, _} =
      Lightning.WorkflowVersions.record_version(target_wf, "abc123def456", "app")

    {:ok, _} =
      Lightning.WorkflowVersions.record_version(
        sandbox_wf,
        "def456abc123",
        "app"
      )

    body =
      conn
      |> as(owner)
      |> merge(sandbox.id, %{"target_id" => parent.id})
      |> assert_problem(409, :target_diverged, [])

    assert body["diverged_workflows"] == ["alpha"]
    assert %Project{scheduled_deletion: nil} = Repo.get(Project, sandbox.id)

    conn
    |> as(owner)
    |> merge(sandbox.id, %{"target_id" => parent.id}, %{"allow_diverged" => true})
    |> json_response(200)
  end

  test "a target the caller can only view, or outside the workspace, is 422 at target_id",
       %{conn: conn, owner: owner, parent: parent, sandbox: sandbox} do
    viewer = insert(:user)
    insert(:project_user, project: sandbox, user: viewer, role: :admin)
    insert(:project_user, project: parent, user: viewer, role: :viewer)
    elsewhere = insert(:project, project_users: [%{user: owner, role: :owner}])

    for {user, target} <- [
          {viewer, parent},
          {owner, elsewhere},
          {owner, sandbox}
        ] do
      conn
      |> as(user)
      |> merge(sandbox.id, %{"target_id" => target.id})
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/data/attributes/target_id",
          "code" => "not_found",
          "detail" => "names nothing you can see"
        }
      ])
    end
  end

  test "an editor of the sandbox, a non-member and the service account get 403; a main project is 409",
       %{conn: conn, owner: owner, parent: parent, sandbox: sandbox} do
    editor = insert(:user)
    insert(:project_user, project: sandbox, user: editor, role: :editor)
    {sa_conn, _account} = with_service_account(conn, ["projects:write"])

    for caller <- [
          as(conn, editor),
          as(conn, insert(:user)),
          json_headers(sa_conn)
        ],
        id <- [sandbox.id, Ecto.UUID.generate(), "nope"] do
      caller
      |> merge(id, %{"target_id" => parent.id})
      |> assert_problem(403, :forbidden, [])
    end

    conn
    |> as(owner)
    |> merge(parent.id, %{"target_id" => sandbox.id})
    |> assert_problem(409, :not_a_sandbox, [])
  end
end
