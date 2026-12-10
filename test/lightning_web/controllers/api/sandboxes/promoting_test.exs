defmodule LightningWeb.API.Sandboxes.PromotingTest do
  use LightningWeb.ConnCase, async: true

  import Ecto.Query
  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers

  alias Lightning.Projects.Sandboxes
  alias Lightning.Repo
  alias Lightning.Workflows.Workflow
  alias Lightning.Workflows.WorkflowRelease

  setup %{conn: conn} do
    editor = insert(:user)
    sandbox_only = insert(:user)

    parent =
      insert(:project,
        project_users: [%{user_id: editor.id, role: :editor}]
      )

    intake = insert(:simple_workflow, project: parent, name: "intake")
    retired = insert(:simple_workflow, project: parent, name: "retired")

    {:ok, sandbox} = Sandboxes.provision(parent, editor, %{name: "staging"})

    insert(:project_user, project: sandbox, user: sandbox_only, role: :editor)

    {:ok,
     conn: put_req_header(conn, "accept", "application/json"),
     editor: editor,
     sandbox_only: sandbox_only,
     parent: parent,
     intake: intake,
     retired: retired,
     sandbox: sandbox}
  end

  defp sandbox_workflow(sandbox, name),
    do: Repo.get_by!(Workflow, project_id: sandbox.id, name: name)

  test "promotes what the sandbox changes, including what it removed", %{
    conn: conn,
    editor: editor,
    parent: parent,
    retired: retired,
    sandbox: sandbox
  } do
    sandbox
    |> sandbox_workflow("retired")
    |> Ecto.Changeset.change(deleted_at: DateTime.utc_now(:second))
    |> Repo.update!()

    insert(:simple_workflow, project: sandbox, name: "reporting")

    body =
      conn
      |> assign_bearer(editor)
      |> post(
        ~p"/api/projects/#{parent}/sandboxes/#{sandbox}/promotion_requests"
      )
      |> json_response(201)

    assert %{
             "type" => "promotion-requests",
             "attributes" => %{
               "source_project_id" => source_id,
               "target_project_id" => target_id,
               "changes" => changes
             }
           } = body["data"]

    assert {source_id, target_id} == {sandbox.id, parent.id}

    assert Enum.map(changes, &{&1["name"], &1["change"]}) == [
             {"reporting", "new"},
             {"retired", "deleted"}
           ]

    live =
      Repo.all(
        from w in Workflow,
          where: w.project_id == ^parent.id and is_nil(w.deleted_at),
          select: w.name,
          order_by: w.name
      )

    assert live == ["intake", "reporting"]
    assert Repo.reload!(retired).deleted_at
    refute Repo.reload!(sandbox).scheduled_deletion

    assert Repo.exists?(
             from r in WorkflowRelease,
               where: r.kind == :promote and r.source_project_id == ^sandbox.id
           )
  end

  test "a sandbox that changes nothing is refused", %{
    conn: conn,
    editor: editor,
    parent: parent,
    sandbox: sandbox
  } do
    conn
    |> assign_bearer(editor)
    |> post(~p"/api/projects/#{parent}/sandboxes/#{sandbox}/promotion_requests")
    |> assert_problem(422, :invalid, [
      %{
        "path" => "id",
        "code" => "unchanged",
        "detail" => "changes nothing against its parent"
      }
    ])
  end

  test "an editor of the sandbox who has no role on the parent is refused", %{
    conn: conn,
    sandbox_only: sandbox_only,
    parent: parent,
    sandbox: sandbox
  } do
    insert(:simple_workflow, project: sandbox, name: "reporting")

    conn
    |> assign_bearer(sandbox_only)
    |> post(~p"/api/projects/#{parent}/sandboxes/#{sandbox}/promotion_requests")
    |> assert_problem(403, :forbidden, [])
  end
end
