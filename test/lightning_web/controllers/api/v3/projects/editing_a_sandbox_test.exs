defmodule LightningWeb.API.V3.Projects.EditingASandboxTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectsHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.Factories

  alias Lightning.Projects.Project
  alias Lightning.Projects.Sandboxes
  alias Lightning.Repo

  defp as(conn, user),
    do:
      conn
      |> put_req_header("accept", "application/json")
      |> put_req_header("content-type", "application/json")
      |> assign_bearer(Lightning.Accounts.generate_api_token(user))

  setup do
    owner = insert(:user)

    parent =
      insert(:project,
        name: "parent",
        description: "the main project",
        project_users: [%{user: owner, role: :owner}]
      )

    {:ok, sandbox} = Sandboxes.provision(parent, owner, %{name: "sb"})
    %{owner: owner, parent: parent, sandbox: sandbox}
  end

  test "an admin edits a sandbox's name and description; they stay with the sandbox through a merge",
       %{conn: conn, owner: owner, parent: parent, sandbox: sandbox} do
    conn
    |> as(owner)
    |> put_v3_project(sandbox.id, %{
      "name" => "sb-renamed",
      "description" => "trying things"
    })
    |> json_response(200)

    assert %Project{name: "sb-renamed", description: "trying things"} =
             Repo.get(Project, sandbox.id)

    conn
    |> as(owner)
    |> post(
      ~p"/api/v3/projects/#{sandbox.id}/merges",
      Jason.encode!(%{
        "data" => %{
          "type" => "merges",
          "attributes" => %{"target_id" => parent.id}
        }
      })
    )
    |> json_response(200)

    assert %Project{name: "parent", description: "the main project"} =
             Repo.get(Project, parent.id)
  end

  test "an editor of the project may not edit its name and description",
       %{conn: conn, parent: parent} do
    editor = insert(:user)
    insert(:project_user, project: parent, user: editor, role: :editor)

    conn
    |> as(editor)
    |> put_v3_project(parent.id, %{"name" => "x"})
    |> assert_problem(403, :forbidden, [])
  end
end
