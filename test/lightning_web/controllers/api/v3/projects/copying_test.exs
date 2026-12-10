defmodule LightningWeb.API.V3.Projects.CopyingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectsHelpers

  alias Lightning.Projects.Project
  alias Lightning.Projects.ProjectUser
  alias Lightning.Repo
  alias Lightning.Workflows.Workflow

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  defp copy(conn, id), do: post(conn, ~p"/api/v3/projects/#{id}/copy")

  defp copy(conn, id, body) do
    conn
    |> put_req_header("content-type", "application/json")
    |> post(~p"/api/v3/projects/#{id}/copy", Jason.encode!(body))
  end

  describe "copying a project" do
    test "the owner copies it into a new project they own, workflows and all, triggers off",
         %{conn: conn} do
      owner = insert(:user)

      project =
        insert(:project,
          name: "original",
          description: "the first",
          project_users: [
            %{user: owner, role: :owner},
            %{user: insert(:user), role: :editor}
          ]
        )

      workflow = insert(:simple_workflow, project: project, name: "flow")
      [trigger] = workflow.triggers
      Repo.update!(Ecto.Changeset.change(trigger, enabled: true))

      conn = conn |> with_pat(owner) |> copy(project.id)

      body = json_response(conn, 201)
      copy_id = body["data"]["id"]
      assert copy_id != project.id

      assert get_resp_header(conn, "location") == [
               "http://localhost:4002/api/v3/projects/#{copy_id}"
             ] or
               get_resp_header(conn, "location") == [
                 "/api/v3/projects/#{copy_id}"
               ]

      copy = Repo.get!(Project, copy_id)
      assert copy.name == "original-copy"
      assert copy.description == "the first"

      assert [%ProjectUser{user_id: user_id, role: :owner}] =
               Repo.all(Ecto.assoc(copy, :project_users))

      assert user_id == owner.id

      [copied] =
        Repo.all(Ecto.assoc(copy, :workflows))
        |> Repo.preload([:jobs, :triggers, :edges])

      assert copied.name == "flow"
      assert copied.id != workflow.id
      assert Enum.all?(copied.triggers, &(not &1.enabled))
      assert length(copied.jobs) == 1
      assert length(copied.edges) == 1

      assert Repo.get!(Workflow, workflow.id).project_id == project.id
    end

    test "a name in the body names the copy", %{conn: conn} do
      owner = insert(:user)
      project = insert(:project, project_users: [%{user: owner, role: :owner}])

      conn =
        conn
        |> with_pat(owner)
        |> copy(project.id, %{
          "data" => %{"type" => "projects", "attributes" => %{"name" => "twin"}}
        })

      assert json_response(conn, 201)["data"]["attributes"]["name"] == "twin"
    end
  end

  describe "who may reach it" do
    test "an admin or stranger gets 403 for a real, unknown or malformed id",
         %{conn: conn} do
      [admin, stranger] = insert_list(2, :user)
      project = insert(:project, project_users: [%{user: admin, role: :admin}])

      for user <- [admin, stranger],
          id <- [project.id, Ecto.UUID.generate(), "not-a-uuid"] do
        conn = conn |> with_pat(user) |> copy(id)
        assert_problem(conn, 403, :forbidden, [])
      end

      assert Repo.aggregate(Project, :count) == 1
    end
  end
end
