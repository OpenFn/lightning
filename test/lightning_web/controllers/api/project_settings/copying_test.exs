defmodule LightningWeb.API.ProjectSettings.CopyingTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectsHelpers
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  alias Lightning.Projects.Project
  alias Lightning.Repo

  setup %{conn: conn} do
    owner = insert(:user)
    admin = insert(:user)

    project =
      insert(:project,
        name: "acme",
        description: "The acme project",
        project_users: [
          %{user: owner, role: :owner},
          %{user: admin, role: :admin}
        ]
      )

    workflow = insert(:simple_workflow, name: "intake", project: project)

    conn = put_req_header(conn, "accept", "application/json")

    %{
      conn: conn,
      project: project,
      workflow: workflow,
      owner_user: owner,
      owner: with_pat(conn, owner),
      admin: with_pat(conn, admin)
    }
  end

  defp post_copy(conn, project, body) do
    conn
    |> put_req_header("content-type", "application/json")
    |> post("/api/projects/#{project.id}/copies", Jason.encode!(body))
  end

  describe "copying a project" do
    test "the owner gets a new project they own, with the workflows under fresh ids and their triggers off",
         %{owner: owner, project: project, workflow: workflow, owner_user: user} do
      id = Ecto.UUID.generate()
      conn = post_copy(owner, project, %{"id" => id, "name" => "acme-copy"})

      response = json_response(conn, 201)
      assert get_resp_header(conn, "location") == ["/api/projects/#{id}"]

      assert %{
               "id" => ^id,
               "attributes" => %{
                 "name" => "acme-copy",
                 "description" => "The acme project",
                 "members" => members
               }
             } = response["data"]

      assert members == [%{"email" => user.email, "role" => "owner"}]

      copy =
        Project
        |> Repo.get!(id)
        |> Repo.preload(workflows: [:jobs, :triggers, :edges])

      assert [copied] = copy.workflows
      assert copied.name == "intake"
      refute copied.id == workflow.id

      source = Repo.preload(workflow, [:jobs, :triggers, :edges])

      assert length(copied.jobs) == length(source.jobs)
      assert length(copied.edges) == length(source.edges)
      assert Enum.all?(copied.triggers, &(not &1.enabled))

      assert MapSet.disjoint?(
               MapSet.new(copied.jobs, & &1.id),
               MapSet.new(source.jobs, & &1.id)
             )

      assert Repo.reload!(project).name == "acme"
    end

    test "a missing name is refused", %{owner: owner, project: project} do
      owner
      |> post_copy(project, %{"description" => "x"})
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/name",
          "code" => "required",
          "detail" => "can't be blank"
        }
      ])
    end

    test "an admin and the service account are refused",
         %{conn: conn, admin: admin, project: project} do
      {service_account, _account} =
        with_service_account(conn, ["projects:write"])

      for caller <- [admin, service_account] do
        caller
        |> post_copy(project, %{"name" => "acme-copy"})
        |> assert_problem(403, :forbidden, [])
      end
    end
  end
end
