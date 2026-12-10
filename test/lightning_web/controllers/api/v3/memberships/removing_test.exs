defmodule LightningWeb.API.V3.Memberships.RemovingTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  alias Lightning.Projects.ProjectCredential
  alias Lightning.Projects.ProjectUser
  alias Lightning.Repo

  defp as(conn, user),
    do:
      conn
      |> put_req_header("accept", "application/json")
      |> assign_bearer(Lightning.Accounts.generate_api_token(user))

  defp remove(conn, project_id, id),
    do: delete(conn, ~p"/api/v3/projects/#{project_id}/members/#{id}")

  defp membership(project, user),
    do: Repo.get_by(ProjectUser, project_id: project.id, user_id: user.id)

  setup do
    owner = insert(:user)
    admin = insert(:user)
    editor = insert(:user)

    project =
      insert(:project,
        project_users: [
          %{user: owner, role: :owner},
          %{user: admin, role: :admin},
          %{user: editor, role: :editor}
        ]
      )

    %{owner: owner, admin: admin, editor: editor, project: project}
  end

  test "an admin removes a collaborator, unlinking the credentials they own from the project",
       %{conn: conn, admin: admin, editor: editor, project: project} do
    credential =
      insert(:credential,
        user: editor,
        project_credentials: [%{project: project}]
      )

    conn =
      conn |> as(admin) |> remove(project.id, membership(project, editor).id)

    assert response(conn, 204) == ""
    assert membership(project, editor) == nil

    assert Repo.get_by(ProjectCredential,
             project_id: project.id,
             credential_id: credential.id
           ) == nil
  end

  test "the owner cannot be removed, nor can an admin remove themselves",
       %{conn: conn, owner: owner, admin: admin, project: project} do
    for user <- [owner, admin] do
      conn
      |> as(admin)
      |> remove(project.id, membership(project, user).id)
      |> assert_problem(409, :protected_member, [])

      assert membership(project, user)
    end
  end

  test "in a sandbox, an admin of the parent project cannot be removed",
       %{conn: conn, owner: owner, admin: admin, project: parent} do
    sandbox =
      insert(:project,
        parent: parent,
        project_users: [
          %{user: owner, role: :owner},
          %{user: admin, role: :admin}
        ]
      )

    sandbox_admin = insert(:user)
    insert(:project_user, project: sandbox, user: sandbox_admin, role: :admin)

    conn
    |> as(sandbox_admin)
    |> remove(sandbox.id, membership(sandbox, admin).id)
    |> assert_problem(409, :protected_member, [])

    assert membership(sandbox, admin)
  end

  test "an editor, a non-member and the service account get 403 for an existing, unknown or malformed id; an admin hears 404 and 400",
       %{
         conn: conn,
         admin: admin,
         editor: editor,
         owner: owner,
         project: project
       } do
    target = membership(project, owner).id
    {sa_conn, _account} = with_service_account(conn, ["projects:write"])

    callers = [
      as(conn, editor),
      as(conn, insert(:user)),
      put_req_header(sa_conn, "accept", "application/json")
    ]

    for caller <- callers, id <- [target, Ecto.UUID.generate(), "nope"] do
      caller |> remove(project.id, id) |> assert_problem(403, :forbidden, [])
    end

    conn
    |> as(admin)
    |> remove(project.id, Ecto.UUID.generate())
    |> assert_problem(404, :not_found, [])

    conn
    |> as(admin)
    |> remove(project.id, "nope")
    |> assert_problem(400, :invalid_parameter, :any)
  end
end
