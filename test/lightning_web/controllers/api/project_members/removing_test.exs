defmodule LightningWeb.API.ProjectMembers.RemovingTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectsHelpers
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers
  import Lightning.RaceHelpers

  alias Lightning.Projects
  alias Lightning.Projects.ProjectCredential
  alias Lightning.Repo

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  defp remove(conn, project_id, user_id),
    do: delete(conn, "/api/projects/#{project_id}/members/#{user_id}")

  defp member?(project, user),
    do: not is_nil(Projects.get_project_user_by_user_id(project.id, user.id))

  describe "removing a member" do
    test "an owner or admin removes a member, whose credentials are unlinked from the project only",
         %{conn: conn} do
      for role <- [:owner, :admin] do
        actor = insert(:user)
        member = insert(:user)

        owners =
          if role == :owner, do: [], else: [%{user: build(:user), role: :owner}]

        project =
          insert(:project,
            project_users:
              [%{user: actor, role: role}, %{user: member, role: :editor}] ++
                owners
          )

        other_project =
          insert(:project, project_users: [%{user: member, role: :owner}])

        credential = insert(:credential, user: member)

        insert(:project_credential, project: project, credential: credential)

        kept =
          insert(:project_credential,
            project: other_project,
            credential: credential
          )

        conn = conn |> with_pat(actor) |> remove(project.id, member.id)

        assert conn.status == 204
        assert conn.resp_body == ""
        refute member?(project, member)

        assert Repo.all(ProjectCredential)
               |> Enum.filter(&(&1.credential_id == credential.id))
               |> Enum.map(& &1.id) ==
                 [kept.id]
      end
    end

    test "the service account with projects:write may remove a member", %{
      conn: conn
    } do
      member = insert(:user)

      project =
        insert(:project,
          project_users: [
            %{user: build(:user), role: :owner},
            %{user: member, role: :viewer}
          ]
        )

      {conn, _account} = with_service_account(conn, ["projects:write"])

      assert conn |> remove(project.id, member.id) |> response(204)
      refute member?(project, member)
    end

    test "the owner can't be removed", %{conn: conn} do
      admin = insert(:user)
      owner = insert(:user)

      project =
        insert(:project,
          project_users: [
            %{user: owner, role: :owner},
            %{user: admin, role: :admin}
          ]
        )

      for actor <- [admin, owner] do
        conn
        |> with_pat(actor)
        |> remove(project.id, owner.id)
        |> assert_problem(422, :invalid, [
          %{
            "path" => "user_id",
            "code" => "one_owner",
            "detail" =>
              "a project has exactly one owner, and this doesn't transfer it"
          }
        ])
      end

      assert member?(project, owner)
    end

    test "an admin can't remove themself", %{conn: conn} do
      admin = insert(:user)

      project =
        insert(:project,
          project_users: [
            %{user: build(:user), role: :owner},
            %{user: admin, role: :admin}
          ]
        )

      conn
      |> with_pat(admin)
      |> remove(project.id, admin.id)
      |> assert_problem(422, :invalid, [
        %{
          "path" => "user_id",
          "code" => "not_allowed",
          "detail" => "an admin can't remove themself"
        }
      ])

      assert member?(project, admin)
    end

    test "an admin or owner of a sandbox's parent can't be removed from the sandbox, but others can",
         %{conn: conn} do
      [parent_owner, parent_admin, sandbox_admin, editor] = insert_list(4, :user)

      parent =
        insert(:project,
          project_users: [
            %{user: parent_owner, role: :owner},
            %{user: parent_admin, role: :admin},
            %{user: editor, role: :editor}
          ]
        )

      sandbox =
        insert(:project,
          parent: parent,
          project_users: [
            %{user: sandbox_admin, role: :owner},
            %{user: parent_owner, role: :admin},
            %{user: parent_admin, role: :admin},
            %{user: editor, role: :editor}
          ]
        )

      for user <- [parent_owner, parent_admin] do
        conn
        |> with_pat(sandbox_admin)
        |> remove(sandbox.id, user.id)
        |> assert_problem(422, :invalid, [
          %{
            "path" => "user_id",
            "code" => "not_allowed",
            "detail" =>
              "an admin or owner of a parent project can't be removed from its sandbox"
          }
        ])

        assert member?(sandbox, user)
      end

      assert conn
             |> with_pat(sandbox_admin)
             |> remove(sandbox.id, editor.id)
             |> response(204)

      refute member?(sandbox, editor)
    end

    test "a user who isn't a member is 404, and a malformed id 400, to an admin",
         %{conn: conn} do
      admin = insert(:user)
      outsider = insert(:user)

      project =
        insert(:project,
          project_users: [
            %{user: build(:user), role: :owner},
            %{user: admin, role: :admin}
          ]
        )

      for user_id <- [outsider.id, Ecto.UUID.generate()] do
        conn
        |> with_pat(admin)
        |> remove(project.id, user_id)
        |> assert_problem(404, :not_found, [])
      end

      conn
      |> with_pat(admin)
      |> remove(project.id, "nope")
      |> assert_problem(400, :invalid_parameter, [
        %{"path" => "user_id", "code" => "type", "detail" => "is not a UUID"}
      ])
    end

    test "an editor, a viewer, a stranger and a superuser who isn't an admin get the same 403 for any user id",
         %{conn: conn} do
      [editor, viewer, stranger, member] = insert_list(4, :user)
      superuser = insert(:user, role: :superuser)

      project =
        insert(:project,
          project_users: [
            %{user: build(:user), role: :owner},
            %{user: editor, role: :editor},
            %{user: viewer, role: :viewer},
            %{user: member, role: :viewer}
          ]
        )

      for user <- [editor, viewer, stranger, superuser],
          user_id <- [member.id, Ecto.UUID.generate(), "nope"] do
        conn
        |> with_pat(user)
        |> remove(project.id, user_id)
        |> assert_problem(403, :forbidden, [])
      end

      assert member?(project, member)
    end

    test "an admin of a project scheduled for deletion gets 409", %{conn: conn} do
      admin = insert(:user)
      member = insert(:user)

      project =
        insert(:project,
          scheduled_deletion: DateTime.utc_now(),
          project_users: [
            %{user: build(:user), role: :owner},
            %{user: admin, role: :admin},
            %{user: member, role: :viewer}
          ]
        )

      conn
      |> with_pat(admin)
      |> remove(project.id, member.id)
      |> assert_problem(409, :scheduled_for_deletion, [])

      assert member?(project, member)
    end
  end

  describe "stale writes" do
    test "a member another request removed mid-write answers 409 and stays removed",
         %{conn: conn} do
      admin = insert(:user)
      member = insert(:user)

      project =
        insert(:project,
          project_users: [
            %{user: build(:user), role: :owner},
            %{user: admin, role: :admin},
            %{user: member, role: :viewer}
          ]
        )

      membership = Projects.get_project_user_by_user_id(project.id, member.id)

      after_first_query("project_users", member.id, fn _id ->
        Repo.query!("DELETE FROM project_users WHERE id = $1", [
          Ecto.UUID.dump!(membership.id)
        ])
      end)

      conn
      |> with_pat(admin)
      |> remove(project.id, member.id)
      |> assert_problem(409, :concurrent_edit, [])

      refute member?(project, member)
    end
  end
end
