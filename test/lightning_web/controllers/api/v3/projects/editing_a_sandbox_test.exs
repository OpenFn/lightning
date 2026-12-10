defmodule LightningWeb.API.V3.Projects.EditingASandboxTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.ApiProjectsHelpers
  import Lightning.Factories

  alias Lightning.Projects

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  test "an admin edits a sandbox's name and description, and a merge leaves the parent's as they were",
       %{conn: conn} do
    admin = insert(:user)

    parent =
      insert(:project,
        name: "parent",
        description: "The parent",
        project_users: [%{user: admin, role: :owner}]
      )

    sandbox =
      insert(:project,
        name: "sandbox",
        parent: parent,
        project_users: [%{user: admin, role: :admin}]
      )

    conn =
      conn
      |> with_pat(admin)
      |> put_v3_project(sandbox.id, %{
        "name" => "renamed-sandbox",
        "description" => "Only the sandbox"
      })

    assert %{
             "attributes" => %{
               "name" => "renamed-sandbox",
               "description" => "Only the sandbox"
             }
           } = json_response(conn, 200)["data"]

    sandbox = Projects.get_project(sandbox.id)

    assert {:ok, _merged} =
             Lightning.Projects.Sandboxes.merge(sandbox, parent, admin)

    assert %{name: "parent", description: "The parent"} =
             Projects.get_project(parent.id)
  end
end
