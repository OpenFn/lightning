defmodule LightningWeb.API.ProjectMembers.AddingAndChangingRolesTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectsHelpers
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers
  import Swoosh.TestAssertions

  alias Lightning.Projects

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  defp put_member(conn, project_id, user_id, body),
    do: put(conn, "/api/projects/#{project_id}/members/#{user_id}", body)

  defp role_of(project, user) do
    case Projects.get_project_user_by_user_id(project.id, user.id) do
      nil -> nil
      membership -> membership.role
    end
  end

  describe "adding a member" do
    test "an owner or admin adds an existing user, who is emailed, and gets 201 with the member",
         %{conn: conn} do
      for role <- [:owner, :admin] do
        actor = insert(:user)
        newcomer = insert(:user, first_name: "Grace", last_name: "Hopper")

        project =
          insert(:project,
            name: "malaria",
            project_users:
              [%{user: actor, role: role}] ++
                if(role == :owner,
                  do: [],
                  else: [%{user: build(:user), role: :owner}]
                )
          )

        body =
          conn
          |> with_pat(actor)
          |> put_member(project.id, newcomer.id, %{"role" => "editor"})
          |> json_response(201)

        assert body["data"] == %{
                 "type" => "project_members",
                 "id" => newcomer.id,
                 "attributes" => %{
                   "email" => newcomer.email,
                   "first_name" => "Grace",
                   "last_name" => "Hopper",
                   "role" => "editor",
                   "failure_alert" => false,
                   "digest" => "never"
                 },
                 "relationships" => %{},
                 "links" => %{
                   "self" =>
                     "#{LightningWeb.Endpoint.url()}/api/projects/#{project.id}/members/#{newcomer.id}"
                 }
               }

        assert role_of(project, newcomer) == :editor

        assert_email_sent(
          to: [{"Grace Hopper", newcomer.email}],
          subject: "You now have access to \"malaria\""
        )
      end
    end

    test "notify: false adds without emailing", %{conn: conn} do
      admin = insert(:user)
      newcomer = insert(:user)

      project =
        insert(:project,
          project_users: [
            %{user: build(:user), role: :owner},
            %{user: admin, role: :admin}
          ]
        )

      conn
      |> with_pat(admin)
      |> put_member(project.id, newcomer.id, %{
        "role" => "viewer",
        "notify" => false
      })
      |> json_response(201)

      assert role_of(project, newcomer) == :viewer
      refute_email_sent()
    end

    test "nobody can be added as owner, and an unknown role is refused", %{
      conn: conn
    } do
      admin = insert(:user)
      newcomer = insert(:user)

      project =
        insert(:project,
          project_users: [
            %{user: build(:user), role: :owner},
            %{user: admin, role: :admin}
          ]
        )

      for {role, entry} <- [
            {"owner",
             %{
               "pointer" => "#/role",
               "code" => "one_owner",
               "detail" =>
                 "a project has exactly one owner, and this doesn't transfer it"
             }},
            {"boss",
             %{
               "pointer" => "#/role",
               "code" => "not_allowed",
               "detail" => "is invalid"
             }},
            {nil,
             %{
               "pointer" => "#/role",
               "code" => "required",
               "detail" => "can't be blank"
             }}
          ] do
        conn
        |> with_pat(admin)
        |> put_member(project.id, newcomer.id, %{"role" => role})
        |> assert_problem(422, :invalid, [entry])
      end

      assert role_of(project, newcomer) == nil
    end

    test "an unknown user is 404 and a malformed user id is 400 to an admin", %{
      conn: conn
    } do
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
      |> put_member(project.id, Ecto.UUID.generate(), %{"role" => "viewer"})
      |> assert_problem(404, :not_found, [])

      conn
      |> with_pat(admin)
      |> put_member(project.id, "nope", %{"role" => "viewer"})
      |> assert_problem(400, :invalid_parameter, [
        %{"path" => "user_id", "code" => "type", "detail" => "is not a UUID"}
      ])
    end

    test "an editor, a viewer and a stranger are refused, whatever the user id",
         %{conn: conn} do
      [editor, viewer, stranger, newcomer] = insert_list(4, :user)

      project =
        insert(:project,
          project_users: [
            %{user: editor, role: :editor},
            %{user: viewer, role: :viewer}
          ]
        )

      for user <- [editor, viewer, stranger],
          user_id <- [newcomer.id, Ecto.UUID.generate(), "nope"] do
        conn
        |> with_pat(user)
        |> put_member(project.id, user_id, %{"role" => "viewer"})
        |> assert_problem(403, :forbidden, [])
      end

      assert role_of(project, newcomer) == nil
    end

    test "a plan without a free seat refuses with 402", %{conn: conn} do
      admin = insert(:user)
      newcomer = insert(:user)

      project =
        insert(:project,
          project_users: [
            %{user: build(:user), role: :owner},
            %{user: admin, role: :admin}
          ]
        )

      Mox.stub(Lightning.Extensions.MockUsageLimiter, :limit_action, fn
        %{type: :new_user}, _context ->
          {:error, :too_many_users,
           %Lightning.Extensions.Message{text: "No seats"}}

        _action, _context ->
          {:error, :unknown_reason, %Lightning.Extensions.Message{text: "?"}}
      end)

      conn
      |> with_pat(admin)
      |> put_member(project.id, newcomer.id, %{"role" => "viewer"})
      |> assert_problem(402, :exceeds_limit, [])

      assert role_of(project, newcomer) == nil
    end

    test "the service account with projects:write may add a member", %{
      conn: conn
    } do
      newcomer = insert(:user)

      project =
        insert(:project, project_users: [%{user: build(:user), role: :owner}])

      {conn, _account} = with_service_account(conn, ["projects:write"])

      conn
      |> put_member(project.id, newcomer.id, %{"role" => "admin"})
      |> json_response(201)

      assert role_of(project, newcomer) == :admin
    end
  end

  describe "changing a member's role" do
    test "a superuser who isn't a member changes a role and gets 200", %{
      conn: conn
    } do
      superuser = insert(:user, role: :superuser)
      member = insert(:user)

      project =
        insert(:project,
          project_users: [
            %{user: build(:user), role: :owner},
            %{user: member, role: :viewer}
          ]
        )

      body =
        conn
        |> with_pat(superuser)
        |> put_member(project.id, member.id, %{"role" => "admin"})
        |> json_response(200)

      assert body["data"]["attributes"]["role"] == "admin"
      assert role_of(project, member) == :admin
      refute_email_sent()
    end

    test "sending the same role again changes nothing", %{conn: conn} do
      superuser = insert(:user, role: :superuser)
      member = insert(:user)

      project =
        insert(:project,
          project_users: [
            %{user: build(:user), role: :owner},
            %{user: member, role: :editor}
          ]
        )

      body =
        conn
        |> with_pat(superuser)
        |> put_member(project.id, member.id, %{"role" => "editor"})
        |> json_response(200)

      assert body["data"]["attributes"]["role"] == "editor"
      assert role_of(project, member) == :editor
    end

    test "a project owner or admin can't change roles", %{conn: conn} do
      for role <- [:owner, :admin] do
        actor = insert(:user)
        member = insert(:user)

        project =
          insert(:project,
            project_users: [
              %{user: actor, role: role},
              %{user: member, role: :viewer}
            ]
          )

        conn
        |> with_pat(actor)
        |> put_member(project.id, member.id, %{"role" => "editor"})
        |> assert_problem(403, :forbidden, [])

        assert role_of(project, member) == :viewer
      end
    end

    test "the project always keeps exactly one owner", %{conn: conn} do
      superuser = insert(:user, role: :superuser)
      owner = insert(:user)
      member = insert(:user)

      project =
        insert(:project,
          project_users: [
            %{user: owner, role: :owner},
            %{user: member, role: :editor}
          ]
        )

      entry = %{
        "pointer" => "#/role",
        "code" => "one_owner",
        "detail" =>
          "a project has exactly one owner, and this doesn't transfer it"
      }

      for {user, role} <- [{owner, "admin"}, {member, "owner"}] do
        conn
        |> with_pat(superuser)
        |> put_member(project.id, user.id, %{"role" => role})
        |> assert_problem(422, :invalid, [entry])
      end

      assert role_of(project, owner) == :owner
      assert role_of(project, member) == :editor
    end

    test "the service account may change a role", %{conn: conn} do
      member = insert(:user)

      project =
        insert(:project,
          project_users: [
            %{user: build(:user), role: :owner},
            %{user: member, role: :viewer}
          ]
        )

      {conn, _account} = with_service_account(conn, ["projects:write"])

      conn
      |> put_member(project.id, member.id, %{"role" => "editor"})
      |> json_response(200)

      assert role_of(project, member) == :editor
    end

    test "a superuser who isn't an admin can't add a new member", %{conn: conn} do
      superuser = insert(:user, role: :superuser)
      newcomer = insert(:user)

      project =
        insert(:project, project_users: [%{user: build(:user), role: :owner}])

      conn
      |> with_pat(superuser)
      |> put_member(project.id, newcomer.id, %{"role" => "viewer"})
      |> assert_problem(403, :forbidden, [])

      assert role_of(project, newcomer) == nil
    end
  end
end
