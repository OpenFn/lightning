defmodule LightningWeb.API.V3.Projects.CopyingTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  alias Lightning.Projects.Project
  alias Lightning.Repo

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

  defp copy(conn, id, body \\ ""),
    do: post(conn, ~p"/api/v3/projects/#{id}/copies", body)

  setup do
    owner = insert(:user)
    admin = insert(:user)

    project =
      insert(:project,
        name: "source",
        description: "the original",
        project_users: [
          %{user: owner, role: :owner},
          %{user: admin, role: :admin}
        ]
      )

    workflow = insert(:simple_workflow, project: project, name: "alpha")
    %{owner: owner, admin: admin, project: project, workflow: workflow}
  end

  test "the owner copies a project: new ids, the caller its only owner, triggers off",
       %{conn: conn, owner: owner, project: project, workflow: workflow} do
    conn = conn |> as(owner) |> copy(project.id)

    assert %{
             "data" => %{
               "type" => "projects",
               "id" => id,
               "attributes" => %{
                 "name" => "source-copy",
                 "description" => "the original",
                 "env" => "main",
                 "members" => [%{"email" => email, "role" => "owner"}]
               }
             }
           } = json_response(conn, 201)

    assert get_resp_header(conn, "location") == ["/api/v3/projects/#{id}"]
    assert email == owner.email

    copy =
      Project
      |> Repo.get!(id)
      |> Repo.preload(workflows: [:jobs, :triggers, :edges])

    assert copy.parent_id == nil
    assert [%{name: "alpha"} = copied] = copy.workflows
    assert copied.id != workflow.id
    assert [%{enabled: false}] = copied.triggers
    assert [_job] = copied.jobs
    assert [_edge] = copied.edges
  end

  test "takes the copy's name and description from the body",
       %{conn: conn, owner: owner, project: project} do
    body =
      Jason.encode!(%{
        "data" => %{
          "type" => "projects",
          "attributes" => %{"name" => "fork", "description" => "a fork"}
        }
      })

    assert %{
             "data" => %{
               "attributes" => %{"name" => "fork", "description" => "a fork"}
             }
           } =
             conn |> as(owner) |> copy(project.id, body) |> json_response(201)
  end

  test "an admin, a non-member and the service account get 403 for an existing, unknown or malformed id",
       %{conn: conn, admin: admin, project: project} do
    {sa_conn, _account} = with_service_account(conn, ["projects:write"])

    for caller <- [
          as(conn, admin),
          as(conn, insert(:user)),
          json_headers(sa_conn)
        ],
        id <- [project.id, Ecto.UUID.generate(), "nope"] do
      caller |> copy(id) |> assert_problem(403, :forbidden, [])
    end
  end
end
