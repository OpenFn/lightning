defmodule LightningWeb.API.V3.Sandboxes.PromotingTest do
  use LightningWeb.ConnCase, async: false

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectsHelpers
  import Lightning.Factories
  import Lightning.SandboxMergeHelpers

  alias Lightning.Projects.Sandboxes
  alias Lightning.Workflows

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  # A parent with Alpha and Delta, and a sandbox of it that adds Beta and has
  # dropped Delta, made by an owner who adds an editor to both.
  defp setup_promotion do
    {owner, parent} = parent_with_minimal_workflow!()
    insert(:simple_workflow, project: parent, name: "Delta")
    {:ok, sandbox} = Sandboxes.provision(parent, owner, %{name: "sb"})

    delta = Workflows.get_workflow_by_name(sandbox.id, "Delta")
    {:ok, _} = Workflows.mark_for_deletion(delta, owner)
    beta = insert(:simple_workflow, project: sandbox, name: "Beta")

    editor = insert(:user)
    insert(:project_user, project: parent, user: editor, role: :editor)
    insert(:project_user, project: sandbox, user: editor, role: :editor)

    %{parent: parent, sandbox: sandbox, editor: editor, beta: beta}
  end

  test "lists what the sandbox changes against its parent", %{conn: conn} do
    %{parent: parent, sandbox: sandbox, editor: editor, beta: beta} =
      setup_promotion()

    parent_delta = Workflows.get_workflow_by_name(parent.id, "Delta")

    conn =
      conn |> with_pat(editor) |> get(~p"/api/v3/projects/#{sandbox}/promotion")

    assert json_response(conn, 200) == %{
             "data" => %{
               "type" => "promotions",
               "attributes" => %{
                 "added" => [
                   %{"type" => "workflows", "id" => beta.id, "name" => "Beta"}
                 ],
                 "changed" => [],
                 "removed" => [
                   %{
                     "type" => "workflows",
                     "id" => parent_delta.id,
                     "name" => "Delta"
                   }
                 ]
               },
               "relationships" => %{
                 "source" => %{
                   "data" => %{"type" => "projects", "id" => sandbox.id}
                 },
                 "target" => %{
                   "data" => %{"type" => "projects", "id" => parent.id}
                 }
               }
             }
           }
  end

  test "an editor promotes the sandbox: additions arrive and removals go", %{
    conn: conn
  } do
    %{parent: parent, sandbox: sandbox, editor: editor} = setup_promotion()

    conn =
      conn
      |> with_pat(editor)
      |> post(~p"/api/v3/projects/#{sandbox}/promotion")

    assert %{"data" => %{"type" => "promotions"}} = json_response(conn, 201)

    assert Workflows.get_workflow_by_name(parent.id, "Beta")
    assert Workflows.get_workflow_by_name(parent.id, "Alpha")
    refute Workflows.get_workflow_by_name(parent.id, "Delta")
  end

  test "a main project has no promotion", %{conn: conn} do
    {owner, parent} = parent_with_minimal_workflow!()

    conn =
      conn |> with_pat(owner) |> get(~p"/api/v3/projects/#{parent}/promotion")

    assert_problem(conn, 404, :not_found, [])
  end

  test "a viewer of the sandbox, or an editor with no role on the parent, is refused",
       %{conn: conn} do
    %{parent: parent, sandbox: sandbox} = setup_promotion()

    viewer = insert(:user)
    insert(:project_user, project: sandbox, user: viewer, role: :viewer)
    insert(:project_user, project: parent, user: viewer, role: :editor)

    outsider = insert(:user)
    insert(:project_user, project: sandbox, user: outsider, role: :editor)

    for user <- [viewer, outsider] do
      conn =
        conn
        |> with_pat(user)
        |> post(~p"/api/v3/projects/#{sandbox}/promotion")

      assert_problem(conn, 403, :forbidden, [])
    end

    assert Workflows.get_workflow_by_name(parent.id, "Delta")
  end
end
