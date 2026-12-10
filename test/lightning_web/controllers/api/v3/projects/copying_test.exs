defmodule LightningWeb.API.V3.Projects.CopyingTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectsHelpers
  import Lightning.Factories

  alias Lightning.Projects
  alias Lightning.Repo

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  test "the owner copies a project with its workflows and collections, and owns the copy alone",
       %{conn: conn} do
    owner = insert(:user)

    project =
      insert(:project,
        name: "acme",
        description: "The acme project",
        project_users: [
          %{user: owner, role: :owner},
          %{user: insert(:user), role: :editor}
        ]
      )

    original = insert(:simple_workflow, name: "intake", project: project)
    insert(:collection, name: "patients-#{project.id}", project: project)

    conn = conn |> with_pat(owner) |> post(~p"/api/v3/projects/#{project}/copy")

    assert %{
             "data" => %{
               "id" => id,
               "attributes" => %{
                 "name" => "acme-copy",
                 "description" => "The acme project",
                 "members" => [%{"email" => email, "role" => "owner"}]
               }
             }
           } = json_response(conn, 201)

    assert email == owner.email
    assert get_resp_header(conn, "location") == ["/api/v3/projects/#{id}"]

    [workflow] =
      Lightning.Workflows.list_project_workflows(id,
        include: [:jobs, :triggers, :edges]
      )

    assert workflow.name == "intake"
    refute workflow.id == original.id
    assert [%{enabled: false}] = workflow.triggers
    assert [_job] = workflow.jobs
    assert [_edge] = workflow.edges

    assert [%{name: name}] =
             Lightning.Collections.list_project_collections(%Projects.Project{
               id: id
             })

    assert name == "patients-#{project.id}"
  end

  test "takes a name", %{conn: conn} do
    owner = insert(:user)
    project = insert(:project, project_users: [%{user: owner, role: :owner}])

    conn =
      conn
      |> with_pat(owner)
      |> put_req_header("content-type", "application/json")
      |> post(
        ~p"/api/v3/projects/#{project}/copy",
        Jason.encode!(document(%{"name" => "second"}))
      )

    assert %{"data" => %{"attributes" => %{"name" => "second"}}} =
             json_response(conn, 201)
  end

  test "an admin, an editor, a viewer and a non-member are refused", %{
    conn: conn
  } do
    project =
      insert(:project, project_users: [%{user: insert(:user), role: :owner}])

    count = Repo.aggregate(Projects.Project, :count)

    for role <- [:admin, :editor, :viewer, nil] do
      user = insert(:user)

      if role,
        do: insert(:project_user, project: project, user: user, role: role)

      conn = conn |> with_pat(user) |> post(~p"/api/v3/projects/#{project}/copy")
      assert_problem(conn, 403, :forbidden, [])
    end

    assert Repo.aggregate(Projects.Project, :count) == count
  end
end
