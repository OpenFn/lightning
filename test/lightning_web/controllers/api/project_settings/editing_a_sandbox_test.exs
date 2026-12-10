defmodule LightningWeb.API.ProjectSettings.EditingASandboxTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.ApiProjectsHelpers
  import Lightning.Factories

  alias Lightning.Projects.Sandboxes
  alias Lightning.Repo

  describe "editing a sandbox's name and description" do
    test "the change stays with the sandbox, and merging it doesn't carry it to the parent",
         %{conn: conn} do
      owner = insert(:user)

      parent =
        insert(:project,
          name: "acme",
          description: "The acme project",
          project_users: [%{user: owner, role: :owner}]
        )

      insert(:simple_workflow, project: parent)

      {:ok, sandbox} = Sandboxes.provision(parent, owner, %{name: "staging"})

      conn =
        conn
        |> put_req_header("accept", "application/json")
        |> with_pat(owner)
        |> put_project(sandbox.id, %{
          "name" => "staging-two",
          "description" => "Trying things"
        })

      assert %{"name" => "staging-two", "description" => "Trying things"} =
               json_response(conn, 200)["data"]["attributes"]

      parent = Repo.reload!(parent)
      assert {parent.name, parent.description} == {"acme", "The acme project"}

      assert {:ok, _merged} =
               Sandboxes.merge(Repo.reload!(sandbox), parent, owner)

      parent = Repo.reload!(parent)
      assert {parent.name, parent.description} == {"acme", "The acme project"}
    end
  end
end
