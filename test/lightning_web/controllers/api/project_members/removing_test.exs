defmodule LightningWeb.API.ProjectMembers.RemovingTest do
  use LightningWeb.ConnCase, async: true

  import Ecto.Query
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectMembersHelpers

  alias Lightning.Projects.ProjectCredential
  alias Lightning.Repo

  setup %{conn: conn} do
    owner = insert(:user)
    admin = insert(:user)

    project =
      insert(:project,
        project_users: [
          %{user: owner, role: :owner},
          %{user: admin, role: :admin}
        ]
      )

    {:ok,
     conn: put_req_header(conn, "accept", "application/json"),
     owner: owner,
     admin: admin,
     project: project}
  end

  defp linked_credential_ids(project_id) do
    from(pc in ProjectCredential,
      where: pc.project_id == ^project_id,
      select: pc.credential_id
    )
    |> Repo.all()
  end

  describe "removing a collaborator" do
    test "an admin removes them, and their credentials are unlinked from the project",
         %{conn: conn, admin: admin, owner: owner, project: project} do
      member = insert(:user)
      insert(:project_user, project: project, user: member, role: :editor)

      theirs = insert(:credential, user: member)
      insert(:project_credential, project: project, credential: theirs)
      owners = insert(:credential, user: owner)
      insert(:project_credential, project: project, credential: owners)

      conn =
        conn
        |> assign_bearer(admin)
        |> delete(~p"/api/projects/#{project}/members/#{member}")

      assert response(conn, 204) == ""
      assert role_of(project.id, member.id) == nil
      assert linked_credential_ids(project.id) == [owners.id]
    end

    test "the service account with projects:write may remove",
         %{conn: conn, project: project} do
      member = insert(:user)
      insert(:project_user, project: project, user: member, role: :viewer)
      {conn, _account} = with_service_account(conn, ["projects:write"])

      conn
      |> delete(~p"/api/projects/#{project}/members/#{member}")
      |> response(204)

      assert role_of(project.id, member.id) == nil
    end

    test "the owner can't be removed",
         %{conn: conn, admin: admin, owner: owner, project: project} do
      conn
      |> assign_bearer(admin)
      |> delete(~p"/api/projects/#{project}/members/#{owner}")
      |> assert_problem(422, :invalid, [
        %{
          "path" => "user_id",
          "code" => "one_owner",
          "detail" =>
            "a project has exactly one owner, and this route doesn't transfer ownership"
        }
      ])

      assert role_of(project.id, owner.id) == :owner
    end

    test "an admin can't remove themself",
         %{conn: conn, admin: admin, project: project} do
      conn
      |> assign_bearer(admin)
      |> delete(~p"/api/projects/#{project}/members/#{admin}")
      |> assert_problem(422, :invalid, [
        %{
          "path" => "user_id",
          "code" => "not_allowed",
          "detail" => "an admin can't remove themself"
        }
      ])

      assert role_of(project.id, admin.id) == :admin
    end

    test "admins and owners of the parent project can't be removed from a sandbox",
         %{conn: conn, admin: admin, owner: owner, project: parent} do
      sandbox =
        insert(:project,
          parent: parent,
          project_users: [
            %{user: owner, role: :owner},
            %{user: admin, role: :admin}
          ]
        )

      sandbox_owner_admin = insert(:user)

      insert(:project_user,
        project: sandbox,
        user: sandbox_owner_admin,
        role: :admin
      )

      for user <- [admin] do
        conn
        |> assign_bearer(sandbox_owner_admin)
        |> delete(~p"/api/projects/#{sandbox}/members/#{user}")
        |> assert_problem(422, :invalid, [
          %{
            "path" => "user_id",
            "code" => "not_allowed",
            "detail" =>
              "an admin or owner of the parent project can't be removed from a sandbox"
          }
        ])
      end

      assert role_of(sandbox.id, admin.id) == :admin
    end

    test "a user who isn't a member is not found",
         %{conn: conn, admin: admin, project: project} do
      conn
      |> assign_bearer(admin)
      |> delete(~p"/api/projects/#{project}/members/#{insert(:user)}")
      |> assert_problem(404, :not_found, [])
    end
  end
end
